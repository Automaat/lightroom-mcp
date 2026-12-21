import { describe, expect, it } from "@jest/globals";
import jpeg from "jpeg-js";
import { decodeComparison } from "../src/reference-jpeg.js";
import { measureReference } from "../src/reference-match.js";

function chart() {
  const width = 48, height = 32;
  const patches = [[0, 0, 0], [255, 0, 0], [255, 255, 255], [64, 64, 64], [0, 255, 0], [192, 192, 192]];
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      data.set(patches[Math.floor(y / 16) * 3 + Math.floor(x / 16)], (y * width + x) * 4);
    }
  }
  return jpeg.encode({ data, width, height }, 100).data;
}

const input = chart();
function insert(...markers: Buffer[]) {
  return Buffer.concat([input.subarray(0, 2), ...markers, input.subarray(2)]);
}

function app(id: number, data: Buffer) {
  const header = Buffer.from([255, id, 0, 0]);
  header.writeUInt16BE(data.length + 2, 2);
  return Buffer.concat([header, data]);
}

function exif(orientation: number, space = 1, big = false) {
  const data = Buffer.alloc(56);
  data.write(big ? "MM" : "II");
  const short = big ? data.writeUInt16BE.bind(data) : data.writeUInt16LE.bind(data);
  const long = big ? data.writeUInt32BE.bind(data) : data.writeUInt32LE.bind(data);
  short(42, 2); long(8, 4); short(2, 8);
  short(0x112, 10); short(3, 12); long(1, 14); short(orientation, 18);
  short(0x8769, 22); short(4, 24); long(1, 26); long(38, 30);
  short(1, 38); short(0xa001, 40); short(3, 42); long(1, 44); short(space, 48);
  return app(0xe1, Buffer.concat([Buffer.from("Exif\0\0"), data]));
}

function profile() {
  const data = Buffer.alloc(304);
  data.writeUInt32BE(data.length); data[8] = 4;
  data.write("mntrRGB XYZ ", 12); data.write("acsp", 36);
  data.writeUInt32BE(6, 128);
  const tags = ["rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC"];
  tags.forEach((name, i) => {
    const pos = 132 + i * 12;
    data.write(name, pos);
    data.writeUInt32BE(204 + Math.min(i, 3) * 20, pos + 4);
    data.writeUInt32BE(i < 3 ? 20 : 40, pos + 8);
  });
  const matrix = [[0.4361, 0.2225, 0.0139], [0.3851, 0.7169, 0.0971], [0.1431, 0.0606, 0.7142]];
  matrix.forEach((row, i) => {
    data.write("XYZ ", 204 + i * 20);
    row.forEach((v, j) => data.writeInt32BE(Math.round(v * 65536), 212 + i * 20 + j * 4));
  });
  data.write("para", 264); data.writeUInt16BE(4, 272);
  [2.4, 0.94787, 0.05213, 0.0774, 0.04045, 0, 0].forEach((v, i) =>
    data.writeInt32BE(Math.round(v * 65536), 276 + i * 4));
  return data;
}

const icc = (data: Buffer) => app(0xe2, Buffer.concat([Buffer.from("ICC_PROFILE\0\x01\x01"), data]));

describe("reference JPEG", () => {
  it("measures known black, red and white patches in Lab with channel clipping", () => {
    const result = measureReference(decodeComparison(input), [0, 1, 2].map(n => ({
      name: String(n), x: n / 3, y: 0, width: 1 / 3, height: 0.5,
    })));
    expect(result.profile).toContain("Assumed sRGB");
    expect(result.shadow_fraction).toBeCloseTo(1 / 6, 4);
    expect(result.highlight_fraction).toBeCloseTo(1 / 6, 4);
    const [black, red, white] = result.regions;
    expect(black.lightness).toBeCloseTo(0);
    expect(white.lightness).toBeCloseTo(100);
    expect(red.lightness).toBeCloseTo(53.2, 0);
    expect(red.cast.a).toBeCloseTo(80, 0);
    expect(red.cast.b).toBeCloseTo(67, 0);
    expect(red.clipping.red.highlight_fraction).toBe(1);
    expect(red.clipping.blue.shadow_fraction).toBe(1);
  });

  it.each([
    [1, 0, 255], [2, 255, 0], [3, 192, 64], [4, 64, 192],
    [5, 0, 64], [6, 64, 0], [7, 192, 255], [8, 255, 192],
  ])("orients the displayed corners before regional reads (EXIF %i)", (orientation, left, right) => {
    const image = decodeComparison(insert(exif(orientation, 1, orientation % 2 === 0)));
    expect(image.profile).toMatch(/sRGB .*EXIF/);
    expect([image.width, image.height]).toEqual(orientation > 4 ? [32, 48] : [48, 32]);
    expect(image.data[0]).toBe(left);
    expect(image.data[(image.width - 1) * 3]).toBe(right);
  });

  it("checks actual matrix and transfer curves, rejects mislabeled and incomplete profiles", () => {
    expect(decodeComparison(insert(icc(profile()))).profile).toContain("verified ICC");
    for (const pos of [0, 36, 136, 212, 276]) {
      const bad = profile();
      bad.write("sRGB", pos);
      expect(() => decodeComparison(insert(icc(bad)))).toThrow(/ICC/);
    }
    const split = icc(profile());
    split[17] = 2;
    expect(() => decodeComparison(insert(split))).toThrow(/ICC/);
    expect(() => decodeComparison(insert(icc(profile()), icc(profile())))).toThrow(/ICC/);
    expect(() => decodeComparison(insert(icc(profile()), exif(1, 2)))).toThrow(/color space/);
  });

  it("rejects ambiguous EXIF, malformed input, unsupported sampling and oversized or empty dimensions", () => {
    const badOffset = exif(1);
    badOffset.writeUInt32LE(65535, 14);
    for (const bytes of [
      insert(exif(0)), insert(exif(9)), insert(exif(1), exif(2)), insert(exif(1, 65535)), insert(badOffset),
      input.subarray(0, -2), Buffer.concat([input, input]), Buffer.from("invalid"),
      Buffer.concat([input.subarray(0, -80), input.subarray(-2)]),
    ]) expect(() => decodeComparison(bytes)).toThrow(/JPEG/);
    for (const [width, height] of [[0, 10], [10, 0], [4097, 32], [2001, 2001]]) {
      const bytes = Buffer.from(input);
      const start = bytes.indexOf(Buffer.from([0xff, 0xc0]));
      bytes.writeUInt16BE(height, start + 5);
      bytes.writeUInt16BE(width, start + 7);
      expect(() => decodeComparison(bytes)).toThrow(/dimensions/);
    }
    const cmyk = Buffer.from(input);
    cmyk[cmyk.indexOf(Buffer.from([0xff, 0xc0])) + 9] = 4;
    expect(() => decodeComparison(cmyk)).toThrow(/YCbCr/);
  });
});
