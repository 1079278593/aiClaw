/**
 * 估计音频时长，用于 ASR 前的误触判断。
 *
 * 只需要「够不够 300ms」这一档精度，所以不解析完整容器：
 * - WAV：读 `data` chunk 长度 ÷ 字节率
 * - M4A/MP4：读 `mvhd` box 的 duration / timescale
 * - 其它（mp3/ogg/webm…）：解析不了就返回 null，由调用方放行
 *
 * 返回 null 表示「未知」，不是「0 秒」——调用方必须区别对待，
 * 否则未知格式的合法录音会被当成误触丢掉。
 */
export function estimateAudioMs(buf: Buffer): number | null {
  if (buf.length < 12) return null;
  const wav = estimateWavMs(buf);
  if (wav !== null) return wav;
  const mp4 = estimateMp4Ms(buf);
  if (mp4 !== null) return mp4;
  return null;
}

function estimateWavMs(buf: Buffer): number | null {
  if (buf.toString("ascii", 0, 4) !== "RIFF" || buf.toString("ascii", 8, 12) !== "WAVE") {
    return null;
  }
  // 顺序遍历 chunk，收集 fmt 与 data。
  let offset = 12;
  let byteRate = 0;
  while (offset + 8 <= buf.length) {
    const id = buf.toString("ascii", offset, offset + 4);
    const size = buf.readUInt32LE(offset + 4);
    const body = offset + 8;
    if (id === "fmt " && body + 16 <= buf.length) {
      byteRate = buf.readUInt32LE(body + 8);
    } else if (id === "data") {
      if (byteRate <= 0) return null;
      // size 可能超过实际剩余字节（截断文件），取较小值。
      const available = Math.max(0, Math.min(size, buf.length - body));
      return Math.round((available / byteRate) * 1000);
    }
    // chunk 按 2 字节对齐。
    offset = body + size + (size % 2);
  }
  return null;
}

function estimateMp4Ms(buf: Buffer): number | null {
  // ftyp 在偏移 4；也接受 direct mdat 开头的碎片化文件。
  const boxType = buf.toString("ascii", 4, 8);
  if (boxType !== "ftyp" && boxType !== "moov" && boxType !== "mdat" && boxType !== "free") {
    return null;
  }
  const mvhd = findBox(buf, "mvhd", 0, buf.length);
  if (!mvhd) return null;
  const { body } = mvhd;
  if (body + 4 > buf.length) return null;
  const version = buf[body];
  // version 0: timescale 在 body+12，duration 在 body+16（各 4 字节）
  // version 1: timescale 在 body+20，duration 在 body+24（duration 8 字节）
  if (version === 1) {
    if (body + 32 > buf.length) return null;
    const timescale = buf.readUInt32BE(body + 20);
    const duration = Number(buf.readBigUInt64BE(body + 24));
    if (timescale <= 0) return null;
    return Math.round((duration / timescale) * 1000);
  }
  if (body + 20 > buf.length) return null;
  const timescale = buf.readUInt32BE(body + 12);
  const duration = buf.readUInt32BE(body + 16);
  if (timescale <= 0) return null;
  // 0xFFFFFFFF 表示「未知时长」（分片 mp4 常见）。
  if (duration === 0xffffffff) return null;
  return Math.round((duration / timescale) * 1000);
}

/**
 * 在 [start, end) 里递归找 box，返回其内容起点。
 * mvhd 通常在 moov 里，所以要往下钻两层。
 */
function findBox(
  buf: Buffer,
  target: string,
  start: number,
  end: number,
  depth = 0,
): { body: number } | null {
  if (depth > 3) return null;
  let offset = start;
  while (offset + 8 <= end) {
    const size = buf.readUInt32BE(offset);
    const type = buf.toString("ascii", offset + 4, offset + 8);
    const headerEnd = offset + 8;
    if (type === target) return { body: headerEnd };
    if (size < 8) {
      // size 0 = 到文件末尾；size 1 = 64 位扩展长度。
      if (size === 0) return null;
      if (size === 1 && offset + 16 <= end) {
        const large = Number(buf.readBigUInt64BE(offset + 8));
        if (large < 16) return null;
        const inner = findBox(buf, target, offset + 16, Math.min(end, offset + large), depth + 1);
        if (inner) return inner;
        offset += large;
        continue;
      }
      return null;
    }
    if (isContainerBox(type)) {
      const inner = findBox(buf, target, headerEnd, Math.min(end, offset + size), depth + 1);
      if (inner) return inner;
    }
    offset += size;
  }
  return null;
}

function isContainerBox(type: string): boolean {
  return type === "moov" || type === "trak" || type === "mdia" || type === "minf";
}
