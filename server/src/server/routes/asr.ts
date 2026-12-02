/**
 * 语音识别路由。
 *
 *   POST /api/asr/transcribe             multipart: file  → { text, skipped, clipId }
 *   POST /api/asr/transcribe/:clipId     重试上一段音频（失败时客户端拿到的 id）
 *   GET  /api/asr/status                 服务是否可用（供客户端决定是否显示语音按钮）
 *
 * 只做「音频 → 文本」。音频要不要长期保存由调用方走原有上传接口，
 * 这里存的只是 TTL 很短的临时副本（见 asr/tmp.ts）。
 */
import { transcribe, asrReady, type AsrError } from "../../asr/index.js";
import { AsrTmpError, dropClip, readClip, storeClip, sweepExpired } from "../../asr/tmp.js";
import { getAsrConfig, type AsrConfig } from "../../config/schema.js";
import { readMultipart } from "../form.js";
import type { RouteHandler } from "../http-types.js";
import { sendJson } from "../http-types.js";

const TRANSCRIBE_PATH = "/api/asr/transcribe";
const RETRY_PATTERN = /^\/api\/asr\/transcribe\/([a-f0-9]{16})$/;

export const handleAsrRoutes: RouteHandler = async ({ req, res, url, config }) => {
  // 配置加载后一定有 asr；手写字面量的测试/脚本回退到默认（全关）。
  const asr: AsrConfig = getAsrConfig(config);

  if (url.pathname === "/api/asr/status" && req.method === "GET") {
    sendJson(res, {
      enabled: asr.enabled,
      ready: asrReady(asr),
      // 客户端据此决定语音按钮是否可点。baseUrl 不外泄。
      minAudioMs: asr.minAudioMs,
    });
    return true;
  }

  if (url.pathname === TRANSCRIBE_PATH && req.method === "POST") {
    if (!asr.enabled) {
      sendJson(res, { error: "asr_disabled" }, 409);
      return true;
    }
    let form: Awaited<ReturnType<typeof readMultipart>>;
    try {
      form = await readMultipart(req);
    } catch {
      sendJson(res, { error: "不是表单上传" }, 400);
      return true;
    }
    const file = form.files.find((item) => item.field === "file") ?? form.files[0];
    if (!file || file.data.length === 0) {
      sendJson(res, { error: "缺少音频文件" }, 400);
      return true;
    }
    // 顺手清过期的临时音频：这个目录只在录音时写入，低频即可。
    void sweepExpired(asr.retryTtlMs).catch(() => {});

    let clipId: string | undefined;
    try {
      const stored = await storeClip(file.data, extOf(file.filename), file.mime);
      clipId = stored.id;
    } catch (error) {
      if (error instanceof AsrTmpError) {
        sendJson(res, { error: error.message }, 400);
        return true;
      }
      throw error;
    }

    const result = await transcribe(asr, {
      filename: file.filename || `clip${extOf(file.filename)}`,
      mime: file.mime,
      data: file.data,
    });

    if (!result.ok) {
      // 失败保留音频，客户端拿 clipId 重试。
      sendJson(res, { error: result.detail, code: result.error, clipId }, 502);
      return true;
    }
    // 成功即删：临时副本的使命结束。
    if (clipId) await dropClip(clipId).catch(() => {});
    sendJson(res, { text: result.text, skipped: "skipped" in result ? result.skipped : null });
    return true;
  }

  const retry = RETRY_PATTERN.exec(url.pathname);
  if (retry && req.method === "POST") {
    if (!asr.enabled) {
      sendJson(res, { error: "asr_disabled" }, 409);
      return true;
    }
    const clipId = retry[1];
    const clip = await readClip(clipId);
    if (!clip) {
      sendJson(res, { error: "音频已过期，请重新录制", code: "clip_gone" }, 410);
      return true;
    }
    const result = await transcribe(asr, {
      filename: `clip${clip.ext}`,
      mime: mimeOf(clip.ext),
      data: clip.data,
    });
    if (!result.ok) {
      sendJson(res, { error: result.detail, code: result.error, clipId }, 502);
      return true;
    }
    await dropClip(clipId).catch(() => {});
    sendJson(res, { text: result.text, skipped: "skipped" in result ? result.skipped : null });
    return true;
  }

  return false;
};

function extOf(filename: string): string {
  const dot = filename.lastIndexOf(".");
  return dot === -1 ? ".m4a" : filename.slice(dot).toLowerCase();
}

function mimeOf(ext: string): string {
  switch (ext) {
    case ".wav":
      return "audio/wav";
    case ".mp3":
      return "audio/mpeg";
    case ".ogg":
    case ".opus":
      return "audio/ogg";
    case ".webm":
      return "audio/webm";
    case ".flac":
      return "audio/flac";
    default:
      return "audio/mp4";
  }
}

/** 让上层能区分「配置问题」和「上游问题」，仅用于日志。 */
export function isAsrConfigError(error: AsrError): boolean {
  return error.kind === "disabled" || error.kind === "unconfigured";
}
