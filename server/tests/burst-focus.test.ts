import { expect, it, jest } from '@jest/globals';
import { join } from 'node:path';
import jpeg from 'jpeg-js';
import { focusFinder } from '../src/duplicate-groups.js';
import { measureFocus } from '../src/burst-focus.js';
import { createCallToolHandler } from '../src/tool-handler.js';
import type { inferFocus } from '../src/local-inference.js';

const name = 'find_duplicate_groups';
const catalog_id = 'a'.repeat(64);
const sha256 = 'b'.repeat(64);
const focus = { mode: 'eyes', catalog_id, allow_processing: true };
const args = { photo_ids: [1, 2], rank_keepers: true, local_focus: focus, max_hamming_distance: 64 };
const face = [0.125, 0.125, 0.875, 0.625, 0.92, 1];
const left = [0.25, 0.25, 0.375, 0.3125, 0.93, 2];
const right = [0.625, 0.25, 0.75, 0.3125, 0.94, 2];
const open = [face, left, right];
const closed = [face, [...left.slice(0, 5), 3], [...right.slice(0, 5), 3]];
const subject = [[...face.slice(0, 5), 0]];
const report = (rows: readonly (readonly number[])[]) => ({
  ok: true as const, sha256, shape: [1, rows.length, 6], values: rows.flat(),
});

// Portrait JPEG with independent frequencies above and below the subject boundary.
function frame(contrast: number, background: number) {
  const width = 256, height = 512;
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    const index = y * width * 4;
    const target = y >= 64 && y < 320;
    const value = 128 + (target ? contrast : background) * (y % 16 < 8 ? -1 : 1);
    data.fill(Buffer.from([value, value, value, 255]), index, index + width * 4);
  }
  return jpeg.encode({ data, width, height }, 100).data.toString('base64');
}
const soft = frame(6, 105);
const sharp = frame(50, 0);
const portrait = jpeg.decode(Buffer.from(sharp, 'base64'), { useTArray: true, formatAsRGBA: false });

function fixture() {
  const env = {
    LIGHTROOM_MCP_INFERENCE_PYTHON: join(process.cwd(), 'python'),
    LIGHTROOM_MCP_FOCUS: JSON.stringify({ model: join(process.cwd(), 'private.onnx'), sha256 }),
  };
  const state = { catalog_id, rows: open };
  const dispatch = jest.fn(async (_action: string, params: unknown) => {
    const id = (params as { photo_ids: number[] }).photo_ids[0];
    return { id: 'test', result: { photo_id: id, capture_time: id, catalog_id: state.catalog_id,
      rendered_by: 'cache', image: { mime_type: 'image/jpeg', data: id === 1 ? soft : sharp } } };
  });
  const call = createCallToolHandler({ isReady: () => true, dispatcher: { call: dispatch } });
  const infer = jest.fn<typeof inferFocus>(async () => report(state.rows));
  const run = focusFinder(call, env, infer);
  async function read(overrides = {}) {
    const response = await run(name, { ...args, ...overrides });
    expect(response.isError).toBeUndefined();
    const text = response.content[0].text;
    expect(text).not.toContain('private.onnx');
    expect(response.content).toHaveLength(1);
    expect(text).not.toContain(soft);
    return JSON.parse(text) as { groups: { candidates: { sharpness: number }[] }[]; continuation?: string };
  }
  return { env, run, state, read, dispatch, infer, call };
}

it('requires per-call approval, a fixed catalog, ranking and server-owned paths before inference', async () => {
  const { env, run, dispatch, infer, call } = fixture();
  for (const local_focus of [{ ...focus, allow_processing: false }, { ...focus, allow_processing: undefined },
    { ...focus, python: '/untrusted' }, { ...focus, catalog_id: '' }, { ...focus, mode: 'identity' }]) {
    expect((await run(name, { ...args, local_focus })).isError).toBe(true);
  }
  expect((await run(name, { ...args, rank_keepers: false })).isError).toBe(true);
  env.LIGHTROOM_MCP_FOCUS = '';
  expect((await run(name, args)).isError).toBe(true);
  expect(dispatch).not.toHaveBeenCalled();
  await call(name, { photo_ids: [1, 2], rank_keepers: true });
  expect(dispatch.mock.calls[0][1]).toEqual({ photo_ids: [1] });
  expect(infer).not.toHaveBeenCalled();
});

it.each(['eyes', 'subject'])('ranks %s detail above a sharper background and returns displayed review regions', async mode => {
  const { state, read, dispatch } = fixture();
  if (mode === 'subject') state.rows = subject;
  const result = await read({ local_focus: { ...focus, mode } });
  expect(result).toMatchObject({ approval_required: true, ranking_basis: expect.stringContaining('Assisted Culling'),
    groups: [{ suggested_keeper: 2, confidence: 'medium', needs_review: false, photo_ids: [2, 1] }] });
  const [first, second] = result.groups[0].candidates;
  expect(first.sharpness).toBeLessThan(second.sharpness);
  expect(first).toMatchObject({ focus: { score: expect.any(Number), regions: expect.arrayContaining([
    expect.objectContaining({ kind: mode === 'eyes' ? 'face' : 'subject',
      region: { x: 0.125, y: 0.125, width: 0.75, height: 0.5 }, confidence: 0.92 }),
  ]) } });
  for (const [action, params] of dispatch.mock.calls) {
    expect(action).toBe(name);
    expect(params).toEqual({ photo_ids: [expect.any(Number)], rank_keepers: true, local_focus: { ...focus, mode } });
  }
});

