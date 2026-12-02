/**
 * `/api/asr/*` 的路由契约。
 *
 * 重点：未启用时不能打上游（已有部署不该因为 NAS 服务挂掉而报错）、
 * 成功要删临时文件、失败要留 clipId 供重试。
 */

import { mkdtemp, readdir, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { Readable } from "node:stream";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { handleAsrRoutes } from "./asr.js";
import type { HttpContext } from "../http-types.js";
import type { AsrConfig } from "../../config/schema.js";

let dataDir: string;
let previousDir: string | undefined;

beforeEach(async () => {
  dataDir = await mkdtemp(path.join(os.tmpdir(), "asr-route-test-"));
  previousDir = process.env.AICLAW_DATA_DIR;
  process.env.AICLAW_DATA_DIR = dataDir;
});

afterEach(async () => {
  if (previousDir === undefined) delete process.env.AICLAW_DATA_DIR;
  else process.env.AICLAW_DATA_DIR = previousDir;
  vi.unstubAllGlobals();
  await rm(dataDir, { recursive: true, force: true });
});

/** 16k 单声道 16bit、约 2 秒的 WAV，带 1kHz 正弦波（非静音）。 */
function audioWav(ms = 2000): Buffer {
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

/** 造一段 m4a：mvhd 声明的时长如实，但体积很小（低码率 = 静音）。 */
function silentM4a(ms = 2000): Buffer {
  const ftyp = Buffer.alloc(16);
  ftyp.writeUInt32BE(16, 0);
  ftyp.write("ftyp", 4, "ascii");
  ftyp.write("M4A ", 8, "ascii");

  const mvhdBody = Buffer.alloc(108);
  mvhdBody.writeUInt32BE(1000, 12);
  mvhdBody.writeUInt32BE(ms, 16);
  const mvhd = Buffer.alloc(8 + mvhdBody.length);
  mvhd.writeUInt32BE(mvhd.length, 0);
  mvhd.write("mvhd", 4, "ascii");
  mvhdBody.copy(mvhd, 8);

  const moov = Buffer.alloc(8 + mvhd.length);
  moov.writeUInt32BE(moov.length, 0);
  moov.write("moov", 4, "ascii");
  mvhd.copy(moov, 8);

  const mdat = Buffer.alloc(8 + 300);
  mdat.writeUInt32BE(mdat.length, 0);
  mdat.write("mdat", 4, "ascii");

  return Buffer.concat([ftyp, moov, mdat]);
}

function multipartBody(field: string, filename: string, mime: string, data: Buffer): {
  body: Buffer;
  contentType: string;
} {
  const boundary = "----asrtestboundary";
  const head = Buffer.from(
    `--${boundary}\r\nContent-Disposition: form-data; name="${field}"; filename="${filename}"\r\n` +
      `Content-Type: ${mime}\r\n\r\n`,
  );
  const tail = Buffer.from(`\r\n--${boundary}--\r\n`);
  return {
    body: Buffer.concat([head, data, tail]),
    contentType: `multipart/form-data; boundary=${boundary}`,
  };
}

function fakeContext(
  method: string,
  pathname: string,
  options: { asr?: AsrConfig; upload?: { field: string; filename: string; mime: string; data: Buffer } } = {},
): { context: HttpContext; captured: () => { status: number; json: unknown } } {
  const upload = options.upload;
  const requestInit = upload ? multipartBody(upload.field, upload.filename, upload.mime, upload.data) : null;
  const req = Readable.from(requestInit ? [requestInit.body] : []) as unknown as HttpContext["req"];
  const headers: Record<string, string> = {};
  if (requestInit) headers["content-type"] = requestInit.contentType;
  Object.assign(req, { method, headers });

  let status = 200;
  const chunks: string[] = [];
  const res = {
    setHeader() {},
    end(data?: string) {
      if (data) chunks.push(data);
    },
    set statusCode(value: number) {
      status = value;
    },
    get statusCode() {
      return status;
    },
  } as unknown as HttpContext["res"];

  const context = {
    req,
    res,
    url: new URL(`http://localhost${pathname}`),
    config: { asr: options.asr ?? { enabled: false, baseUrl: "", timeoutMs: 1000, minAudioMs: 300, minTextLength: 1, retryTtlMs: 600_000 } },
    gitSyncEnabled: false,
    logger: { info() {}, warn() {}, debug() {}, error() {} },
    broadcast() {},
  } as unknown as HttpContext;

  return {
    context,
    captured: () => ({ status, json: chunks.length ? JSON.parse(chunks.join("")) : null }),
  };
}

const enabled: AsrConfig = {
  enabled: true,
  baseUrl: "http://asr.test:9991",
  timeoutMs: 5_000,
  minAudioMs: 300,
  minTextLength: 1,
  retryTtlMs: 600_000,
};

describe("GET /api/asr/status", () => {
  it("未启用时报 enabled=false", async () => {
    const { context, captured } = fakeContext("GET", "/api/asr/status");
    expect(await handleAsrRoutes(context)).toBe(true);
    expect(captured().json).toMatchObject({ enabled: false, ready: false });
  });

  it("启用后 ready=true，且不外泄 baseUrl", async () => {
    const { context, captured } = fakeContext("GET", "/api/asr/status", { asr: enabled });
    await handleAsrRoutes(context);
    const json = captured().json as Record<string, unknown>;
    expect(json).toMatchObject({ enabled: true, ready: true, minAudioMs: 300 });
    expect(JSON.stringify(json)).not.toContain("asr.test");
  });
});

describe("POST /api/asr/transcribe", () => {
  it("未启用返回 409 且不打上游", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    const { context, captured } = fakeContext("POST", "/api/asr/transcribe", {
      upload: { field: "file", filename: "a.wav", mime: "audio/wav", data: audioWav() },
    });
    expect(await handleAsrRoutes(context)).toBe(true);
    expect(captured().status).toBe(409);
    expect(captured().json).toMatchObject({ error: "asr_disabled" });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("成功返回文本并删掉临时音频", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(new Response(JSON.stringify({ text: "今天开会" }), { status: 200 })),
    );
    const { context, captured } = fakeContext("POST", "/api/asr/transcribe", {
      asr: enabled,
      upload: { field: "file", filename: "voice.m4a", mime: "audio/mp4", data: audioWav(2000) },
    });
    await handleAsrRoutes(context);
    expect(captured().status).toBe(200);
    expect(captured().json).toMatchObject({ text: "今天开会", skipped: null });
    const leftovers = await readdir(path.join(dataDir, "asr-tmp")).catch(() => []);
    expect(leftovers).toEqual([]);
  });

  it("缺少文件返回 400", async () => {
    const { context, captured } = fakeContext("POST", "/api/asr/transcribe", { asr: enabled });
    await handleAsrRoutes(context);
    expect(captured().status).toBe(400);
  });

  it("上游失败返回 502 并带 clipId，音频留着供重试", async () => {
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new Error("ECONNREFUSED")));
    const { context, captured } = fakeContext("POST", "/api/asr/transcribe", {
      asr: enabled,
      upload: { field: "file", filename: "voice.m4a", mime: "audio/mp4", data: audioWav(2000) },
    });
    await handleAsrRoutes(context);
    expect(captured().status).toBe(502);
    const json = captured().json as { clipId?: string };
    expect(json.clipId).toMatch(/^[a-f0-9]{16}$/);
    const leftovers = await readdir(path.join(dataDir, "asr-tmp"));
    expect(leftovers.length).toBe(1);
  });

  it("静音返回 skipped=silent，不当作错误", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    const { context, captured } = fakeContext("POST", "/api/asr/transcribe", {
      asr: enabled,
      upload: { field: "file", filename: "voice.m4a", mime: "audio/mp4", data: silentM4a(2000) },
    });
    await handleAsrRoutes(context);
    expect(captured().status).toBe(200);
    expect(captured().json).toMatchObject({ text: "", skipped: "silent" });
    expect(fetchMock).not.toHaveBeenCalled();
  });
});

