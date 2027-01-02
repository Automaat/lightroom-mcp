// Sensor noise of a raw file, estimated from one green plane and converted to
// the 0-255 scale of the edited photo. Covers Sony ARW (lossy compressed or
// uncompressed) and Canon CR2. Other formats report a reason instead.

export interface RawPlane { width: number; height: number; data: Uint16Array; black: number; white: number; green: [number, number] }

type Entry = { type: number; count: number; offset: number };
const TYPE_BYTES: Record<number, number> = { 1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 13: 4 };
const MAX_PIXELS = 120_000_000;

class Tiff {
  readonly little: boolean;
  constructor(readonly bytes: Buffer) {
    const order = bytes.toString("latin1", 0, 2);
    if (order !== "II" && order !== "MM") throw new Error("Not a TIFF-based raw file");
    this.little = order === "II";
  }
  u16(at: number) { return this.little ? this.bytes.readUInt16LE(at) : this.bytes.readUInt16BE(at); }
  u32(at: number) { return this.little ? this.bytes.readUInt32LE(at) : this.bytes.readUInt32BE(at); }
  directory(at: number) {
    const entries = new Map<number, Entry>();
    const count = this.u16(at);
    for (let i = 0; i < count; i++) {
      const p = at + 2 + i * 12;
      const type = this.u16(p + 2), n = this.u32(p + 4);
      const inline = (TYPE_BYTES[type] ?? 1) * n <= 4;
      entries.set(this.u16(p), { type, count: n, offset: inline ? p + 8 : this.u32(p + 8) });
    }
    return { entries, next: this.u32(at + 2 + count * 12) };
  }
  values({ type, count, offset }: Entry) {
    return Array.from({ length: Math.min(count, 4096) }, (_, i) =>
      type === 3 ? this.u16(offset + i * 2) : type === 1 || type === 7 ? this.bytes[offset + i] : this.u32(offset + i * 4));
  }
}

const first = (tiff: Tiff, entries: Map<number, Entry>, tag: number) => {
  const entry = entries.get(tag);
  return entry && tiff.values(entry)[0];
};

function checkSize(width?: number, height?: number): asserts width is number {
  if (!width || !height || width < 64 || height < 64 || width * height > MAX_PIXELS) throw new Error("Implausible raw dimensions");
}

// Sony's tone curve: four knots, slopes 1, 2, 4, 8 and 16 between them.
function sonyCurve(knots: number[]) {
  const stops = [0, ...knots.map(k => (k >> 2) & 0xfff), 4095];
  const curve = new Uint16Array(4096);
  let value = 0;
  for (let segment = 0; segment < 5; segment++) {
    for (let j = stops[segment] + 1; j <= stops[segment + 1]; j++) curve[j] = value += 1 << segment;
  }
  return curve;
}

function decodeArw2(bytes: Buffer, offset: number, width: number, height: number, curve: Uint16Array) {
  const data = new Uint16Array(width * height);
  const pixels = new Uint16Array(16);
  for (let y = 0; y < height; y++) {
    let p = offset + y * width;
    for (let x = 0; x + 30 < width || x + 31 < width;) {
      const head = bytes.readUInt32LE(p);
      const max = head & 0x7ff, min = (head >> 11) & 0x7ff, maxAt = (head >> 22) & 15, minAt = (head >>> 26) & 15;
      let shift = 0;
      while (shift < 4 && 0x80 << shift <= max - min) shift++;
      for (let i = 0, bit = 30; i < 16; i++) {
        if (i === maxAt) pixels[i] = max;
        else if (i === minAt) pixels[i] = min;
        else {
          const at = p + (bit >> 3);
          const word = bytes[at] | (at + 1 < bytes.length ? bytes[at + 1] << 8 : 0);
          pixels[i] = Math.min(0x7ff, (((word >> (bit & 7)) & 0x7f) << shift) + min);
          bit += 7;
        }
      }
      // Each block holds 16 pixels of one color; blocks alternate between both.
      for (let i = 0; i < 16; i++) data[y * width + x + i * 2] = curve[pixels[i] << 1];
      x += x & 1 ? 31 : 1;
      p += 16;
    }
  }
  return data;
}

