/**
 * 语音识别（ASR）：把音频交给 OpenAI 兼容的 /v1/audio/transcriptions 服务。
 *
 * 这一层只负责「拿文本」，不碰会话、不碰文件落盘。
 * 音频从哪来（临时文件 / 心得附件）由调用方决定。
 *
 * 见 docs/asr_plan.md。
 */
import type { AsrConfig } from "../config/schema.js";
import { estimateAudioMs } from "./audio-meta.js";

/** 上游只认这些后缀（错误信息里给的完整白名单）。 */
const ALLOWED_EXT = new Set([
  ".flac",
  ".m4a",
  ".mp3",
  ".mp4",
  ".mpeg",
  ".mpga",
  ".ogg",
  ".opus",
  ".wav",
  ".webm",
]);

export type AsrSkipReason = "too_short" | "silent";

export type AsrResult =
  | { ok: true; text: string }
  | { ok: true; text: ""; skipped: AsrSkipReason }
  | { ok: false; error: AsrErrorKind; detail: string };

export type AsrErrorKind = "disabled" | "unconfigured" | "unsupported_format" | "upstream" | "timeout";

export class AsrError extends Error {
  constructor(
    readonly kind: AsrErrorKind,
    message: string,
  ) {
    super(message);
    this.name = "AsrError";
  }
}

export interface TranscribeInput {
  /** 必须带可识别的后缀：上游按后缀做白名单校验。 */
  filename: string;
  mime: string;
  data: Buffer;
}

/** 配置是否可用。`enabled` 打开但没填 baseUrl 也算未配置。 */
export function asrReady(config: AsrConfig | undefined): boolean {
  return Boolean(config?.enabled && config.baseUrl.trim());
}

/**
 * 转写一段音频。
 *
 * 顺序上先做两道本地判断（太短 / 静音），命中就不发网络请求：
 * 上游的 VAD 已按需求关闭（开 VAD 会在段边界切坏词），
 * 所以「整段静音」这一层防护必须由我们自己做。
 */
export async function transcribe(config: AsrConfig, input: TranscribeInput): Promise<AsrResult> {
  if (!config.enabled) return { ok: false, error: "disabled", detail: "语音识别未启用" };
  const base = config.baseUrl.trim().replace(/\/+$/, "");
  if (!base) return { ok: false, error: "unconfigured", detail: "未配置 ASR 服务地址" };

  const ext = extOf(input.filename);
  if (!ALLOWED_EXT.has(ext)) {
    return { ok: false, error: "unsupported_format", detail: `不支持的音频格式：${ext || "(无后缀)"}` };
  }

  const durationMs = estimateAudioMs(input.data);
  if (durationMs !== null && durationMs < config.minAudioMs) {
    return { ok: true, text: "", skipped: "too_short" };
  }
  if (isProbablySilent(input.data, durationMs)) {
    return { ok: true, text: "", skipped: "silent" };
  }

  const form = new FormData();
  form.append("file", new Blob([input.data], { type: input.mime }), input.filename);

  let res: Response;
  try {
    res = await fetch(`${base}/v1/audio/transcriptions`, {
      method: "POST",
      body: form,
      signal: AbortSignal.timeout(config.timeoutMs),
    });
  } catch (error) {
    const err = error as Error;
    if (err.name === "TimeoutError" || err.name === "AbortError") {
      return { ok: false, error: "timeout", detail: "语音识别超时" };
    }
    return { ok: false, error: "upstream", detail: err.message || "无法连接语音识别服务" };
  }

  if (!res.ok) {
    const detail = await readUpstreamError(res);
    return { ok: false, error: "upstream", detail };
  }

  let payload: unknown;
  try {
    payload = await res.json();
  } catch {
    return { ok: false, error: "upstream", detail: "语音识别服务返回了非 JSON 响应" };
  }
  const text = typeof (payload as { text?: unknown })?.text === "string" ? (payload as { text: string }).text : "";
  const cleaned = normalizeText(text);
  if (cleaned.length < config.minTextLength) {
    return { ok: true, text: "", skipped: "silent" };
  }
  // VAD 关闭后上游对**非人声**（纯音、室内底噪、键盘声）会编出一两个字，
  // 最常见的是「我。」「嗯。」「啊。」。实测：1.5s 纯 440Hz 正弦 → "我。"。
  // 这类结果没有信息量，当成静音丢掉；真说了「好」「不」的场景极少，
  // 而且用户看到一个字反而会怀疑识别坏了。
  if (isLikelyHallucination(cleaned)) {
    return { ok: true, text: "", skipped: "silent" };
  }
  return { ok: true, text: cleaned };
}

