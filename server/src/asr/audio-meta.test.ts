import { describe, expect, it } from "vitest";
import { estimateAudioMs } from "./audio-meta.js";

/** 造一个最小可解析的 WAV（不追求可播放）。 */
function wavBytes(opts: { sampleRate: number; channels: number; bits: number; ms: number }): Buffer {
  const bytesPerSample = (opts.bits / 8) * opts.channels;
  const byteRate = opts.sampleRate * bytesPerSample;
  const dataLen = Math.round((byteRate * opts.ms) / 1000);
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE(36 + dataLen, 4);
  header.write("WAVE", 8, "ascii");
  header.write("fmt ", 12, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(opts.channels, 22);
  header.writeUInt32LE(opts.sampleRate, 24);
  header.writeUInt32LE(byteRate, 28);
  header.writeUInt16LE(bytesPerSample, 32);
  header.writeUInt16LE(opts.bits, 34);
  header.write("data", 36, "ascii");
  header.writeUInt32LE(dataLen, 40);
  return Buffer.concat([header, Buffer.alloc(dataLen)]);
}

/** 造一个带 mvhd 的最小 mp4。 */
function mp4Bytes(durationMs: number, timescale = 1000): Buffer {
  const ftyp = Buffer.alloc(16);
  ftyp.writeUInt32BE(16, 0);
  ftyp.write("ftyp", 4, "ascii");
  ftyp.write("M4A ", 8, "ascii");

  const mvhdBody = Buffer.alloc(108);
  mvhdBody[0] = 0; // version 0
  mvhdBody.writeUInt32BE(timescale, 12);
  mvhdBody.writeUInt32BE(Math.round((durationMs / 1000) * timescale), 16);
  const mvhdSize = 8 + mvhdBody.length;
  const mvhd = Buffer.alloc(mvhdSize);
  mvhd.writeUInt32BE(mvhdSize, 0);
  mvhd.write("mvhd", 4, "ascii");
  mvhdBody.copy(mvhd, 8);

  const moov = Buffer.alloc(8 + mvhd.length);
  moov.writeUInt32BE(moov.length, 0);
  moov.write("moov", 4, "ascii");
  mvhd.copy(moov, 8);

  return Buffer.concat([ftyp, moov]);
}

describe("estimateAudioMs", () => {
  it("按 byteRate 读 WAV 时长", () => {
    const buf = wavBytes({ sampleRate: 16_000, channels: 1, bits: 16, ms: 3_000 });
    expect(estimateAudioMs(buf)).toBe(3_000);
  });

  it("WAV 时长与采样率无关", () => {
    const buf = wavBytes({ sampleRate: 44_100, channels: 2, bits: 16, ms: 1_500 });
    const ms = estimateAudioMs(buf);
    expect(ms).not.toBeNull();
    expect(Math.abs((ms as number) - 1_500)).toBeLessThanOrEqual(1);
  });

  it("读 mp4 的 mvhd duration/timescale", () => {
    expect(estimateAudioMs(mp4Bytes(4_087))).toBe(4_087);
  });

  it("mvhd 时长未知时返回 null，而不是 0", () => {
    const buf = mp4Bytes(1_000);
    // 把 duration 改成 0xFFFFFFFF（分片 mp4 的「未知」标记）。
    const mvhd = buf.indexOf("mvhd");
    buf.writeUInt32BE(0xffffffff, mvhd + 4 + 16);
    expect(estimateAudioMs(buf)).toBeNull();
  });

  it("不认识的格式返回 null", () => {
    expect(estimateAudioMs(Buffer.from("not an audio file at all"))).toBeNull();
  });

  it("超短文件不崩", () => {
    expect(estimateAudioMs(Buffer.alloc(4))).toBeNull();
    expect(estimateAudioMs(Buffer.alloc(0))).toBeNull();
  });

  it("截断的 WAV（size 超过实际）按实际长度算", () => {
    const full = wavBytes({ sampleRate: 16_000, channels: 1, bits: 16, ms: 2_000 });
    const truncated = full.subarray(0, 44 + 16_000); // 只留 0.5 秒的样本
    const ms = estimateAudioMs(truncated);
    expect(ms).not.toBeNull();
    expect(Math.abs((ms as number) - 500)).toBeLessThanOrEqual(2);
  });
});
