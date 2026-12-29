// Run with a provisioned Python. No Lightroom, network, downloaded weights or photos.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import jpeg from 'jpeg-js';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import { createMcpServer } from '../dist/create-server.js';

// Original tiny ONNX graphs (IR 8, opset 13). Project a color word and the
// mean channels of a JPEG into the same three dimensions.
const bytes = (...parts) => Buffer.concat(parts.map(p => typeof p === 'number' ? Buffer.of(p) : Buffer.from(p)));
function int(n) {
  return n < 128 ? bytes(n) : bytes((n & 127) | 128, int(n >> 7));
}
function field(key, ...parts) {
  const b = bytes(...parts);
  return bytes(int(8 * key + 2), int(b.length), b);
}
function tensor(key, name, dtype, dims) {
  const shape = field(2, ...dims.map(n => typeof n === 'string' ? field(1, field(2, n)) : field(1, 8, int(n))));
  return field(key, field(1, name), field(2, field(1, 8, dtype, shape)));
}
function node(op, inputs, out, ...attrs) {
  return field(1, ...inputs.map(name => field(1, name)), field(2, out), field(4, op), ...attrs);
}
function attribute(name, value) {
  return field(5, field(1, name), 24, value, int(160), 2);
}
function constant(name, values) {
  return field(5, 8, values.length, 16, 7, field(7, ...values), field(8, name));
}
function model(input, ...ops) {
  return bytes(8, 8, field(7, ...ops, field(2, 'fixture'), input, tensor(12, 'y', 1, ['batch_size', 3])), field(8, 16, 13));
}
// Free dimensions named as in Hugging Face exports.
const vision = model(tensor(11, 'x', 1, ['batch_size', 'num_channels', 'height', 'width']),
  node('GlobalAveragePool', ['x'], 'rgb'), node('Flatten', ['rgb'], 'y'));
// Synthetic detector. Mean brightness controls face confidence on a fixed layout.
function floats(name, values) {
  const data = Buffer.alloc(values.length * 4);
  values.forEach((v, i) => data.writeFloatLE(v, 4 * i));
  return field(5, 8, 1, 8, values.length, 16, 1, field(9, data), field(8, name));
}
const focus = bytes(8, 8, field(7,
  node('GlobalAveragePool', ['x'], 'rgb'), node('Flatten', ['rgb'], 'channels'),
  node('ReduceMean', ['channels'], 'score', field(5, field(1, 'axes'), 64, 1, int(160), 7)),
  node('Concat', ['box', 'score', 'rest'], 'rows', attribute('axis', 1)),
  node('Reshape', ['rows', 'shape'], 'y'), field(2, 'focus'),
  floats('box', [0.125, 0.125, 0.875, 0.875]),
  floats('rest', [1, 0.25, 0.25, 0.375, 0.375, 0.95, 2, 0.625, 0.25, 0.75, 0.375, 0.95, 2]),
  constant('shape', [1, 3, 6]), tensor(11, 'x', 1, [1, 3, 224, 224]), tensor(12, 'y', 1, [1, 3, 6])),
  field(8, 16, 13));
const text = model(tensor(11, 'input_ids', 7, ['batch_size', 'sequence_length']),
  node('Gather', ['input_ids', 'index'], 'word', attribute('axis', 1)),
  node('Equal', ['word', 'colors'], 'matches'), node('Cast', ['matches'], 'y', attribute('to', 1)),
  constant('index', [1]), constant('colors', [1, 2, 3]));
// In the synthetic vocabulary, good and Mallard map to red, poor to green
// and all three background prompts to blue.
const tokenizer = JSON.stringify({
  version: '1.0',
  normalizer: { type: 'Sequence', normalizers: [
    ['a beautifully composed professional photograph', 'red'], ['a poorly composed amateur snapshot', 'green'],
    ['a wildlife photograph of a Mallard', 'red'], ['a landscape photograph', 'blue'],
    ['a photograph of an object', 'blue'], ['a photograph of another animal', 'blue'],
  ].map(([String, content]) => ({ type: 'Replace', pattern: { String }, content })) },
  model: { type: 'WordLevel', vocab: { unknown: 0, red: 1, green: 2, blue: 3 }, unk_token: 'unknown' },
  post_processor: { type: 'RobertaProcessing', sep: ['end', 49407], cls: ['start', 49406],
    trim_offsets: false, add_prefix_space: false },
});