/**
 * 只有一个汉字（可带标点）的识别结果视为幻觉。
 *
 * 判据故意收得很紧：只丢掉「长度 1 且是汉字」的结果。
 * 英文一个字母（"a"）同样处理，因为那也只可能来自噪声。
 */
function isLikelyHallucination(text: string): boolean {
  const core = text.replace(/[\s，。、！？,.;!?~～…]/g, "");
  return core.length === 1;
}

function extOf(filename: string): string {
  const dot = filename.lastIndexOf(".");
  return dot === -1 ? "" : filename.slice(dot).toLowerCase();
}

/** 上游的识别结果会带前后空白，个别情况还会带换行。 */
function normalizeText(text: string): string {
  return text.replace(/\s+/g, " ").trim();
}

async function readUpstreamError(res: Response): Promise<string> {
  const raw = await res.text().catch(() => "");
  if (!raw) return `语音识别失败（HTTP ${res.status}）`;
  try {
    const parsed = JSON.parse(raw) as { detail?: unknown };
    const detail = parsed?.detail;
    // 上游两种错误形态：{detail:{error:{message}}} 与 FastAPI 的 {detail:[{msg}]}。
    const nested = (detail as { error?: { message?: unknown } })?.error?.message;
    if (typeof nested === "string") return nested;
    if (Array.isArray(detail)) {
      const first = detail[0] as { msg?: unknown } | undefined;
      if (typeof first?.msg === "string") return first.msg;
    }
    if (typeof detail === "string") return detail;
  } catch {
    // 非 JSON，落到下面的截断原文。
  }
  return raw.slice(0, 200);
}

/**
 * 判断「整段都是静音」。
 *
 * 上游 VAD 已关闭（开了会在段边界切坏词），所以「整段静音返回『我。』」
 * 这个幻觉必须由这里挡住。两种格式用两种判据：
 *
 * 1. **PCM WAV**：直接看采样值。静音的采样全是 0（或极小幅度的底噪），
 *    峰值振幅低于满量程的 1% 就视为静音。WAV 不压缩，按码率判断是无效的。
 * 2. **压缩音频（m4a/mp3/ogg…）**：看平均码率。语音贴近录制码率，
 *    全静音只编码出几 kbps。
 *
 * 实测（`-b:a 64k` 单声道，与 App 录音参数一致）：
 * - 3 秒全静音 m4a：402 B/s
 * - 真实语音 m4a：4238 ~ 9134 B/s（长的更低，因为停顿被压掉）
 *
 * 两者差 10 倍，阈值取 1200 B/s：对静音留 3 倍余量，
 * 对最"稀疏"的长录音（4238）也留 3.5 倍余量。
 * 阈值**不能取高**：64kbps 是峰值，46 秒正常说话平均只有 4.2 KB/s。
 *
 * 时长未知时一律放行，宁可让上游返回空文本，也不误杀合法录音。
 */
function isProbablySilent(data: Buffer, durationMs: number | null): boolean {
  if (durationMs === null || durationMs < 1000) return false;
  const pcm = pcmPeakRatio(data);
  if (pcm !== null) return pcm < 0.01;
  const bytesPerSecond = data.length / (durationMs / 1000);
  return bytesPerSecond < 1200;
}

/**
 * 16bit PCM WAV 的峰值振幅 / 满量程。非 16bit PCM 返回 null（交给码率判据）。
 *
 * 只看前 200ms 就够：用户误触录音时前面一定是静音，
 * 整段静音则任何位置都是 0。全量扫会在大文件上白费 CPU。
 */
function pcmPeakRatio(data: Buffer): number | null {
  if (data.toString("ascii", 0, 4) !== "RIFF" || data.toString("ascii", 8, 12) !== "WAVE") return null;
  let offset = 12;
  let bits = 0;
  let dataStart = -1;
  let dataLen = 0;
  while (offset + 8 <= data.length) {
    const id = data.toString("ascii", offset, offset + 4);
    const size = data.readUInt32LE(offset + 4);
    const body = offset + 8;
    if (id === "fmt " && body + 16 <= data.length) {
      bits = data.readUInt16LE(body + 14);
    } else if (id === "data") {
      dataStart = body;
      dataLen = Math.min(size, data.length - body);
      break;
    }
    offset = body + size + (size % 2);
  }
  if (dataStart < 0 || dataLen < 2 || bits !== 16) return null;

  const limit = Math.min(dataLen, 16_000 * 2 * 0.2); // 前 200ms（16k 单声道）
  let peak = 0;
  for (let i = 0; i + 1 < limit; i += 2) {
    const sample = Math.abs(data.readInt16LE(dataStart + i));
    if (sample > peak) peak = sample;
  }
  return peak / 32768;
}
