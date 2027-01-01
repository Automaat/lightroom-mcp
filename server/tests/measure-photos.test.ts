import { copyFile, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from '@jest/globals';
import jpeg from 'jpeg-js';
import type { PluginResponse } from '../src/dispatcher.js';
import { measurePhotos } from '../src/measure-photos.js';
import { decodeRaw, displayNoise, noiseModel } from '../src/raw-noise.js';
import { measureTilt } from '../src/tilt.js';
import { createCallToolHandler } from '../src/tool-handler.js';

function random(seed: number) {
  let s = seed;
  const uniform = () => (s = (s * 48271) % 2147483647) / 2147483647;
  return { uniform, normal: () => Math.sqrt(-2 * Math.log(uniform())) * Math.cos(2 * Math.PI * uniform()) };
}

// Little-endian TIFF from [tag, values] lists. SHORT values, LONG for big ones.
function ifd(at: number, entries: [number, number[]][], next = 0) {
  const table = Buffer.alloc(6 + entries.length * 12), extra: Buffer[] = [];
  let free = at + table.length;
  table.writeUInt16LE(entries.length, 0);
  entries.forEach(([tag, values], i) => {
    const long = values.some(v => v > 0xffff), size = long ? 4 : 2;
    const data = Buffer.alloc(Math.max(4, values.length * size));
    values.forEach((v, j) => long ? data.writeUInt32LE(v, j * 4) : data.writeUInt16LE(v, j * 2));
    const p = 2 + i * 12;
    table.writeUInt16LE(tag, p); table.writeUInt16LE(long ? 4 : 3, p + 2); table.writeUInt32LE(values.length, p + 4);
    if (values.length * size <= 4) data.copy(table, p + 8);
    else { table.writeUInt32LE(free, p + 8); extra.push(data); free += data.length; }
  });
  table.writeUInt32LE(next, table.length - 4);
  return Buffer.concat([table, ...extra]);
}

const header = Buffer.from([0x49, 0x49, 42, 0, 8, 0, 0, 0]);
const DATA = 1024;

function arw(width: number, height: number, compression: number, data: Buffer) {
  const root = ifd(8, [[0x14a, [200]]]);
  const raw = ifd(200, [[0x100, [width]], [0x101, [height]], [0x103, [compression]], [0x106, [32803]],
    [0x111, [DATA]], [0x117, [data.length]], [0x7010, [8000, 10400, 12900, 14100]], [0x7310, [512, 512, 512, 512]]]);
  const head = Buffer.alloc(DATA);
  header.copy(head); root.copy(head, 8); raw.copy(head, 200);
  return Buffer.concat([head, data]);
}

function plain(width: number, height: number, value: (x: number, y: number) => number) {
  const data = Buffer.alloc(width * height * 2);
  for (let i = 0; i < width * height; i++) {
    data.writeUInt16LE(Math.max(0, Math.min(16383, Math.round(value(i % width, Math.floor(i / width))))), i * 2);
  }
  return arw(width, height, 1, data);
}

// One Sony block: 11-bit max and min, their positions, then 14 7-bit steps.
function sonyBlock(values: number[], shift: number) {
  const max = Math.max(...values), min = Math.min(...values);
  const maxAt = values.indexOf(max), minAt = values.indexOf(min);
  let bits = BigInt(max) | BigInt(min) << 11n | BigInt(maxAt) << 22n | BigInt(minAt) << 26n, at = 30n;
  values.forEach((v, i) => {
    if (i === maxAt || i === minAt) return;
    bits |= BigInt((v - min) >> shift) << at;
    at += 7n;
  });
  return Buffer.from(Array.from({ length: 16 }, (_, i) => Number(bits >> BigInt(8 * i) & 255n)));
}

describe('raw noise', () => {
  const WIDTH = 1536, HEIGHT = 1024, GAIN = 4e-4, READ = 2e-6;

  function noisy() {
    const { normal } = random(7);
    return plain(WIDTH, HEIGHT, x => {
      const signal = 0.01 + 0.5 * x / WIDTH;
      return 512 + 15871 * (signal + normal() * Math.sqrt(GAIN * signal + READ));
    });
  }

  it('recovers a known noise model and scales it with the edit', () => {
    const model = noiseModel(decodeRaw(noisy(), 'arw'));
    for (const signal of [0.05, 0.2, 0.45]) {
      const ratio = (model.gain * signal + model.read) / (GAIN * signal + READ);
      expect(ratio).toBeGreaterThan(0.7);
      expect(ratio).toBeLessThan(1.3);
    }
    expect(displayNoise(model, -1)).toBeLessThan(displayNoise(model));
    expect(displayNoise(model, -2, 80)).toBeGreaterThan(displayNoise(model, -2));
  });

  it('unpacks compressed Sony blocks through the tone curve', () => {
    const width = 64, height = 64;
    const even = Array.from({ length: 16 }, (_, i) => 300 + i * 4), odd = Array.from({ length: 16 }, (_, i) => 900 + i * 32);
    const row = Buffer.concat([sonyBlock(even, 0), sonyBlock(odd, 2), sonyBlock(even, 0), sonyBlock(odd, 2)]);
    const raw = decodeRaw(arw(width, height, 32767, Buffer.concat(Array<Buffer>(height).fill(row))), 'arw');
    expect(raw).toMatchObject({ width, height, black: 512 });
    // Below the first knot (2000) the curve doubles nothing: value = 2 * code.
    expect([...raw.data.subarray(0, 6)]).toEqual([600, 1800, 608, 1864, 616, 1928]);
    expect(raw.data[32]).toBe(600);
    // Code 1380 * 2 = 2760 lies in the third segment: 2000 + 600 * 2 + 160 * 4.
    expect(raw.data[31]).toBe(2000 + 600 * 2 + 160 * 4);
  });

  it('names unsupported and damaged files', () => {
    expect(() => decodeRaw(Buffer.alloc(10), 'nef')).toThrow(/ARW and CR2/);
    expect(() => decodeRaw(Buffer.from('not a raw file'), 'arw')).toThrow(/TIFF/);
    expect(() => decodeRaw(arw(64, 64, 7, Buffer.alloc(64)), 'arw')).toThrow(/not supported/);
    expect(() => decodeRaw(noisy().subarray(0, 900), 'arw')).toThrow(/truncated/);
    expect(() => noiseModel(decodeRaw(plain(128, 128, () => 16383), 'arw'))).toThrow(/Too few/);
  });

  it.each([['two slices', [1, 64, 64], 64], ['one slice of another width', [0, 0, 112], 128]])('decodes a lossless CR2 with %s', (_name, slices, cut) => {
    const width = 128, height = 64;
    const value = (x: number, y: number) => 300 + ((x * 7 + y * 13) % 50);
    const order: number[] = [];
    for (let from = 0; from < width; from += cut) {
      for (let y = 0; y < height; y++) for (let x = from; x < from + cut; x++) order.push(value(x, y));
    }
    // Sixteen 4-bit codes cannot include all ones, so code 15 uses 5 bits. Two components, 64 columns.
    let bits = '';
    const start = [2048, 2048];
    for (let y = 0, i = 0; y < height; y++) {
      const previous = [...start];
      for (let x = 0; x < width; x++, i++) {
        const c = x % 2, difference = order[i] - previous[c];
        previous[c] = order[i];
        if (x < 2) start[c] = order[i];
        const size = difference === 0 ? 0 : 32 - Math.clz32(Math.abs(difference));
        bits += size.toString(2).padStart(4, '0');
        if (size) bits += (difference > 0 ? difference : difference + (1 << size) - 1).toString(2).padStart(size, '0');
      }
    }
    const scan: number[] = [];
    for (let i = 0; i < bits.length; i += 8) {
      const byte = parseInt(bits.slice(i, i + 8).padEnd(8, '1'), 2);
      scan.push(byte, ...(byte === 255 ? [0] : []));
    }
    const lengths = [0, 0, 0, 15, ...Array<number>(12).fill(0)];
    const image = Buffer.from([0xff, 0xd8,
      0xff, 0xc4, 0, 34, 0, ...lengths, ...Array.from({ length: 15 }, (_, i) => i),
      0xff, 0xc3, 0, 14, 12, 0, height, 0, width / 2, 2, 1, 0x11, 0, 2, 0x11, 0,
      0xff, 0xda, 0, 10, 2, 1, 0, 2, 0, 1, 0, 0, ...scan, 0xff, 0xd9]);
    const head = Buffer.alloc(DATA);
    header.copy(head);
    [8, 100, 200].forEach((at, i, all) => ifd(at, [[0x100, [1]]], all[i + 1] ?? 300).copy(head, at));
    ifd(300, [[0x111, [DATA]], [0x117, [image.length]], [0xc640, slices]]).copy(head, 300);
    const raw = decodeRaw(Buffer.concat([head, image]), 'cr2');
    expect(raw).toMatchObject({ width, height, black: 128, white: 4095 });
    expect([...raw.data]).toEqual(Array.from({ length: width * height }, (_, i) => value(i % width, Math.floor(i / width))));
  });
});

function wall(degrees: number, perspective: number) {
  const width = 1024, height = 683, luma = new Uint8Array(width * height);
  const { uniform } = random(3);
  const lean = -Math.tan(degrees * Math.PI / 180);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      let v = 90 + 8 * uniform();
      [-0.42, -0.35, -0.2, -0.05, 0.1, 0.22, 0.37, 0.45].forEach((c, i) => {
        if (y < height * (0.1 + 0.05 * i) || y > height * (0.6 + 0.04 * i)) return;
        const edge = (c + 0.5) * width + (lean + perspective * c) * (y - height / 2);
        v += (i % 2 ? 50 : -50) * Math.max(0, Math.min(1, x - edge + 0.5));
      });
      luma[y * width + x] = v;
    }
  }
  return { width, height, luma };
}