const catalog_id = 'a'.repeat(64);
const labels = ['red', 'green', 'blue', 'red', 'blue', 'green'];
const photos = labels.map((_, i) => ({ id: i + 1, uuid: 'fixture-' + i, editCount: 0 }));
const common = { catalog_id, allow_processing: true };
const directory = mkdtempSync(join(tmpdir(), 'visual-index-'));
function pin(name, data) {
  writeFileSync(join(directory, name), data);
  return createHash('sha256').update(data).digest('hex');
}
async function call(action, args) {
  if (action === 'find_duplicate_groups') {
    const [id] = args.photo_ids;
    assert.deepEqual(args.local_focus, { ...common, mode: 'eyes' });
    const data = Buffer.alloc(256 * 384 * 4);
    for (let y = 0; y < 384; y++) {
      const value = (id === 3 ? 100 : 225) + (y % 2 ? 1 : -1) * (id === 1 ? 5 : 20);
      data.fill(value, y * 1024, (y + 1) * 1024);
    }
    const frame = jpeg.encode({ data, width: 256, height: 384 }, 100).data;
    return { result: { catalog_id, photo_id: id, capture_time: id, rendered_by: 'cache',
      image: { data: frame.toString('base64'), mime_type: 'image/jpeg' } } };
  }
  if (action === 'search_visual_index') {
    assert.deepEqual(args, { rating: 4, limit: 500, offset: undefined, include_revision: true });
    return { result: { catalog_id, photos, count: photos.length, has_more: false } };
  }
  if (action === 'apply_photo_suggestions') {
    assert.deepEqual(args.selections, [{ ...photos[0], keyword: 'Birds|Mallard' }]);
    return { result: { applied: args.selections } };
  }
  const rows = args.uuids.map(uuid => photos.find(row => row.uuid === uuid));
  if (action === 'suggest_photo_metadata') return { result: { catalog_id, photos: rows, paths_checked: true } };
  if (action === 'resolve_photo_uuids') return { result: { catalog_id, photos: rows } };
  assert.equal(action, 'update_visual_index');
  const [{ id, uuid }] = rows;
  const rgb = [16, 16, 16, 255];
  rgb[labels.indexOf(labels[id - 1])] = id > 3 ? 185 : 255;
  const data = jpeg.encode({ data: Buffer.alloc(32 * 24 * 4, Buffer.from(rgb)), width: 32, height: 24 }, 95).data;
  return { result: { catalog_id, uuid, photo_id: id, image: { data: data.toString('base64'), mime_type: 'image/jpeg' } } };
}

