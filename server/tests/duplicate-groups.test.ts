import { describe, it, expect, jest, afterEach } from '@jest/globals';
import jpeg from 'jpeg-js';
import { createCallToolHandler } from '../src/tool-handler.js';
import type { PluginResponse } from '../src/dispatcher.js';

function image(reverse = false, stripes = false) {
  const data = Buffer.alloc(90 * 80 * 4);
  for (let y = 0; y < 80; y++) {
    for (let x = 0; x < 90; x++) {
      const i = (y * 90 + x) * 4;
      data.fill(stripes ? (y % 2 ? 200 : 50) : reverse ? 250 - x * 2 : x * 2, i, i + 3);
      data[i + 3] = 255;
    }
  }
  return jpeg.encode({ width: 90, height: 80, data }, 100).data.toString('base64');
}
const forward = image(), reversed = image(true);
function preview(id: number, time: number | null = id, data = forward): PluginResponse {
  return { id: 'test', result: { photo_id: id, capture_time: time, image: { mime_type: 'image/jpeg', data } } };
}
function handler(call: (action: string, args: unknown) => Promise<PluginResponse>) {
  return createCallToolHandler({ isReady: () => true, dispatcher: { call } });
}
interface Result {
  groups: { photo_ids: number[] }[];
  unprocessed: { photo_id: number; reason: string }[];
  complete: boolean;
  remaining_ids: number[];
}
afterEach(() => { jest.useRealTimers(); });

describe('duplicate groups', () => {
  it('signals require both nearby capture time and similar content', async () => {
    const call = handler(async (action, args) => {
      expect(action).toBe('find_duplicate_groups');
      const id = (args as { photo_ids: number[] }).photo_ids[0];
      return preview(id, id === 3 ? 600 : id, id === 4 ? reversed : forward);
    });
    const response = await call('find_duplicate_groups', { photo_ids: [1, 2, 3, 4] });
    const result = JSON.parse(response.content[0].text) as Result;
    expect(result.groups).toEqual([{ photo_ids: [1, 2] }]);
    expect(result.complete).toBe(true);
    expect(result.unprocessed).toEqual([]);
    expect(response.content).toHaveLength(1);
  });

  it('errors isolate failed previews, invalid JPEGs and absent raw capture times', async () => {
    const call = handler(async (_action, args) => {
      const id = (args as { photo_ids: number[] }).photo_ids[0];
      if (id === 2) return { id: 'test', error: 'Preview failed' };
      return preview(id, id === 3 ? null : 1, id === 4 ? 'broken' : forward);
    });
    const response = await call('find_duplicate_groups', { photo_ids: [1, 2, 3, 4, 5] });
    const result = JSON.parse(response.content[0].text) as Result;
    expect(response.isError).toBeUndefined();
    expect(result.groups).toEqual([{ photo_ids: [1, 5] }]);
    expect(result.unprocessed).toEqual([
      { photo_id: 2, reason: 'Preview failed' },
      { photo_id: 3, reason: 'No raw capture time' },
      { photo_id: 4, reason: expect.any(String) },
    ]);
  });

  it('limits reject more than 100 ids before dispatch', async () => {
    const dispatch = jest.fn(async () => preview(1));
    const response = await handler(dispatch)('find_duplicate_groups', { photo_ids: Array<number>(101).fill(1) });
    expect(response.isError).toBe(true);
    expect(response.content[0].text).toMatch(/100/);
    expect(dispatch).not.toHaveBeenCalled();
  });

  it('limits return groups so far and unreached ids at the deadline', async () => {
    jest.useFakeTimers();
    const call = handler(async (_action, args) => {
      const id = (args as { photo_ids: number[] }).photo_ids[0];
      if (id === 3) jest.advanceTimersByTime(25_001);
      return preview(id);
    });
    const response = await call('find_duplicate_groups', { photo_ids: [1, 2, 3, 4] });
    const result = JSON.parse(response.content[0].text) as Result;
    expect(result.groups).toEqual([{ photo_ids: [1, 2] }]);
    expect(result.complete).toBe(false);
    expect(result.remaining_ids).toEqual([3, 4]);
  });

  it('deduplicates ids and applies inclusive caller thresholds to every pair', async () => {
    const call = handler(async (_action, args) => {
      const id = (args as { photo_ids: number[] }).photo_ids[0];
      return preview(id, (id - 1) * 5);
    });
    const response = await call('find_duplicate_groups', {
      photo_ids: [1, 1, 2, 3], time_window_seconds: 5, max_hamming_distance: 0,
    });
    expect((JSON.parse(response.content[0].text) as Result).groups).toEqual([{ photo_ids: [1, 2] }]);
  });
});

interface RankedResult extends Result {
  continuation?: string;
  groups: {
    photo_ids: number[];
    suggested_keeper: number | null;
    candidates: { photo_id: number; sharpness: number; clipped_fraction: number }[];
    contact_sheets: { photo_ids: number[]; contact_sheet: boolean }[];
  }[];
}
const ranked = (response: Awaited<ReturnType<ReturnType<typeof handler>>>) => {
  expect(response.isError).toBeUndefined();
  return JSON.parse(response.content[0].text) as RankedResult;
};

