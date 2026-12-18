import { describe, expect, it } from '@jest/globals';
import jpeg from 'jpeg-js';
import { contactSheet } from '../src/contact-sheet.js';

function preview(id: number, width: number, height: number, brightness: number) {
  const data = Buffer.alloc(width * height * 4, brightness);
  const encoded = jpeg.encode({ width, height, data }).data.toString('base64');
  return { requested_id: id, photo_id: id, image: { mime_type: 'image/jpeg', data: encoded } };
}

describe('contact sheet', () => {
  it('fits both orientations, leaves errors blank and labels duplicate slots independently', () => {
    const landscape = preview(1, 512, 256, 200);
    const sheet = contactSheet({ complete: true, previews: [
      landscape, { requested_id: 2, error: 'missing' }, preview(3, 32, 64, 120), landscape,
    ] }, [1, 2, 3, 1]);
    expect(sheet.tiles).toEqual([
      { tile: 1, requested_id: 1, photo_id: 1 }, { tile: 2, requested_id: 2, error: 'missing' },
      { tile: 3, requested_id: 3, photo_id: 3 }, { tile: 4, requested_id: 1, photo_id: 1 },
    ]);
    const { width, height, data } = jpeg.decode(Buffer.from(sheet.image.data, 'base64'));
    expect([width, height]).toEqual([sheet.width, sheet.height]);
    const pixel = (x: number, y: number) => data[(y * width + x) * 4];
    const cx = width / 2, cy = height / 2;
    expect(pixel(20, 128)).toBeGreaterThan(180);
    expect(pixel(128, 20)).toBeLessThan(45);
    expect(pixel(cx + 128, 128)).toBeLessThan(45);
    expect(pixel(128, cy + 20)).toBeGreaterThan(100);
    expect(pixel(20, cy + 128)).toBeLessThan(45);
    expect(pixel(cx + 128, cy + 128)).toBeGreaterThan(180);
    // Sample the top-left digit stroke of 1, 2 and 4 below each image.
    expect(pixel(cx / 2 - 4, cy - 24)).toBeLessThan(60);
    expect(pixel(cx + cx / 2 - 4, cy - 24)).toBeGreaterThan(200);
    expect(pixel(cx + cx / 2 - 4, height - 24)).toBeGreaterThan(200);
  });

  it('contains corrupt, mismatched and oversized inputs without shifting later photos', () => {
    const good = preview(6, 8, 8, 255);
    const sheet = contactSheet({ complete: true, previews: [
      { requested_id: 1 }, { requested_id: 2, image: { mime_type: 'image/jpeg', data: 'QUJD' } },
      preview(99, 8, 8, 255), preview(4, 2001, 2, 255),
      { requested_id: 5, image: { mime_type: 'image/jpeg', data: 'A'.repeat(5_000_000) } }, good,
    ] }, [1, 2, 3, 4, 5, 6]);
    expect(sheet.tiles).toMatchObject([
      { error: expect.stringMatching(/Missing JPEG/) }, { error: expect.any(String) },
      { requested_id: 3, error: expect.any(String) }, { error: expect.stringMatching(/2000/) },
      { error: expect.stringMatching(/budget/) }, { photo_id: 6, tile: 6 },
    ]);
  });

  it('limits total source bytes using decoded lengths and bounds the largest grid', () => {
    const source = preview(1, 8, 8, 180);
    const padded = Buffer.alloc(3 * 1024 * 1024);
    Buffer.from(source.image.data, 'base64').copy(padded);
    const large = { ...source, bytes: 1, image: { ...source.image, data: padded.toString('base64') } };
    const previews = [large, large, large, ...Array.from({ length: 17 }, () => source)];
    const sheet = contactSheet({ complete: true, previews }, previews.map(p => p.requested_id));
    expect(sheet.tiles[0]).not.toHaveProperty('error');
    expect(sheet.tiles[2]).toHaveProperty('error', expect.stringMatching(/budget/));
    expect(sheet.tiles[19]).toEqual({ tile: 20, requested_id: 1, photo_id: 1 });
    expect(Math.max(sheet.width, sheet.height)).toBeLessThanOrEqual(2000);
    expect(sheet.bytes).toBeLessThanOrEqual(3.5 * 1024 * 1024);
    expect(() => contactSheet({ previews: [] }, Array<number>(21).fill(1))).toThrow(/20/);
  });
});