it('prefers open eyes to sharper closed eyes and abstains if all are closed', async () => {
  const { state, infer, read } = fixture();
  state.rows = closed;
  infer.mockResolvedValueOnce(report(open));
  expect(await read()).toMatchObject({ groups: [{ suggested_keeper: 1,
    candidates: [{ focus: { eyes: 'open' } }, { focus: { eyes: 'closed' } }] }] });
  expect(await read()).toMatchObject({ groups: [{ suggested_keeper: null, review_reasons: ['all_eyes_closed'] }] });
});

it.each([
  ['no_detection', [Array<number>(6).fill(0)]],
  ['multiple_targets', [...open, [0, 0.625, 0.5, 1, 0.95, 1]]],
  ['low_detection_confidence', [face, left, [...right.slice(0, 4), 0.79, 2]]],
  ['insufficient_resolution', [face, [0.25, 0.25, 0.3, 0.3125, 0.96, 2], right]],
  ['mixed_eye_state', [face, closed[1], right]],
  ['ambiguous_eyes', [face, left]],
  ['ambiguous_eyes', [face, left, left]],
  ['ambiguous_eyes', [face, left, [0, 0.25, 0.125, 0.3125, 0.95, 2]]],
] as const)('leaves the entire group undecided for %s', async (reason, rows) => {
  const { infer, read } = fixture();
  infer.mockResolvedValueOnce(report([...rows]));
  expect(await read()).toMatchObject({ groups: [{ suggested_keeper: null, needs_review: true, confidence: 'low',
    review_reasons: [reason], candidates: [{ focus: { reason, score: null } }, { focus: { eyes: 'open' } }] }] });
});

it('uses native pixels in the rendered orientation and avoids scoring flat patches', () => {
  const result = measureFocus(portrait, 'eyes', report(open));
  expect(result.stats.regions![1]).toMatchObject({ left: 64, top: 128, width: 32, height: 32 });
  const flat = { ...portrait, data: new Uint8Array(portrait.data.length) };
  expect(measureFocus(flat, 'eyes', report(open)).focus.reason).toBe('insufficient_detail');
  expect(measureFocus({ ...flat, width: 64, height: 128 }, 'subject', report(subject)).focus.reason)
    .toBe('insufficient_resolution');
});

it('pins consent and detector on continuations, and never suggests on incomplete pages or ties', async () => {
  const { env, run, read, infer } = fixture();
  const first = await read({ more_pages: true });
  expect(first).toMatchObject({ groups: [{ suggested_keeper: null, review_reasons: ['incomplete'] }] });
  const page = { ...args, photo_ids: [3], continuation: first.continuation };
  for (const local_focus of [{ ...focus, allow_processing: false }, { ...focus, mode: 'subject' },
    { ...focus, catalog_id: sha256 }]) expect((await run(name, { ...page, local_focus })).isError).toBe(true);
  expect(await read(page)).toMatchObject({ groups: [{ suggested_keeper: null, review_reasons: ['small_focus_gap'] }] });
  env.LIGHTROOM_MCP_FOCUS = env.LIGHTROOM_MCP_FOCUS.replace(sha256, catalog_id);
  expect((await run(name, page)).isError).toBe(true);
  expect(infer).toHaveBeenCalledTimes(3);
});

it('cancels the worker and leaves the input token retryable without reading another frame', async () => {
  const { run, read, infer } = fixture();
  const { continuation } = await read({ photo_ids: [1], more_pages: true });
  const controller = new AbortController();
  infer.mockImplementationOnce(async (_python, _model, _digest, _data, signal) => {
    controller.abort();
    expect(signal.aborted).toBe(true);
    return { ok: false, error: 'cancelled' };
  });
  expect((await run(name, { ...args, continuation, photo_ids: [2, 3] }, { signal: controller.signal })).isError).toBe(true);
  expect(infer).toHaveBeenCalledTimes(2);
  expect(await read({ continuation, photo_ids: [2] })).toMatchObject({ groups: [{ suggested_keeper: 2 }] });
});

it('gives a late frame one full page before moving a stalled detection out of remaining_ids', async () => {
  const { read, infer } = fixture();
  jest.useFakeTimers();
  try {
    const slow = async () => {
      jest.advanceTimersByTime(25_001);
      return report(open);
    };
    infer.mockResolvedValueOnce(report(open)).mockImplementationOnce(slow).mockImplementationOnce(slow);
    const first = await read({ photo_ids: [1, 2, 3] });
    expect(first).toMatchObject({ remaining_ids: [2, 3], unprocessed: [] });
    const second = await read({ continuation: first.continuation, photo_ids: [2, 3] });
    expect(second).toMatchObject({ remaining_ids: [3], unprocessed: [{ photo_id: 2, reason: 'timeout' }] });
    const third = await read({ continuation: second.continuation, photo_ids: [3] });
    expect(third).toMatchObject({ complete: false, remaining_ids: [], groups: [{ suggested_keeper: null }] });
    expect(await read({ continuation: third.continuation, photo_ids: [2] }))
      .toMatchObject({ complete: true, remaining_ids: [], unprocessed: [] });
  } finally {
    jest.useRealTimers();
  }
});

it('refuses mismatched catalogs, invalid model boxes and runtime failure without whole-frame fallback', async () => {
  const { state, read, infer } = fixture();
  state.catalog_id = sha256;
  expect(await read()).toMatchObject({ complete: false, groups: [] });
  expect(infer).not.toHaveBeenCalled();
  state.catalog_id = catalog_id;
  infer.mockResolvedValueOnce(report([[0, 0, 2, 1, 1, 1]])).mockResolvedValueOnce({ ok: false, error: 'integrity_mismatch' });
  expect(await read()).toMatchObject({ complete: false, groups: [], unprocessed: [
    { reason: 'Invalid focus detection.' }, { reason: 'Focus detector: integrity_mismatch' },
  ] });
});