describe('ranked duplicate groups', () => {
  const name = 'find_duplicate_groups';
  const sharp = image(false, true);
  const readId = (args: unknown) => (args as { photo_ids: number[] }).photo_ids[0];

  it('regroups a chain across pages like a permuted single call and only reads previews', async () => {
    const dispatch = jest.fn(async (_action: string, args: unknown) => {
      const id = readId(args);
      return preview(id, (id - 1) * 6, id === 2 ? sharp : forward);
    });
    const call = handler(dispatch);
    const thresholds = { time_window_seconds: 6, max_hamming_distance: 64 };
    const first = ranked(await call(name, { rank_keepers: true, more_pages: true, photo_ids: [3, 2], ...thresholds }));
    expect(first.groups[0]).toMatchObject({ complete: false, suggested_keeper: null, needs_review: true });
    const final = ranked(await call(name, { continuation: first.continuation, photo_ids: [2, 1] }));
    expect(dispatch).toHaveBeenCalledTimes(3);
    const single = ranked(await call(name, { rank_keepers: true, photo_ids: [1, 3, 2], ...thresholds }));
    expect(final).toEqual(single);
    expect(final).toMatchObject({ complete: true, approval_required: true, groups: [{
      complete: true, suggested_keeper: 2, confidence: 'medium', photo_ids: [2, 1],
      contact_sheets: [{ photo_ids: [2, 1], contact_sheet: true }],
    }] });
    const [best, next] = final.groups[0].candidates;
    expect(best.sharpness).toBeGreaterThan(next.sharpness);
    expect(best.clipped_fraction).toBe(0);
    expect(dispatch.mock.calls.every(([action]) => action === name)).toBe(true);
  });

  it('joins a singleton, rejects threshold drift and requires review for equal measurements', async () => {
    const call = handler(async (_action, args) => preview(readId(args), 0, readId(args) === 3 ? reversed : forward));
    const first = ranked(await call(name, { rank_keepers: true, more_pages: true, photo_ids: [10], max_hamming_distance: 0 }));
    const page = { continuation: first.continuation, photo_ids: [3, 2, 10] };
    expect((await call(name, { ...page, max_hamming_distance: 64 })).isError).toBe(true);
    expect(ranked(await call(name, page)).groups).toMatchObject([{
      photo_ids: [2, 10], suggested_keeper: null, needs_review: true, confidence: 'low', review_reasons: ['tie'],
    }]);
  });

  it('retains failed and timed-out inputs until retried, even when later pages succeed', async () => {
    jest.useFakeTimers();
    let fail = true;
    const call = handler(async (_action, args) => {
      const id = readId(args);
      if (fail && id === 3) jest.advanceTimersByTime(25_001);
      return preview(id, fail && id === 2 ? null : id);
    });
    const first = ranked(await call(name, { rank_keepers: true, photo_ids: [1, 2, 3] }));
    fail = false;
    const next = ranked(await call(name, { continuation: first.continuation, photo_ids: [4] }));
    expect(next).toMatchObject({
      complete: false, remaining_ids: [3], unprocessed: [{ photo_id: 2, reason: 'No raw capture time' }],
      groups: [{ complete: false, needs_review: true, suggested_keeper: null }],
    });
    const final = ranked(await call(name, { continuation: next.continuation, photo_ids: [2, 3] }));
    expect(final).toMatchObject({ complete: true, unprocessed: [], remaining_ids: [], groups: [{ photo_ids: [1, 2, 3, 4] }] });
    expect(final.continuation).toBeUndefined();
  });

  it('discards the entire cancelled page even when the last preview resolves', async () => {
    const controller = new AbortController();
    const call = handler(async (_action, args) => {
      const id = readId(args);
      if (id === 3) controller.abort();
      return preview(id);
    });
    const { continuation } = ranked(await call(name, { rank_keepers: true, photo_ids: [1], more_pages: true }));
    const cancelled = await call(name, { continuation, photo_ids: [2, 3] }, { signal: controller.signal });
    expect(cancelled.isError).toBe(true);
    expect(cancelled.content[0].text).toMatch(/cancelled/);
    expect(ranked(await call(name, { continuation, photo_ids: [4] })).groups[0].photo_ids).toEqual([1, 4]);
  });

  it('bounds contact sheets and expires tokens on age, eviction or reconnect', async () => {
    jest.useFakeTimers();
    let generation = 1;
    const call = createCallToolHandler({
      isReady: () => true, connectionGeneration: () => generation,
      dispatcher: { call: async (_action, args) => preview(readId(args), 1) },
    });
    const ids = Array.from({ length: 21 }, (_, i) => i + 1);
    const first = ranked(await call(name, { rank_keepers: true, photo_ids: ids, more_pages: true }));
    expect(first.groups[0].contact_sheets).toEqual([
      { photo_ids: ids.slice(0, 20), contact_sheet: true }, { photo_ids: [21], contact_sheet: true },
    ]);
    const start = () => call(name, { rank_keepers: true, photo_ids: [1], more_pages: true });
    const resume = (continuation?: string) => call(name, { continuation, photo_ids: [2] });
    for (let i = 0; i < 16; i++) await start();
    expect((await resume(first.continuation)).isError).toBe(true);
    const old = ranked(await start());
    jest.advanceTimersByTime(300_001);
    expect((await resume(old.continuation)).isError).toBe(true);
    const stale = ranked(await start());
    generation++;
    expect((await resume(stale.continuation)).isError).toBe(true);
  });

  it('bounds even failed reads to 500 distinct inputs and rejects overflow before dispatch', async () => {
    const dispatch = jest.fn(async () => preview(1, null));
    const call = handler(dispatch);
    let continuation: string | undefined;
    for (let page = 0; page < 5; page++) {
      const photo_ids = Array.from({ length: 100 }, (_, i) => page * 100 + i);
      continuation = ranked(await call(name, { rank_keepers: true, photo_ids, continuation, more_pages: true })).continuation;
    }
    const response = await call(name, { continuation, photo_ids: [500] });
    expect(response.isError).toBe(true);
    expect(response.content[0].text).toMatch(/500/);
    expect(dispatch).toHaveBeenCalledTimes(500);
  });
});