function readArw(tiff: Tiff): RawPlane {
  const { entries: root } = tiff.directory(tiff.u32(4));
  const sub = root.get(0x14a);
  const raw = sub && tiff.values(sub).map(at => tiff.directory(at).entries).find(e => first(tiff, e, 0x106) === 32803);
  if (!raw) throw new Error("No raw image in this ARW");
  const width = first(tiff, raw, 0x100), height = first(tiff, raw, 0x101);
  checkSize(width, height);
  const compression = first(tiff, raw, 0x103);
  const offset = first(tiff, raw, 0x111), length = first(tiff, raw, 0x117);
  if (offset === undefined || length === undefined) throw new Error("This ARW compression is not supported");
  let data: Uint16Array;
  const pixels = width * height!;
  if (compression === 32767 && length === pixels) {
    const knots = raw.get(0x7010);
    if (!knots) throw new Error("This ARW has no tone curve");
    data = decodeArw2(tiff.bytes, offset, width, height!, sonyCurve(tiff.values(knots)));
  } else if (length === pixels * 2 && (compression === 1 || compression === 32767)) {
    data = new Uint16Array(pixels);
    for (let i = 0; i < pixels; i++) data[i] = tiff.u16(offset + i * 2);
  } else {
    throw new Error("This ARW compression is not supported");
  }
  const levels = raw.get(0x7310);
  return { width, height: height!, data, black: levels ? tiff.values(levels)[0] : 512, white: 16383, green: [1, 0] };
}

// Lossless JPEG (ITU T.81 process 14), predictor 1, as Canon writes it.
function decodeLosslessJpeg(bytes: Buffer, start: number, end: number) {
  const tables: { lengths: Uint8Array; symbols: Uint8Array }[] = [];
  let at = start + 2, bits = 0, columns = 0, rows = 0, components = 0;
  let order: number[] = [];
  if (bytes.readUInt16BE(start) !== 0xffd8) throw new Error("Unreadable CR2 image data");
  for (;;) {
    const marker = bytes.readUInt16BE(at), size = bytes.readUInt16BE(at + 2);
    let p = at + 4;
    if (marker === 0xffc4) {
      while (p < at + 2 + size) {
        const id = bytes[p++] & 15;
        const lengths = new Uint8Array(65536), symbols = new Uint8Array(65536);
        let code = 0, symbol = p + 16;
        for (let length = 1; length <= 16; length++) {
          for (let n = bytes[p + length - 1]; n > 0; n--) {
            const from = code << (16 - length), to = (code + 1) << (16 - length);
            lengths.fill(length, from, to);
            symbols.fill(bytes[symbol++], from, to);
            code++;
          }
          code <<= 1;
        }
        tables[id] = { lengths, symbols };
        p = symbol;
      }
    } else if (marker === 0xffc3) {
      bits = bytes[p]; rows = bytes.readUInt16BE(p + 1); columns = bytes.readUInt16BE(p + 3); components = bytes[p + 5];
      // Subsampled sRAW files hold interpolated color, not sensor data.
      for (let c = 0; c < components; c++) if (bytes[p + 7 + c * 3] !== 0x11) throw new Error("sRAW and mRAW files are not supported");
    } else if (marker === 0xffda) {
      order = Array.from({ length: bytes[p] }, (_, c) => bytes[p + 2 + c * 2] >> 4);
      if (bytes[p + 1 + bytes[p] * 2] !== 1) throw new Error("Unsupported CR2 predictor");
      at += 2 + size;
      break;
    } else if ((marker & 0xff00) !== 0xff00) throw new Error("Unreadable CR2 image data");
    at += 2 + size;
  }
  const stride = columns * components;
  checkSize(stride, rows);
  if (order.length !== components || order.some(id => !tables[id])) throw new Error("Unreadable CR2 image data");
  const data = new Uint16Array(stride * rows);
  let buffer = 0, available = 0;
  function fill() {
    while (available <= 16) {
      let byte = at < end ? bytes[at++] : 0;
      if (byte === 0xff) { if (bytes[at] === 0) at++; else { byte = 0; at = end; } }
      buffer = ((buffer << 8) | byte) & 0xffffffff;
      available += 8;
    }
  }
  const startRow = new Int32Array(components).fill(1 << (bits - 1));
  const previous = new Int32Array(components);
  for (let y = 0, out = 0; y < rows; y++) {
    previous.set(startRow);
    for (let x = 0; x < columns; x++) {
      for (let c = 0; c < components; c++) {
        fill();
        const table = tables[order[c]];
        const look = (buffer >>> (available - 16)) & 0xffff;
        const size = table.symbols[look];
        if (!table.lengths[look]) throw new Error("Unreadable CR2 image data");
        available -= table.lengths[look];
        let difference = 0;
        if (size === 16) difference = -32768;
        else if (size > 0) {
          fill();
          difference = (buffer >>> (available - size)) & ((1 << size) - 1);
          available -= size;
          if (difference < 1 << (size - 1)) difference -= (1 << size) - 1;
        }
        previous[c] += difference;
        if (x === 0) startRow[c] = previous[c];
        data[out++] = previous[c];
      }
    }
  }
  return { data, width: stride, height: rows, bits };
}

