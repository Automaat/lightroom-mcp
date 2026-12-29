import { afterEach, beforeEach, expect, it, jest } from '@jest/globals';
import { mkdtemp, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { ToolCaller } from '../src/broker.js';
import type { inferClip } from '../src/local-inference.js';
import { visualIndex } from '../src/visual-index.js';

const catalog = 'a'.repeat(64);
const other = 'b'.repeat(64);
const common = { catalog_id: catalog, allow_processing: true };
const update = { ...common, action: 'refresh', uuids: ['red', 'blue'] };
const query = { ...common, text: 'blue' };
let directory: string;
beforeEach(async () => { directory = await mkdtemp(join(tmpdir(), 'visual-')); });
afterEach(async () => { await rm(directory, { recursive: true, force: true }); });

function fixture() {
  const model = { directory, vision: catalog, text: catalog, tokenizer: catalog };
  const env = { LIGHTROOM_MCP_CLIP: JSON.stringify(model), LIGHTROOM_MCP_INFERENCE_PYTHON: join(directory, 'python') };
  const photos = [{ id: 2, uuid: 'red', editCount: 0 }, { id: 1, uuid: 'blue', editCount: 2 }];
  const state = { catalog, previewCatalog: catalog, photos };
  const call = jest.fn<ToolCaller>(async (name, args) => {
    const { uuids } = args as { uuids: string[] };
    const rows = uuids?.map(uuid => photos.find(p => p.uuid === uuid) ?? { uuid, missing: true });
    if (name === 'update_visual_index') {
      const row = rows[0];
      const data = { catalog_id: state.previewCatalog, uuid: row.uuid, photo_id: 'id' in row && row.id };
      return { content: [{ type: 'text', text: JSON.stringify(data) }, { type: 'image', data: row.uuid, mimeType: 'image/jpeg' }] };
    }
    const page = { catalog_id: state.catalog, photos: rows ?? state.photos, count: 10, has_more: true,
      paths_checked: name === 'suggest_photo_metadata' };
    return { content: [{ type: 'text', text: JSON.stringify(page) }] };
  });
  const infer = jest.fn<typeof inferClip>(async (_python, _model, sha256, input) => ({
    ok: true, shape: [1, 2], sha256, values: 'jpeg' in input && input.jpeg === 'red' ? [10, 4] : [0, 1],
  }));
  const run = visualIndex(call, env, infer);
  const refresh = (extra = {}) => run('update_visual_index', { ...update, ...extra });
  const search = async (extra = {}) => {
    const reply = await run('search_visual_index', { ...query, ...extra });
    expect(reply.isError).toBeUndefined();
    return JSON.parse(reply.content[0].text) as Record<string, unknown>;
  };
  return { refresh, search, infer, run, env, model, state, call };
}

const origin = { publisher: 'fixture', source: 'unit', revision: 'v1', license: 'MIT' };
const preview = { ...common, uuids: update.uuids, species: ['Birds|Mallard', 'Birds|Teal'] };

async function suggestions() {
  const f = fixture();
  f.env.LIGHTROOM_MCP_CLIP = JSON.stringify({ ...f.model, ...origin });
  await f.refresh();
  f.call.mockClear();
  f.infer.mockImplementation(async (_python, _model, sha256, input) => {
    if ('jpeg' in input) throw new Error('unexpected photo processing');
    const values = input.text.includes('beautifully') || input.text.endsWith('Mallard') ? [1, 0]
      : input.text.endsWith('Teal') ? [1, 1] : [0, 1];
    return { ok: true, shape: [1, 2], sha256, values };
  });
  const suggest = async (extra = {}) => {
    const reply = await f.run('suggest_photo_metadata', { ...preview, ...extra });
    expect(reply.isError).toBeUndefined();
    return JSON.parse(reply.content[0].text) as {
      proposal_id?: string; model_version: string;
      results: { change: { uuid: string; score?: number; keyword?: string } }[];
    };
  };
  return { ...f, suggest };
}

it('ranks deterministically, abstains on close species or background and excludes stale vectors', async () => {
  const { suggest, state, call, env, model } = await suggestions();
  const first = await suggest();
  expect(first).toMatchObject({ model: origin, model_version: expect.stringMatching(/^[a-f0-9]{64}$/),
    results: [
      { change: { uuid: 'red', score: 100 }, species: { status: 'uncertain' } },
      { change: { uuid: 'blue', score: 0 }, species: { status: 'out_of_scope' } },
    ] });
  expect(first.results.every(r => !r.change.keyword)).toBe(true);
  expect((await suggest({ uuids: ['blue', 'red'] })).results).toEqual(first.results);
  state.photos[0].editCount++;
  expect(await suggest()).toMatchObject({ skipped: [{ uuid: 'red', status: 'stale' }] });
  env.LIGHTROOM_MCP_CLIP = JSON.stringify({ ...model, ...origin, vision: other });
  expect((await suggest()).results).toEqual([]);
  expect(call.mock.calls.every(([name]) => name === 'suggest_photo_metadata')).toBe(true);
});

it('accepts only approved fields of the exact proposal, once, in the same client and catalog', async () => {
  const { suggest, run, call, env, infer, model } = await suggestions();
  const result = await suggest({ species: ['Birds|Mallard'] });
  const selection = { id: 2, uuid: 'red', editCount: 0, keyword: 'Birds|Mallard' };
  expect(result.results[0].change).toEqual({ ...selection, score: 100 });
  const approval = { catalog_id: catalog, proposal_id: result.proposal_id, selections: [selection], approve: true };
  const apply = 'apply_photo_suggestions';
  call.mockClear();
  for (const extra of [{ approve: false }, { approve: undefined }, { catalog_id: other },
    { selections: [selection, selection] }, { selections: [{ ...selection, score: 99 }] },
    { selections: [{ ...selection, keyword: 'Mallard' }] }, { selections: [{ ...selection, editCount: 2 }] },
    { selections: [{ ...selection, uuid: 'blue' }] }, { selections: [{ ...selection, rating: 1 }] }]) {
    expect((await run(apply, { ...approval, ...extra })).isError).toBe(true);
  }
  expect((await visualIndex(call, env, infer)(apply, approval)).isError).toBe(true);
  const raw = env.LIGHTROOM_MCP_CLIP;
  env.LIGHTROOM_MCP_CLIP = JSON.stringify({ ...model, ...origin, text: other });
  expect((await run(apply, approval)).isError).toBe(true);
  env.LIGHTROOM_MCP_CLIP = raw;
  expect(call).not.toHaveBeenCalled();
  expect((await run(apply, approval)).isError).toBeUndefined();
  expect((await run(apply, approval)).isError).toBe(true);
  expect(call).toHaveBeenCalledTimes(1);
  expect(call.mock.calls[0].slice(0, 2)).toEqual([apply, approval]);
});

it('requires opt-in and provenance, and stops on a missing model or cancellation', async () => {
  const { call, run, env, model, infer } = fixture();
  const name = 'suggest_photo_metadata';
  expect((await run(name, preview)).content[0].text).toContain('license');
  env.LIGHTROOM_MCP_CLIP = JSON.stringify({ ...model, ...origin });
  for (const extra of [{ allow_processing: false }, { species: ['Animals|'] },
    { species: ['Birds|Duck', 'Game|duck'] }]) {
    expect((await run(name, { ...preview, ...extra })).isError).toBe(true);
  }
  expect(infer).not.toHaveBeenCalled();
  expect(call).not.toHaveBeenCalled();
  infer.mockResolvedValueOnce({ ok: false, error: 'model_unavailable' });
  expect((await run(name, preview)).content[0].text).toContain('model_unavailable');
  const controller = new AbortController();
  infer.mockImplementationOnce(async () => {
    controller.abort();
    return { ok: true, sha256: catalog, shape: [1, 2], values: [1, 0] };
  });
  expect((await run(name, preview, { signal: controller.signal })).content[0].text).toContain('cancelled');
  expect(infer).toHaveBeenCalledTimes(2);
  expect(call.mock.calls.map(([action]) => action)).toEqual([name, name]);
});

it('requires catalog confirmation of exact species paths before running inference', async () => {
  const { call, run, infer } = await suggestions();
  infer.mockClear();
  call.mockResolvedValueOnce({ isError: true, content: [{ type: 'text', text: 'Missing keyword path' }] });
  const rejected = await run('suggest_photo_metadata', { ...preview, species: ['birds|mallard'] });
  expect(rejected.isError).toBe(true);
  expect(rejected.content[0].text).toContain('including case');
  call.mockResolvedValueOnce({ content: [{ type: 'text', text: JSON.stringify({ catalog_id: catalog }) }] });
  expect((await run('suggest_photo_metadata', preview)).isError).toBe(true);
  expect(infer).not.toHaveBeenCalled();
});

it('does not offer neutral scores or issue approvals in read-only mode', async () => {
  const { call, env, infer, suggest } = await suggestions();
  const reply = await visualIndex(call, env, infer, false)('suggest_photo_metadata', preview);
  expect(reply.isError).toBeUndefined();
  expect(reply.content[0].text).not.toContain('proposal_id');
  infer.mockResolvedValue({ ok: true, shape: [1, 2], sha256: catalog, values: [1, 0] });
  const result = await suggest({ species: undefined });
  expect(result.proposal_id).toBeUndefined();
  expect(result.results.map(r => r.change.uuid)).toEqual(['blue', 'red']);
  expect(result.results.every(r => r.change.score === undefined)).toBe(true);
});

it('requires trusted configuration, processing consent, bounded unique UUIDs and exactly one query', async () => {
  const { call, refresh, run, env } = fixture();
  for (const extra of [{ allow_processing: false }, { uuids: Array.from({ length: 17 }, (_, i) => String(i)) },
    { uuids: ['a', 'a'] }, { uuids: ['../x'] }, { python: '/untrusted' }, { catalog_id: '..' }]) {
    expect((await refresh(extra)).isError).toBe(true);
  }
  for (const extra of [{ reference_uuid: 'red' }, { filters: { typo: true } }, { text: '' }, { top_k: 101 }]) {
    expect((await run('search_visual_index', { ...query, ...extra })).isError).toBe(true);
  }
  for (const [clip, message] of [
    ['', /not set up.*LIGHTROOM_MCP_CLIP.*Claude Desktop.*#local-visual-search/],
    ['{"directory":"C:\\clip"}', /LIGHTROOM_MCP_CLIP is invalid.*#local-visual-search/],
  ] as const) {
    env.LIGHTROOM_MCP_CLIP = clip;
    const reply = await refresh();
    expect(reply.isError).toBe(true);
    expect(reply.content[0].text).toMatch(message);
  }
  expect(call).not.toHaveBeenCalled();
  expect(await readdir(directory)).toEqual([]);
});

it('links setup steps for a missing directory without creating it, and for a broken runtime or model', async () => {
  const { refresh, infer, env, model, call } = fixture();
  const absent = join(directory, 'absent');
  env.LIGHTROOM_MCP_CLIP = JSON.stringify({ ...model, directory: absent });
  expect((await refresh()).content[0].text).toMatch(/directory in LIGHTROOM_MCP_CLIP does not exist.*#local-visual-search/);
  expect(call).not.toHaveBeenCalled();
  expect(await readdir(directory)).toEqual([]);

  env.LIGHTROOM_MCP_CLIP = JSON.stringify(model);
  for (const error of ['runtime_unavailable', 'model_unavailable', 'integrity_mismatch', 'invalid_model']) {
    infer.mockResolvedValueOnce({ ok: false, error });
    expect((await refresh()).content[0].text).toMatch(new RegExp(`CLIP: ${error}\\. .*#local-visual-search`));
  }
});

it('search never populates an index and reports coverage and page position for filtered results', async () => {
  const { search, refresh, state, infer } = fixture();
  expect(await search()).toMatchObject({ results: [], coverage: { missing: 2 } });
  expect(await readdir(directory)).toEqual([]);
  await refresh();
  expect(await search({ top_k: 1, offset: 4 })).toMatchObject({
    results: [{ uuid: 'blue', id: 1, score: 1 }], coverage: { indexed: 2 }, next_offset: 6, total_matches: 10,
  });
  state.photos = [state.photos[0]];
  state.photos[0].id = 45;
  expect(await search({ filters: { rating: 5 } })).toMatchObject({ results: [{ id: 45, uuid: 'red' }] });
  expect(infer).toHaveBeenCalledTimes(5);
});

it('refreshes only stale entries, separates model versions and deletes even removed UUIDs', async () => {
  const { refresh, search, state, env, model, infer } = fixture();
  await refresh();
  await refresh();
  expect(infer).toHaveBeenCalledTimes(2);
  state.photos[0].editCount++;
  expect(await search()).toMatchObject({ coverage: { stale: 1, indexed: 1 }, results: [{ uuid: 'blue' }] });
  await refresh();
  expect(infer).toHaveBeenCalledTimes(4);
  env.LIGHTROOM_MCP_CLIP = JSON.stringify({ ...model, tokenizer: other });
  expect(await search()).toMatchObject({ coverage: { other_model: 2 }, results: [] });
  await refresh();
  const removed = state.photos.pop()!;
  await refresh({ action: 'delete', uuids: [removed.uuid] });
  state.photos.push(removed);
  expect(await search()).toMatchObject({ coverage: { missing: 1, indexed: 1 } });
});

it('isolates identical UUIDs across catalogs and refuses switched previews before inference', async () => {
  const { state, refresh, infer, search, run } = fixture();
  state.previewCatalog = other;
  expect((await refresh()).isError).toBe(true);
  expect(infer).not.toHaveBeenCalled();
  state.previewCatalog = catalog;
  await refresh();
  state.catalog = other;
  expect((await run('search_visual_index', query)).isError).toBe(true);
  expect(await search({ catalog_id: other })).toMatchObject({ results: [], coverage: { missing: 2 } });
  state.catalog = catalog;
  expect(await search()).toMatchObject({ coverage: { indexed: 2 } });
});

it('reports incremental progress, cancels between photos and safely resumes', async () => {
  const { run, refresh, infer } = fixture();
  const controller = new AbortController();
  const progress: number[] = [];
  const result = await run('update_visual_index', update, { signal: controller.signal, onProgress: p => {
    progress.push(p.progress);
    if (p.progress === 1) controller.abort();
  } });
  expect(result.isError).toBe(true);
  expect(progress).toEqual([0, 1]);
  expect(infer).toHaveBeenCalledTimes(1);
  expect((await refresh()).content[0].text).toContain('unchanged');
  expect(infer).toHaveBeenCalledTimes(2);
});

it('uses an indexed reference without launching a worker and rejects a stale reference', async () => {
  const { run, refresh, state, infer } = fixture();
  await refresh();
  const args = { ...common, reference_uuid: 'blue' };
  const reply = await run('search_visual_index', args);
  expect(JSON.parse(reply.content[0].text)).toMatchObject({ results: [{ uuid: 'red' }] });
  state.photos[1].editCount++;
  expect((await run('search_visual_index', args)).content[0].text).toContain('stale');
  expect(infer).toHaveBeenCalledTimes(2);
});

it('does not publish an embedding after cancellation or an invalid inference result', async () => {
  const { run, refresh, infer, search } = fixture();
  const controller = new AbortController();
  infer.mockImplementationOnce(async () => {
    controller.abort();
    return { ok: true, shape: [1, 2], sha256: catalog, values: [1, 0] };
  });
  expect((await run('update_visual_index', update, { signal: controller.signal })).isError).toBe(true);
  infer.mockResolvedValueOnce({ ok: true, shape: [1, 2], sha256: catalog, values: [0, 0] });
  expect((await refresh()).isError).toBe(true);
  expect(await search()).toMatchObject({ coverage: { missing: 2 } });
});

it('discards a changed photo and excludes a concurrent writer during inference', async () => {
  const { state, infer, refresh, search, call, env } = fixture();
  const second = visualIndex(call, env, infer);
  infer.mockImplementationOnce(async () => {
    expect((await second('update_visual_index', { ...update, action: 'delete' })).isError).toBe(true);
    state.photos[0].editCount++;
    return { ok: true, shape: [1, 2], sha256: catalog, values: [1, 0] };
  });
  expect((await refresh()).content[0].text).toContain('changed');
  expect(await search()).toMatchObject({ coverage: { missing: 1, indexed: 1 } });
});

it.each(['invalid_image', 'inference_failed', 'timeout'])('continues past one photo with %s', async error => {
  const { infer, refresh, search } = fixture();
  infer.mockResolvedValueOnce({ ok: false, error });
  const reply = await refresh();
  expect(JSON.parse(reply.content[0].text)).toMatchObject({
    rows: [{ uuid: 'red', status: error }, { uuid: 'blue', status: 'indexed' }],
  });
  expect(await search()).toMatchObject({ results: [{ uuid: 'blue' }], coverage: { missing: 1 } });
});

it('stops the batch for model integrity failures and releases its exit handler', async () => {
  const { infer, refresh } = fixture();
  const listeners = () => ['exit', 'SIGTERM', 'SIGINT'].map(event => process.listenerCount(event));
  const before = listeners();
  infer.mockImplementationOnce(async () => {
    expect(listeners()).toEqual(before.map(count => count + 1));
    return { ok: false, error: 'integrity_mismatch' };
  });
  expect((await refresh()).content[0].text).toContain('integrity_mismatch');
  expect(infer).toHaveBeenCalledTimes(1);
  expect(listeners()).toEqual(before);
  expect((await refresh()).isError).toBeUndefined();
});
