import { constants } from "node:fs";
import { open } from "node:fs/promises";
import path from "node:path";
import jpeg from "jpeg-js";
import { isSrgbProfile } from "./reference-profile.js";

const MAX_BYTES = 4 * 1024 * 1024;

function check(valid: unknown, detail = "corrupt or unsupported baseline JPEG"): asserts valid {
  if (!valid) throw new Error("Cannot compare JPEG: " + detail);
}

function exif(data: Buffer) {
  const order = data.toString("latin1", 0, 2);
  check(order === "II" || order === "MM", "invalid EXIF byte order");
  const short = (i: number) => order === "II" ? data.readUInt16LE(i) : data.readUInt16BE(i);
  const long = (i: number) => order === "II" ? data.readUInt32LE(i) : data.readUInt32BE(i);
  check(short(2) === 42, "invalid EXIF header");
  function directory(offset: number) {
    check(offset >= 8 && offset + 2 <= data.length, "invalid EXIF offset");
    const count = short(offset);
    check(offset + 6 + count * 12 <= data.length, "truncated EXIF directory");
    const fields = new Map<number, number>();
    for (let i = 0; i < count; i++) {
      const pos = offset + 2 + i * 12;
      const tag = short(pos);
      if (![0x112, 0x8769, 0xa001].includes(tag)) continue;
      const pointer = tag === 0x8769;
      check(!fields.has(tag) && short(pos + 2) === (pointer ? 4 : 3) && long(pos + 4) === 1,
        "duplicate or invalid EXIF field");
      fields.set(tag, pointer ? long(pos + 8) : short(pos + 8));
    }
    return fields;
  }
  const main = directory(long(4));
  const orientation = main.get(0x112) ?? 1;
  check(orientation >= 1 && orientation <= 8, "invalid EXIF orientation");
  const ptr = main.get(0x8769);
  const details = ptr === undefined ? undefined : directory(ptr);
  check(!details?.has(0x112) && !(main.has(0xa001) && details?.has(0xa001)), "ambiguous EXIF");
  return { orientation, space: details?.get(0xa001) ?? main.get(0xa001) };
}

function metadata(bytes: Buffer) {
  check(bytes.length <= MAX_BYTES && bytes.readUInt16BE(0) === 0xffd8 && bytes.readUInt16BE(bytes.length - 2) === 0xffd9);
  let frame = false, scan = false;
  let tags: ReturnType<typeof exif> | undefined;
  let icc: Buffer | undefined;
  let offset = 2;
  for (let segments = 0; offset < bytes.length - 2; segments++) {
    check(segments < 128 && bytes[offset] === 0xff);
    const marker = bytes[offset + 1], size = bytes.readUInt16BE(offset + 2);
    check(size >= 2 && offset + 2 + size <= bytes.length - 2);
    const data = bytes.subarray(offset + 4, offset + 2 + size);
    offset += 2 + size;
    if (marker === 0xe1 && data.toString("latin1", 0, 4) === "Exif") {
      check(!tags && data[4] === 0 && data[5] === 0, "invalid or duplicate EXIF");
      tags = exif(data.subarray(6));
    } else if (marker === 0xe2) {
      check(!icc && data.toString("latin1", 0, 12) === "ICC_PROFILE\0" && data[12] === 1 && data[13] === 1,
        "unsupported, duplicate or incomplete ICC profile");
      icc = data.subarray(14);
      check(isSrgbProfile(icc), "only sRGB matrix ICC profiles are supported");
    } else if (marker === 0xee) {
      check(data.toString("latin1", 0, 5) === "Adobe" && data[11] === 1, "unsupported Adobe color transform");
    } else if (marker === 0xdb) {
      check(data.length > 0 && data.length <= 260 && data.length % 65 === 0);
      for (let i = 0; i < data.length; i += 65) {
        check(data[i] <= 3 && !data.subarray(i + 1, i + 65).includes(0), "invalid quantization table");
      }
    } else if (marker === 0xc4) {
      check(data.length > 0 && data.length <= 8 * (17 + 256));
      for (let i = 0; i < data.length;) {
        check(i + 17 <= data.length && (data[i] & 0xec) === 0);
        const symbols = data.subarray(i + 1, i + 17).reduce((sum, n) => sum + n, 0);
        i += 17 + symbols;
        check(symbols > 0 && symbols <= 256 && i <= data.length, "invalid Huffman table");
      }
    } else if (marker === 0xc0) {
      check(!frame && data.length === 15 && data[0] === 8 && data[5] === 3, "expected 8-bit YCbCr JPEG");
      const height = data.readUInt16BE(1), width = data.readUInt16BE(3);
      check(width && height && Math.max(width, height) <= 4096 && width * height <= 4_000_000,
        "invalid dimensions (max 4096 px per edge and 4 MP)");
      check(data[6] === 1 && data[9] === 2 && data[12] === 3 &&
        [0x11, 0x21, 0x12, 0x22].includes(data[7]) && data[10] === 0x11 && data[13] === 0x11,
        "unsupported JPEG components or sampling");
      frame = true;
    } else if (marker === 0xda) {
      check(frame && data.length === 10 && data[0] === 3 && data[1] === 1 && data[3] === 2 && data[5] === 3 &&
        data[7] === 0 && data[8] === 63 && data[9] === 0 && offset < bytes.length - 2);
      // One complete scan. Do not ignore a late profile, a second image or an early end marker.
      while (offset < bytes.length - 2) {
        if (bytes[offset++] === 0xff) check(bytes[offset++] === 0);
      }
      scan = true;
    } else {
      check(marker === 0xfe || (marker >= 0xe0 && marker <= 0xef));
    }
  }
  check(scan);
  check(tags?.space === undefined || tags.space === 1 || (tags.space === 65535 && icc),
    "unsupported EXIF color space, export as sRGB");
  const profile = icc ? "sRGB (verified ICC)" : tags?.space === 1 ? "sRGB (EXIF, no ICC)" : "Assumed sRGB (no ICC or EXIF color space)";
  return { orientation: tags?.orientation ?? 1, profile };
}