const mean = (values: number[]) => values.reduce((a, b) => a + b, 0) / values.length;

function readCr2(tiff: Tiff): RawPlane {
  let at = tiff.u32(4), raw: Map<number, Entry> | undefined;
  const { entries: root } = tiff.directory(at);
  for (let i = 0; i < 4 && at; i++) ({ entries: raw, next: at } = tiff.directory(at));
  const offset = raw && first(tiff, raw, 0x111), length = raw && first(tiff, raw, 0x117);
  if (!raw || offset === undefined || length === undefined) throw new Error("No raw image in this CR2");
  const jpeg = decodeLosslessJpeg(tiff.bytes, offset, offset + length);
  const { width, height } = jpeg;
  const slices = raw.get(0xc640);
  let data = jpeg.data;
  const [count, sliceWidth, lastWidth] = slices ? tiff.values(slices) : [0, 0, 0];
  // A single slice can name a width other than the stored one (PowerShot G16).
  const fullWidth = count > 0 ? count * sliceWidth + lastWidth : width;
  const fullHeight = width * height / fullWidth;
  if (!Number.isInteger(fullHeight)) throw new Error("Unreadable CR2 slices");
  if (count > 0) {
    data = new Uint16Array(jpeg.data.length);
    for (let slice = 0, from = 0; slice <= count; slice++) {
      const w = slice < count ? sliceWidth : lastWidth;
      for (let y = 0; y < fullHeight; y++, from += w) data.set(jpeg.data.subarray(from, from + w), y * fullWidth + slice * sliceWidth);
    }
  }
  // Canon's SensorInfo gives the active area. The masked columns left of it are black.
  let left = 0, top = 0, right = fullWidth - 1, bottom = fullHeight - 1;
  const exif = first(tiff, root, 0x8769);
  const maker = exif !== undefined ? tiff.directory(exif).entries.get(0x927c) : undefined;
  const info = maker && tiff.directory(maker.offset).entries.get(0xe0);
  if (info && info.count >= 9) {
    const v = tiff.values(info);
    if (v[1] === fullWidth && v[7] < fullWidth && v[8] < fullHeight && v[5] < v[7] && v[6] < v[8]) [left, top, right, bottom] = v.slice(5, 9);
  }
  let black = jpeg.bits === 12 ? 128 : 2048;
  if (left >= 16) {
    const masked: number[] = [];
    // Light reaches the last columns before the active area.
    for (let y = top; y <= bottom; y += 7) for (let x = 4; x < left / 2; x++) masked.push(data[y * fullWidth + x]);
    const level = mean(masked);
    if (level > 0 && level < (1 << jpeg.bits) / 6) black = level;
  }
  const w = (right - left + 1) & ~1, h = (bottom - top + 1) & ~1;
  const active = new Uint16Array(w * h);
  for (let y = 0; y < h; y++) active.set(data.subarray((top + y) * fullWidth + left, (top + y) * fullWidth + left + w), y * w);
  // The two green sites of a Bayer tile see the same color; red and blue do not.
  let main = 0, other = 0;
  for (let y = 0; y < h; y += 14) {
    for (let x = 0; x < w; x += 14) {
      const i = y * w + x;
      main += Math.abs(active[i] - active[i + w + 1]);
      other += Math.abs(active[i + 1] - active[i + w]);
    }
  }
  return { width: w, height: h, data: active, black, white: (1 << jpeg.bits) - 1, green: main < other ? [0, 0] : [1, 0] };
}