const client = new Client({ name: 'visual-fixtures', version: '1' });
let server;
try {
  process.env.LIGHTROOM_MCP_INFERENCE_PYTHON = resolve(process.argv[2]);
  process.env.LIGHTROOM_MCP_FOCUS = JSON.stringify({ model: join(directory, 'focus.onnx'), sha256: pin('focus.onnx', focus) });
  process.env.LIGHTROOM_MCP_CLIP = JSON.stringify({ directory, vision: pin('vision.onnx', vision),
    publisher: 'lightroom-mcp', source: 'test-visual-index.mjs', revision: 'synthetic-v1', license: 'MIT',
    text: pin('text.onnx', text), tokenizer: pin('tokenizer.json', tokenizer) });
  server = createMcpServer({ dispatcher: { call }, isReady: () => true },
    { toolsets: ['analysis'], allowedCatalogs: null, readOnly: false });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(a), client.connect(b)]);
  for (const [ids, keeper] of [[[1, 2], 2], [[1, 3], null]]) {
    const response = await client.callTool({ name: 'find_duplicate_groups', arguments: {
      photo_ids: ids, max_hamming_distance: 64, rank_keepers: true, local_focus: { ...common, mode: 'eyes' },
    } });
    assert.equal(response.content.length, 1);
    const { groups, unprocessed } = JSON.parse(response.content[0].text);
    assert.deepEqual(unprocessed, []);
    assert.equal(groups[0].suggested_keeper, keeper);
    if (!keeper) assert.deepEqual(groups[0].review_reasons, ['low_detection_confidence']);
  }
  console.log('Offline eye focus ranked the sharper crop and abstained on low confidence.');
  async function run(name, args) {
    const reply = await client.callTool({ name, arguments: { ...common, ...args } });
    assert.ok(!reply.isError, reply.content[0].text);
    return JSON.parse(reply.content[0].text);
  }
  const refresh = { action: 'refresh', uuids: photos.map(p => p.uuid) };
  // Simulate the stdio host exiting inside inference. The next writer must
  // acquire the very same catalog lock without any manual cleanup.
  const interruptWriter = signal => spawnSync(process.execPath, ['--input-type=module', '-e', `
    import { visualIndex } from "${new URL('../dist/visual-index.js', import.meta.url).href}";
    const catalog_id = '${catalog_id}';
    const photos = [${JSON.stringify(photos[0])}];
    const call = async name => {
      const payload = name === 'resolve_photo_uuids' ? { catalog_id, photos }
        : { catalog_id, uuid: photos[0].uuid, photo_id: photos[0].id };
      return { content: [{ type: 'text', text: JSON.stringify(payload) },
        { type: 'image', data: 'AA==', mimeType: 'image/jpeg' }] };
    };
    const run = visualIndex(call, process.env, () => new Promise(() => {
      if (!process.argv[1]) process.exit(42);
      setTimeout(() => process.exit(43), 3000);
      process.kill(process.pid, process.argv[1]);
    }));
    await run('update_visual_index', { catalog_id, allow_processing: true, action: 'refresh', uuids: [photos[0].uuid] });
  `, signal], { timeout: 10000 });
  const exits = [['', 42]];
  if (process.platform !== 'win32') exits.push(['SIGTERM', 143], ['SIGINT', 130]);
  for (const [signal, code] of exits) {
    const interrupted = interruptWriter(signal);
    assert.equal(interrupted.status, code, String(interrupted.stderr));
  }
  assert.ok((await run('update_visual_index', refresh)).rows.every(r => r.status === 'indexed'));
  for (const [i, label] of labels.slice(0, 3).entries()) {
    for (const query of [{ text: label }, { reference_uuid: photos[i].uuid }]) {
      const expected = query.text ? 2 : 1;
      const { results, coverage } = await run('search_visual_index', { ...query, filters: { rating: 4 }, top_k: expected });
      assert.equal(coverage.indexed, 6);
      assert.equal(results.length, expected);
      assert.ok(results.every(r => labels[r.id - 1] === label && r.uuid !== query.reference_uuid));
    }
  }
  const preview = await run('suggest_photo_metadata', { uuids: refresh.uuids, species: ['Birds|Mallard'] });
  assert.equal(preview.results.length, 6);
  assert.equal(labels[preview.results[0].change.id - 1], 'red');
  assert.equal(labels[preview.results.at(-1).change.id - 1], 'green');
  for (const { change } of preview.results) {
    assert.equal(change.keyword, labels[change.id - 1] === 'red' ? 'Birds|Mallard' : undefined);
  }
  const approval = { name: 'apply_photo_suggestions', arguments: {
    catalog_id, proposal_id: preview.proposal_id, approve: true, selections: [{ ...photos[0], keyword: 'Birds|Mallard' }],
  } };
  const applied = await client.callTool(approval);
  assert.deepEqual(JSON.parse(applied.content[0].text).applied, approval.arguments.selections);
  assert.equal((await client.callTool(approval)).isError, true);
  console.log('Synthetic CLIP preview ranked six photos, selected one keyword and refused replay.');
  writeFileSync(join(directory, 'tokenizer.json'), 'changed');
  const bad = await client.callTool({ name: 'search_visual_index', arguments: { ...common, text: 'blue', filters: { rating: 4 } } });
  assert.equal(bad.isError, true);
  assert.match(bad.content[0].text, /integrity_mismatch/);
  console.log('Six synthetic photos. Text precision@2 and image precision@1 both 1.0 across three labels.');
} finally {
  await client.close();
  await server?.close();
  rmSync(directory, { recursive: true, force: true });
}