function orient(image: jpeg.RawImageData<Uint8Array>, orientation: number) {
  if (orientation === 1) return image;
  const swap = orientation >= 5;
  const width = swap ? image.height : image.width, height = swap ? image.width : image.height;
  const flipX = [2, 3, 6, 7].includes(orientation), flipY = [3, 4, 7, 8].includes(orientation);
  const data = new Uint8Array(image.data.length);
  for (let y = 0; y < image.height; y++) {
    for (let x = 0; x < image.width; x++) {
      const u = swap ? y : x, v = swap ? x : y;
      const dest = ((flipY ? height - 1 - v : v) * width + (flipX ? width - 1 - u : u)) * 3;
      const src = (y * image.width + x) * 3;
      for (let c = 0; c < 3; c++) data[dest + c] = image.data[src + c];
    }
  }
  return { width, height, data };
}

export function decodeComparison(bytes: Buffer) {
  try {
    const { orientation, profile } = metadata(bytes);
    const image = jpeg.decode(bytes, {
      useTArray: true, formatAsRGBA: false, tolerantDecoding: false, maxResolutionInMP: 4, maxMemoryUsageInMB: 128,
    });
    return { ...orient(image, orientation), orientation, profile };
  } catch (error) {
    if (error instanceof Error && error.message.startsWith("Cannot compare JPEG:")) throw error;
    throw new Error("Cannot compare JPEG: corrupt JPEG or invalid metadata");
  }
}

export async function readReference(file: string) {
  if (!path.isAbsolute(file) || !/\.jpe?g$/i.test(file) || /^[\\/]{2}/.test(file)) {
    throw new Error("reference_path must be an absolute local .jpg or .jpeg file");
  }
  const handle = await open(file, constants.O_RDONLY | constants.O_NONBLOCK | constants.O_NOFOLLOW);
  try {
    const stat = await handle.stat();
    const { size } = stat;
    check(stat.isFile() && size > 0 && size <= MAX_BYTES, "expected a regular file up to 4 MiB");
    const bytes = Buffer.alloc(size + 1);
    let offset = 0;
    while (offset < bytes.length) {
      const { bytesRead } = await handle.read(bytes, offset, bytes.length - offset, offset);
      if (!bytesRead) break;
      offset += bytesRead;
    }
    check(offset === size, "reference changed during read");
    return decodeComparison(bytes.subarray(0, size));
  } finally {
    await handle.close();
  }
}