describe('tilt', () => {
  it.each([[0, 0], [1.5, 0], [-2.3, 0], [1.2, 0.12], [-0.8, -0.1]])('separates %d degrees from perspective %d', (degrees, perspective) => {
    const tilt = measureTilt(wall(degrees, perspective));
    expect(tilt.degrees).toBeCloseTo(degrees, 1);
    expect(tilt.lines).toBe(8);
  });

  it('gives no angle without straight edges', () => {
    const { uniform } = random(5);
    const luma = Uint8Array.from({ length: 400 * 300 }, () => 255 * uniform());
    expect(measureTilt({ width: 400, height: 300, luma })).toMatchObject({ degrees: null });
  });
});

describe('measure_photos', () => {
  let folder: string, file: string;
  beforeAll(async () => {
    folder = await mkdtemp(path.join(tmpdir(), 'measure-'));
    file = path.join(folder, 'flat.ARW');
    const { normal } = random(11);
    await writeFile(file, plain(512, 512, x => 800 + 8 * x + 40 * normal()));
  });
  afterAll(() => rm(folder, { recursive: true }));

  const data = Buffer.alloc(100 * 100 * 4, 255);
  data.fill(0, 0, 100 * 25 * 4);
  const encoded = jpeg.encode({ width: 100, height: 100, data }, 100).data.toString('base64');
  const call = async (action: string, params: unknown): Promise<PluginResponse> => {
    const id = (params as { photo_id?: number; photo_ids?: number[] });
    if (action === 'get_photo_preview') {
      return id.photo_id === 2 ? { id: '1', error: 'error loading thumb' } : { id: '1', result: { image: { data: encoded } } };
    }
    return { id: '1', result: { photos: id.photo_ids?.[0] === 2 ? [] : [{ path: file, developSettings: { basic: { exposure: 0 } } }] } };
  };

  it('measures each photo and keeps per-photo errors apart', async () => {
    const handle = createCallToolHandler({ isReady: () => true, dispatcher: { call } });
    const response = await handle('measure_photos', { photo_ids: [1, 2] });
    const { complete, results } = JSON.parse(response.content[0].text) as Awaited<ReturnType<typeof measurePhotos>>;
    expect(complete).toBe(true);
    expect(results[0]).toMatchObject({
      photo_id: 1, tones: { white_percent: 75, black_percent: 25, p1: 0, median: 255 }, tilt: { degrees: null },
    });
    expect(results[0].noise).toBeGreaterThan(0);
    expect(results[1]).toEqual({ photo_id: 2, preview_error: 'error loading thumb', noise_error: 'Photo not found' });
  });

  it('finds an original stored under the other Unicode form', async () => {
    const stored = path.join(folder, 'Grün'.normalize('NFD') + '.ARW');
    await copyFile(file, stored);
    const result = await measurePhotos({ call: async () => ({ id: '1', result: { photos: [{ path: stored.normalize('NFC') }] } }) },
      { photo_ids: [1], measure: ['noise'] });
    expect(result.results[0].noise).toBeGreaterThan(0);
    await rm(stored);
    const gone = await measurePhotos({ call: async () => ({ id: '1', result: { photos: [{ path: stored }] } }) },
      { photo_ids: [1], measure: ['noise'] });
    expect(gone.results[0].noise_error).toBe('Original file not found');
  });

  it('reads only what was asked and returns the rest when time runs out', async () => {
    const actions: string[] = [];
    let time = 0;
    const result = await measurePhotos({ call: async (action, params) => { actions.push(action); return call(action, params); } },
      { photo_ids: [1, 3, 4], measure: ['tones'] }, undefined, () => (time += 90_000));
    expect(actions).toEqual(['get_photo_preview', 'get_photo_preview']);
    expect(result).toMatchObject({ complete: false, remaining_ids: [4] });
  });
});