describe("POST /api/asr/transcribe/:clipId 重试", () => {
  it("用保存的音频重跑，成功后删掉", async () => {
    const fetchMock = vi
      .fn()
      .mockRejectedValueOnce(new Error("ECONNREFUSED"))
      .mockResolvedValueOnce(new Response(JSON.stringify({ text: "重试成功" }), { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);

    const first = fakeContext("POST", "/api/asr/transcribe", {
      asr: enabled,
      upload: { field: "file", filename: "voice.m4a", mime: "audio/mp4", data: audioWav(2000) },
    });
    await handleAsrRoutes(first.context);
    const clipId = (first.captured().json as { clipId: string }).clipId;

    const retry = fakeContext("POST", `/api/asr/transcribe/${clipId}`, { asr: enabled });
    await handleAsrRoutes(retry.context);
    expect(retry.captured().status).toBe(200);
    expect(retry.captured().json).toMatchObject({ text: "重试成功" });
    const leftovers = await readdir(path.join(dataDir, "asr-tmp")).catch(() => []);
    expect(leftovers).toEqual([]);
  });

  it("id 已过期返回 410", async () => {
    const { context, captured } = fakeContext("POST", "/api/asr/transcribe/0123456789abcdef", {
      asr: enabled,
    });
    await handleAsrRoutes(context);
    expect(captured().status).toBe(410);
    expect(captured().json).toMatchObject({ code: "clip_gone" });
  });

  it("非法 id 不匹配路由，交给后续处理器", async () => {
    const { context } = fakeContext("POST", "/api/asr/transcribe/not-an-id", { asr: enabled });
    expect(await handleAsrRoutes(context)).toBe(false);
  });

  it("未启用时重试也返回 409", async () => {
    const { context, captured } = fakeContext("POST", "/api/asr/transcribe/0123456789abcdef");
    await handleAsrRoutes(context);
    expect(captured().status).toBe(409);
  });
});
