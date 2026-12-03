import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { AsrConfig } from "../config/schema.js";
import { DEFAULT_ASR_CONFIG } from "../config/schema.js";
import { asrReady, transcribe } from "./index.js";

function config(overrides: Partial<AsrConfig> = {}): AsrConfig {
  return { ...DEFAULT_ASR_CONFIG, enabled: true, baseUrl: "http://asr.test:9991", ...overrides };
}

/** 造一段「像正常语音」的 16k 单声道 16bit WAV：带 1kHz 正弦波，非静音。 */
function speechPayload(ms: number): Buffer {
  const sampleRate = 16_000;
  const count = Math.round((sampleRate * ms) / 1000);
  const dataLen = count * 2;
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE(36 + dataLen, 4);
  header.write("WAVE", 8, "ascii");
  header.write("fmt ", 12, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(sampleRate * 2, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write("data", 36, "ascii");
  header.writeUInt32LE(dataLen, 40);
  const body = Buffer.alloc(dataLen);
  for (let i = 0; i < count; i += 1) {
    body.writeInt16LE(Math.round(Math.sin((2 * Math.PI * 1000 * i) / sampleRate) * 18_000), i * 2);
  }
  return Buffer.concat([header, body]);
}

/** 造一段 16bit 单声道 16k 的 WAV，采样值由回调给出。 */
function wavWithSamples(ms: number, sample: (index: number) => number): Buffer {
  const sampleRate = 16_000;
  const count = Math.round((sampleRate * ms) / 1000);
  const dataLen = count * 2;
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE(36 + dataLen, 4);
  header.write("WAVE", 8, "ascii");
  header.write("fmt ", 12, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(sampleRate * 2, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write("data", 36, "ascii");
  header.writeUInt32LE(dataLen, 40);
  const body = Buffer.alloc(dataLen);
  for (let i = 0; i < count; i += 1) body.writeInt16LE(sample(i), i * 2);
  return Buffer.concat([header, body]);
}

/** 造一段「像静音」的 m4a：时长如实 3 秒，但体积很小（低码率）。 */
function silentM4a(durationMs: number): Buffer {
  const ftyp = Buffer.alloc(16);
  ftyp.writeUInt32BE(16, 0);
  ftyp.write("ftyp", 4, "ascii");
  ftyp.write("M4A ", 8, "ascii");

  const mvhdBody = Buffer.alloc(108);
  mvhdBody.writeUInt32BE(1000, 12); // timescale
  mvhdBody.writeUInt32BE(durationMs, 16); // duration
  const mvhd = Buffer.alloc(8 + mvhdBody.length);
  mvhd.writeUInt32BE(mvhd.length, 0);
  mvhd.write("mvhd", 4, "ascii");
  mvhdBody.copy(mvhd, 8);

  const moov = Buffer.alloc(8 + mvhd.length);
  moov.writeUInt32BE(moov.length, 0);
  moov.write("moov", 4, "ascii");
  mvhd.copy(moov, 8);

  // 静音的实际音频数据：极小的 mdat。总大小远低于 1200 B/s 阈值。
  const mdat = Buffer.alloc(8 + 400);
  mdat.writeUInt32BE(mdat.length, 0);
  mdat.write("mdat", 4, "ascii");

  return Buffer.concat([ftyp, moov, mdat]);
}

const fetchMock = vi.fn();

beforeEach(() => {
  fetchMock.mockReset();
  vi.stubGlobal("fetch", fetchMock);
});

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("asrReady", () => {
  it("enabled 且填了 baseUrl 才就绪", () => {
    expect(asrReady(config())).toBe(true);
    expect(asrReady(config({ enabled: false }))).toBe(false);
    expect(asrReady(config({ baseUrl: "  " }))).toBe(false);
    expect(asrReady(undefined)).toBe(false);
  });
});

describe("transcribe", () => {
  it("未启用时不发请求", async () => {
    const result = await transcribe(config({ enabled: false }), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(1000),
    });
    expect(result).toMatchObject({ ok: false, error: "disabled" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("enabled 但没填 baseUrl 视为未配置", async () => {
    const result = await transcribe(config({ baseUrl: "" }), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(1000),
    });
    expect(result).toMatchObject({ ok: false, error: "unconfigured" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("后缀不在白名单时直接拒绝", async () => {
    const result = await transcribe(config(), {
      filename: "note.txt",
      mime: "text/plain",
      data: speechPayload(1000),
    });
    expect(result).toMatchObject({ ok: false, error: "unsupported_format" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("短于 minAudioMs 视为误触，不发请求", async () => {
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(120),
    });
    expect(result).toEqual({ ok: true, text: "", skipped: "too_short" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("码率过低视为静音，挡住上游的「我。」幻觉", async () => {
    // 时长如实 3 秒，但整段只有 ~500 字节（≈170 B/s），远低于 1200 阈值。
    const result = await transcribe(config(), {
      filename: "a.m4a",
      mime: "audio/mp4",
      data: silentM4a(3_000),
    });
    expect(result).toEqual({ ok: true, text: "", skipped: "silent" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("PCM WAV 的静音按采样值判断，不按码率", async () => {
    // WAV 不压缩，静音也有 32KB/s，码率判据无效。这里必须靠采样值。
    const silent = wavWithSamples(3_000, () => 0);
    const result = await transcribe(config(), { filename: "a.wav", mime: "audio/wav", data: silent });
    expect(result).toEqual({ ok: true, text: "", skipped: "silent" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("PCM WAV 有声音时正常上传", async () => {
    // 振幅接近满量程的 1kHz 正弦波。
    const loud = wavWithSamples(2_000, (i) => Math.round(Math.sin((2 * Math.PI * 1000 * i) / 16_000) * 20_000));
    fetchMock.mockResolvedValue(new Response(JSON.stringify({ text: "有声音" }), { status: 200 }));
    const result = await transcribe(config(), { filename: "a.wav", mime: "audio/wav", data: loud });
    expect(result).toEqual({ ok: true, text: "有声音" });
    expect(fetchMock).toHaveBeenCalledOnce();
  });

  it("WAV 只有极低底噪也算静音", async () => {
    // 振幅 200 / 32768 ≈ 0.6%，低于 1% 阈值。
    const faint = wavWithSamples(2_000, (i) => (i % 2 === 0 ? 200 : -200));
    const result = await transcribe(config(), { filename: "a.wav", mime: "audio/wav", data: faint });
    expect(result).toEqual({ ok: true, text: "", skipped: "silent" });
  });

  it("长录音的平均码率低（停顿被压掉）但不算静音", async () => {
    // 实测 46 秒真实语音约 4238 B/s；构造同样码率的数据，确认没被误判。
    const durationMs = 46_000;
    const target = Math.round((4238 * durationMs) / 1000);
    const base = silentM4a(durationMs);
    const padded = Buffer.concat([base, Buffer.alloc(Math.max(0, target - base.length))]);
    fetchMock.mockResolvedValue(new Response(JSON.stringify({ text: "长录音" }), { status: 200 }));
    const result = await transcribe(config(), { filename: "a.m4a", mime: "audio/mp4", data: padded });
    expect(result).toEqual({ ok: true, text: "长录音" });
    expect(fetchMock).toHaveBeenCalledOnce();
  });

  it("正常语音走完整往返并清理空白", async () => {
    fetchMock.mockResolvedValue(
      new Response(JSON.stringify({ text: "  今天开会  " }), {
        status: 200,
        headers: { "content-type": "application/json" },
      }),
    );
    const result = await transcribe(config(), {
      filename: "voice.m4a",
      mime: "audio/mp4",
      data: speechPayload(2_000),
    });
    expect(result).toEqual({ ok: true, text: "今天开会" });
    expect(fetchMock).toHaveBeenCalledOnce();
    const [calledUrl, init] = fetchMock.mock.calls[0] as [string, RequestInit];
    expect(calledUrl).toBe("http://asr.test:9991/v1/audio/transcriptions");
    expect(init.method).toBe("POST");
    expect(init.body).toBeInstanceOf(FormData);
  });

  it("baseUrl 末尾斜杠不会造成双斜杠", async () => {
    fetchMock.mockResolvedValue(new Response(JSON.stringify({ text: "好" }), { status: 200 }));
    await transcribe(config({ baseUrl: "http://asr.test:9991///" }), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(fetchMock.mock.calls[0][0]).toBe("http://asr.test:9991/v1/audio/transcriptions");
  });

  it("识别结果太短视为静音", async () => {
    fetchMock.mockResolvedValue(new Response(JSON.stringify({ text: "我。" }), { status: 200 }));
    const result = await transcribe(config({ minTextLength: 3 }), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toEqual({ ok: true, text: "", skipped: "silent" });
  });

  // VAD 关闭后，上游对非人声会编出「我。」这类一个字的结果。
  // 实测在 NAS 上用 1.5s 纯 440Hz 正弦就复现了，且码率判据抓不到。
  it("单字幻觉结果按静音丢掉", async () => {
    fetchMock.mockResolvedValue(new Response(JSON.stringify({ text: "我。" }), { status: 200 }));
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toEqual({ ok: true, text: "", skipped: "silent" });
  });

  it("两个字的正常结果照常返回", async () => {
    fetchMock.mockResolvedValue(new Response(JSON.stringify({ text: "好的" }), { status: 200 }));
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toEqual({ ok: true, text: "好的" });
  });

  it("英文一个字母也当幻觉丢掉", async () => {
    fetchMock.mockResolvedValue(new Response(JSON.stringify({ text: "a" }), { status: 200 }));
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toEqual({ ok: true, text: "", skipped: "silent" });
  });

  it("上游 4xx 取出嵌套的错误消息", async () => {
    fetchMock.mockResolvedValue(
      new Response(
        JSON.stringify({
          detail: { error: { message: "Invalid file format", code: "unsupported_file_format" } },
        }),
        { status: 400 },
      ),
    );
    const result = await transcribe(config(), {
      filename: "a.m4a",
      mime: "audio/mp4",
      data: speechPayload(2_000),
    });
    expect(result).toMatchObject({ ok: false, error: "upstream", detail: "Invalid file format" });
  });

  it("FastAPI 风格的校验错误也读得出来", async () => {
    fetchMock.mockResolvedValue(
      new Response(JSON.stringify({ detail: [{ msg: "Field required" }] }), { status: 422 }),
    );
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toMatchObject({ ok: false, error: "upstream", detail: "Field required" });
  });

  it("非 JSON 响应不崩", async () => {
    fetchMock.mockResolvedValue(new Response("<html>502</html>", { status: 502 }));
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toMatchObject({ ok: false, error: "upstream" });
  });

  it("连接失败归类为 upstream", async () => {
    fetchMock.mockRejectedValue(new Error("ECONNREFUSED"));
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toMatchObject({ ok: false, error: "upstream" });
  });

  it("超时归类为 timeout", async () => {
    const timeout = new Error("The operation was aborted due to timeout");
    timeout.name = "TimeoutError";
    fetchMock.mockRejectedValue(timeout);
    const result = await transcribe(config(), {
      filename: "a.wav",
      mime: "audio/wav",
      data: speechPayload(2_000),
    });
    expect(result).toMatchObject({ ok: false, error: "timeout" });
  });
});
