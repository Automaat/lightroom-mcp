import { describe, it, expect, jest } from '@jest/globals';
import jpeg from 'jpeg-js';
import { createCallToolHandler } from '../src/tool-handler.js';
import { photoStats } from '../src/photo-stats.js';
import type { Dispatcher, PluginResponse } from '../src/dispatcher.js';

function image(width: number, height: number, value: (x: number, y: number) => number | number[]) {
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const offset = (y * width + x) * 4;
      const pixel = value(x, y);
      if (typeof pixel === 'number') data.fill(Math.round(pixel), offset, offset + 3);
      else data.set(pixel, offset);
      data[offset + 3] = 255;
    }
  }
  return jpeg.encode({ width, height, data }, 100).data.toString('base64');
}

function handler(call: (action: string, params: unknown) => Promise<PluginResponse>) {
  return createCallToolHandler({ isReady: () => true, dispatcher: { call } });
}

function preview(data: string): PluginResponse {
  return { id: 'preview', result: { image: { data, mime_type: 'image/jpeg' } } };
}

describe('photo stats', () => {
  const frame = { name: 'frame', x: 0, y: 0, width: 1, height: 1 };

  it('measures a neutral ramp at cached resolution and keeps tiny samples explicit', () => {
    const encoded = image(256, 16, x => x);
    const stats = photoStats(encoded, [frame, { ...frame, name: 'tip', x: 0.999, width: 0.001 }]);
    const [ramp, tip] = stats.regions!;
    expect(stats.measurement_basis).toMatch(/8-bit JPEG.*HDR.*not measured/);
    expect(ramp).toMatchObject({ width: 256, height: 16, colorfulness: 0 });
    expect(ramp.cast.a).toBeCloseTo(0, 5);
    expect(ramp.cast.b).toBeCloseTo(0, 5);
    expect(ramp.lightness).toBeCloseTo(51.82, 1);
    expect(ramp.clipping.red.shadow_fraction).toBeCloseTo(2 / 256, 5);
    expect(ramp.clipping.blue.highlight_fraction).toBeCloseTo(2 / 256, 5);
    expect(tip).toMatchObject({ left: 255, width: 1, lightness: 100, sharpness: null,
      unavailable: { sharpness: expect.stringMatching(/interior/) } });
  });

  it('detects channel clipping missed by luma in a color chart with one request and decode', async () => {
    const encoded = image(64, 32, x => x < 32 ? [255, 0, 0] : [0, 0, 255]);
    const callPlugin = jest.fn<Dispatcher['call']>().mockResolvedValue(preview(encoded));
    const call = handler(callPlugin);
    const decode = jest.spyOn(jpeg, 'decode');
    try {
      const response = await call('get_photo_stats', { photo_ids: [42], regions: [
        { ...frame, name: 'red', width: 0.5 }, { ...frame, name: 'blue', x: 0.5, width: 0.5 }, frame,
      ] });
      expect(callPlugin).toHaveBeenCalledTimes(1);
      expect(callPlugin).toHaveBeenCalledWith('get_photo_stats', { photo_ids: [42] }, undefined, undefined);
      expect(decode).toHaveBeenCalledTimes(1);
      const { results: [stats] } = JSON.parse(response.content[0].text) as { results: ReturnType<typeof photoStats>[] };
      expect(stats).toMatchObject({ region_basis: expect.stringMatching(/sRGB.*D65.*RAW/), highlight_fraction: 0 });
      const [red, blue, both] = stats.regions!;
      expect(red.clipping.red.highlight_fraction).toBe(1);
      expect(red.clipping.green.shadow_fraction).toBe(1);
      expect(red.lightness).toBeCloseTo(53.24, 0);
      expect(red.cast.a).toBeCloseTo(80, 0);
      expect(red.cast.b).toBeCloseTo(67, 0);
      expect(red.colorfulness).toBeCloseTo(104.5, 0);
      expect(blue.cast.b).toBeLessThan(-100);
      expect(both.clipping.red.highlight_fraction).toBe(0.5);
      expect(both.colorfulness).toBeGreaterThan(115);
    } finally {
      decode.mockRestore();
    }
  });

  it('samples the displayed frame after a crop and a clockwise rotation', () => {
    // Crop 16 pixels off the left of a 64x32 chart, then turn the remaining 48x32 frame.
    const chart = (x: number, y: number) => x < 16 ? 0 : x < 40 && y >= 16 ? 255 : 128;
    const crop = image(48, 32, (x, y) => chart(x + 16, y));
    const turned = image(32, 48, (x, y) => chart(y + 16, 31 - x));
    const corner = { ...frame, width: 0.5, height: 0.5 };
    expect(photoStats(crop, [{ ...corner, y: 0.5 }]).regions![0]).toMatchObject({
      left: 0, top: 16, width: 24, height: 16, lightness: 100,
    });
    const [topLeft, bottomLeft] = photoStats(turned, [corner, { ...corner, name: 'lower', y: 0.5 }]).regions!;
    expect(topLeft).toMatchObject({ left: 0, top: 0, width: 16, height: 24, lightness: 100 });
    expect(bottomLeft.lightness).toBeCloseTo(53.59, 1);
  });

  it('keeps detail outside the region out of its native-pixel Laplacian', () => {
    const encoded = image(80, 40, x => x < 24 ? 128 : Math.floor(x / 8) % 2 * 255);
    const [flat, striped] = photoStats(encoded, [
      { ...frame, name: 'flat', x: 0.1, width: 0.2 }, { ...frame, name: 'stripes', x: 0.3, width: 0.7 },
    ]).regions!;
    expect(flat).toMatchObject({ left: 8, width: 16, sharpness: 0 });
    expect(striped.sharpness).toBeCloseTo(12 * 255 ** 2 / 54, 4);
  });

  it.each([
    [], [frame, frame], Array<typeof frame>(9).fill(frame), [{ ...frame, name: ' ' }], [{ ...frame, width: 0 }],
    [{ ...frame, x: -0.1 }], [{ ...frame, y: 0.2 }], [{ ...frame, x: 0.1 }], [{ ...frame, extra: true }],
  ].map(regions => ({ regions })))('rejects invalid regions before dispatch: $regions', async ({ regions }) => {
    const callPlugin = jest.fn(async () => preview(''));
    const response = await handler(callPlugin)('get_photo_stats', { photo_ids: [1], regions });
    expect(response.isError).toBe(true);
    expect(callPlugin).not.toHaveBeenCalled();
  });

  it.each([
    { name: 'white', value: 255, shadow: 0, highlight: 1, bin: 63 },
    { name: 'black', value: 0, shadow: 1, highlight: 0, bin: 0 },
    { name: 'mid-gray', value: 128, shadow: 0, highlight: 0, bin: 32 },
  ])('clipping for $name JPEG', async ({ value, shadow, highlight, bin }) => {
    const call = handler(async () => preview(image(32, 32, () => value)));

    const response = await call('get_photo_stats', { photo_ids: [1] });
    const data = JSON.parse(response.content[0].text) as { results: ReturnType<typeof photoStats>[] };

    expect(response.content).toHaveLength(1);
    expect(data.results[0].measurement_basis).toMatch(/8-bit JPEG.*HDR.*not measured/);
    expect(data.results[0].shadow_fraction).toBe(shadow);
    expect(data.results[0].highlight_fraction).toBe(highlight);
    expect(data.results[0].histogram[bin]).toBe(1);
    expect(data.results[0].mean_luminance).toBeCloseTo(value, 0);
    expect(data.results[0].sharpness).toBe(0);
  });

  it('sharpness ranks a checkerboard at least twice its box blur', () => {
    const checker = (x: number, y: number) => (Math.floor(x / 16) + Math.floor(y / 16)) % 2 * 255;
    const blurred = (x: number, y: number) => {
      let total = 0;
      for (let dy = -4; dy <= 4; dy++) {
        for (let dx = -4; dx <= 4; dx++) total += checker(Math.max(0, x + dx), Math.max(0, y + dy));
      }
      return total / 81;
    };

    const sharp = photoStats(image(512, 512, checker));
    const soft = photoStats(image(512, 512, blurred));

    expect(sharp.sharpness).toBeGreaterThanOrEqual(soft.sharpness * 2);
  });

  it('scale keeps scores within 25 percent at 512 and 1024 pixels', () => {
    const smaller = image(512, 256, (x, y) => (Math.floor(x / 16) + Math.floor(y / 16)) % 2 * 255);
    const larger = image(1024, 512, (x, y) => (Math.floor(x / 32) + Math.floor(y / 32)) % 2 * 255);

    const ratio = photoStats(larger).sharpness / photoStats(smaller).sharpness;

    expect(ratio).toBeGreaterThanOrEqual(0.75);
    expect(ratio).toBeLessThanOrEqual(1.25);
  });

  it('reports cached source dimensions before resampling and isolates timeouts and unavailable previews', async () => {
    const data = image(320, 200, () => 128);
    const call = handler(async (_action, params) => {
      const { photo_ids: [id] } = params as { photo_ids: number[] };
      if (id === 2) return { id: 'timeout', error: 'Preview not ready after 20s' };
      if (id === 3) return { id: 'offline', error: 'Preview failed: error loading thumb' };
      return { id: 'cached', result: { requested_size: 512, image: { data, mime_type: 'image/jpeg' } } };
    });

    const response = await call('get_photo_stats', { photo_ids: [1, 2, 3, 1] });
    const cached = expect.objectContaining({
      photo_id: 1, rendered_by: 'cache', freshness: 'unknown',
      requested_size: 512, width: 320, height: 200, undersized: true,
    });
    expect(JSON.parse(response.content[0].text)).toEqual({ results: [
      cached,
      { photo_id: 2, error: 'Preview not ready after 20s' },
      { photo_id: 3, error: 'Preview failed: error loading thumb' },
      cached,
    ] });
  });

  it('batch preserves input order and isolates a missing preview', async () => {
    const encoded = image(8, 8, () => 128);
    const call = handler(async (_action, params) => {
      const { photo_ids } = params as { photo_ids: number[] };
      return photo_ids[0] === 2 ? { id: 'missing', error: 'Photo not found: 2' } : preview(encoded);
    });

    const response = await call('get_photo_stats', { photo_ids: [1, 2, 3] });
    const data: unknown = JSON.parse(response.content[0].text);

    expect(response.isError).toBeUndefined();
    expect(data).toEqual({ results: [
      expect.objectContaining({ photo_id: 1, mean_luminance: 128 }),
      { photo_id: 2, error: 'Photo not found: 2' },
      expect.objectContaining({ photo_id: 3, mean_luminance: 128 }),
    ] });
  });

  it.each([
    { name: 'too many ids', photo_ids: Array<number>(21).fill(1), message: /20/ },
    { name: 'no ids', photo_ids: [], message: /1/ },
  ])('batch rejects $name', async ({ photo_ids, message }) => {
    const call = handler(async () => { throw new Error('unexpected dispatch'); });

    const response = await call('get_photo_stats', { photo_ids });

    expect(response.isError).toBe(true);
    expect(response.content[0].text).toMatch(message);
  });

  it('batch isolates invalid JPEG data and keeps duplicate ids', async () => {
    let count = 0;
    const encoded = image(8, 8, () => 110);
    const call = handler(async () => preview(++count === 2 ? 'broken' : encoded));

    const response = await call('get_photo_stats', { photo_ids: [1, 1, 1] });
    const data: unknown = JSON.parse(response.content[0].text);

    expect(data).toEqual({ results: [
      expect.objectContaining({ photo_id: 1, mean_luminance: 110 }),
      { photo_id: 1, error: expect.any(String) },
      expect.objectContaining({ photo_id: 1, mean_luminance: 110 }),
    ] });
  });

  it('size serializes one photo below 1500 characters', async () => {
    const encoded = image(256, 256, (x, y) => (x * 19 + y * 7) % 256);
    const call = handler(async () => preview(encoded));

    const response = await call('get_photo_stats', { photo_ids: [1] });

    expect(response.content[0].text.length).toBeLessThanOrEqual(1500);
    expect(response.content[0].text).not.toContain('region');
  });
});