export function decodeRaw(bytes: Buffer, extension: string): RawPlane {
  try {
    if (extension === "arw") return readArw(new Tiff(bytes));
    if (extension === "cr2") return readCr2(new Tiff(bytes));
  } catch (e) {
    throw (e as Partial<Error>).name === "RangeError" ? new Error("Damaged or truncated raw file") : e;
  }
  throw new Error("Raw noise is measured for ARW and CR2 files only");
}

const quantile = (sorted: ArrayLike<number>, q: number) => sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))];

// Variance as a function of signal (both 0-1): var = gain * signal + read.
export function noiseModel(raw: RawPlane) {
  const { width, data, black, white, green: [gx, gy] } = raw;
  const w = width >> 1, h = raw.height >> 1, size = 16;
  const scale = 1 / (white - black);
  const at = (x: number, y: number) => data[(2 * y + gy) * width + 2 * x + gx];
  const blocks: { signal: number; sd: number }[] = [];
  for (let by = 1; by + size < h; by += size) {
    for (let bx = 1; bx + size < w; bx += size) {
      let sum = 0, square = 0, signal = 0, clipped = false;
      for (let y = by; y < by + size; y++) {
        for (let x = bx; x < bx + size; x++) {
          const v = at(x, y);
          if (v >= white * 0.97) clipped = true;
          const r = v - (at(x - 1, y) + at(x + 1, y) + at(x, y - 1) + at(x, y + 1)) / 4;
          sum += r; square += r * r; signal += v;
        }
      }
      if (clipped) continue;
      const n = size * size;
      const sd = Math.sqrt(Math.max(0, square / n - (sum / n) ** 2) / 1.25) * scale;
      blocks.push({ signal: Math.max(0, (signal / n - black) * scale), sd });
    }
  }
  if (blocks.length < 200) throw new Error("Too few unclipped areas to measure noise");
  blocks.sort((a, b) => a.signal - b.signal);
  const levels = Math.min(16, Math.floor(blocks.length / 100));
  const points = Array.from({ length: levels }, (_, i) => {
    const group = blocks.slice(Math.floor(i * blocks.length / levels), Math.floor((i + 1) * blocks.length / levels));
    const sd = quantile(group.map(b => b.sd).sort((a, b) => a - b), 0.1) * 1.07;
    return { signal: mean(group.map(b => b.signal)), variance: sd * sd };
  });
  // Relative weights keep the bright levels from dominating the fit.
  let s = 0, sx = 0, sy = 0, sxx = 0, sxy = 0;
  for (const { signal: x, variance: y } of points) {
    const weight = 1 / Math.max(y, 1e-12) ** 2;
    s += weight; sx += weight * x; sy += weight * y; sxx += weight * x * x; sxy += weight * x * y;
  }
  const spread = s * sxx - sx * sx;
  let gain = spread > 0 ? (s * sxy - sx * sy) / spread : 0;
  let read = (sy - gain * sx) / s;
  if (gain < 0) { gain = 0; read = sy / s; }
  if (read < 0) { read = 0; gain = sxy / sxx; }
  return { gain, read, signals: blocks.map(b => b.signal) };
}

const encode = (v: number) => 255 * (v <= 0 ? 0 : v >= 1 ? 1 : v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055);

// Approximates the edited photo: one stop of base brightening, Exposure,
// a Shadows lift that fades out above the dark tones, then the sRGB curve.
export function displayNoise(model: ReturnType<typeof noiseModel>, exposure = 0, shadows = 0) {
  const scale = 2 ** (exposure + 1);
  const noise = model.signals.map(signal => {
    const sd = Math.sqrt(model.gain * signal + model.read);
    // Lightroom lifts shadows by area, so noise and its surroundings get the same gain.
    const gain = scale * 2 ** (shadows / 100 * 1.2 * Math.exp(-signal * scale / 0.12));
    const low = Math.max(0, signal - sd / 2);
    return encode(gain * (low + sd)) - encode(gain * low);
  }).sort((a, b) => a - b);
  return Math.round(quantile(noise, 0.5) * 10) / 10;
}
