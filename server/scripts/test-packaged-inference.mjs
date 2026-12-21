// Pass a trusted, provisioned Python as the second argument to enable real CPU inference.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync, truncateSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import jpeg from 'jpeg-js';

const entry = resolve(process.argv[2]);
const runtime = process.argv[3];
const [cmd, ...args] = entry.endsWith('.js') ? [process.execPath, entry] : [entry];
const dir = mkdtempSync(join(tmpdir(), 'inference-'));
const model = join(dir, 'private model.onnx');
const image = join(dir, 'private image.jpg');
// Original ONNX IR 8, opset 13. Encode these tiny unary graphs without an ONNX build dependency.
function unary(op, edge, outputEdge = edge) {
  const bytes = (...parts) => Buffer.concat(parts.map(p => typeof p === 'number' ? Buffer.of(p) : Buffer.from(p)));
  function field(id, ...parts) {
    const body = bytes(...parts);
    assert.ok(body.length < 128 && id < 16);
    return bytes(8 * id + 2, body.length, body);
  }
  function tensor(id, name, size) {
    const dims = [1, 3, size, size].map(d =>
      field(1, 8, d < 128 ? d : bytes((d & 127) | 128, d >> 7)));
    return field(id, field(1, name), field(2, field(1, 8, 1, field(2, ...dims))));
  }
  const node = field(1, field(1, 'x'), field(2, 'y'), field(4, op));
  const graph = field(7, node, field(2, 'test'), tensor(11, 'x', edge), tensor(12, 'y', outputEdge));
  return bytes(8, 8, graph, field(8, 16, 13));
}
const graph = unary('GlobalAveragePool', 2, 1);
const digest = data => createHash('sha256').update(data).digest('hex');
const hash = digest(graph);

function call(python, expected, sha = hash) {
  const result = spawnSync(cmd, [...args, 'infer-image', '--allow-processing', model, sha, image], {
    cwd: dir, encoding: 'utf8', timeout: 35000,
    env: { SystemRoot: process.env.SystemRoot, LIGHTROOM_MCP_INFERENCE_PYTHON: python },
  });
  assert.equal(result.status, expected ? 1 : 0, result.stderr + result.stdout);
  assert.doesNotMatch(result.stdout + result.stderr, /private|Traceback/);
  const report = JSON.parse(result.stdout);
  if (expected) assert.deepEqual(report, { ok: false, error: expected });
  return report;
}

try {
  const windows = process.platform === 'win32';
  const empty = join(dir, 'empty');
  const python = join(empty, windows ? 'Scripts/python.exe' : 'bin/python');
  const setup = spawnSync(windows ? 'python' : 'python3', ['-I', '-m', 'venv', '--without-pip', empty]);
  assert.equal(setup.status, 0, String(setup.stderr));
  call(undefined, 'runtime_unavailable');
  call(join(dir, 'missing'), 'runtime_unavailable');
  call(python, 'model_unavailable');
  writeFileSync(model, graph);
  call(python, 'integrity_mismatch', '0'.repeat(64));
  call(python, 'runtime_unavailable');
  truncateSync(model, (256 << 20) + 1);
  call(python, 'model_unavailable');

  if (runtime) {
    const bad = Buffer.from('invalid');
    // One invalid file, one oversized input and one output with 67,500 elements.
    for (const invalid of [bad, unary('Identity', 1025), unary('Identity', 150)]) {
      writeFileSync(model, invalid);
      call(runtime, 'invalid_model', digest(invalid));
    }
    const log = unary('Log', 2);
    writeFileSync(model, log);
    writeFileSync(image, jpeg.encode({ data: Buffer.alloc(16), width: 2, height: 2 }, 100).data);
    call(runtime, 'inference_failed', digest(log)); // log(0) is non-finite.
    writeFileSync(model, graph);
    writeFileSync(image, bad);
    call(runtime, 'invalid_image');
    for (const color of [[255, 0, 0], [0, 0, 255]]) {
      const data = Buffer.alloc(16, Buffer.from([...color, 255]));
      writeFileSync(image, jpeg.encode({ data, width: 2, height: 2 }, 100).data);
      const report = call(runtime);
      assert.equal(report.ok, true);
      assert.equal(report.sha256, hash);
      assert.deepEqual(report.shape, [1, 3, 1, 1]);
      assert.equal(report.values.length, 3);
      color.forEach((value, i) => assert.ok(Math.abs(report.values[i] - value / 255) < 0.02));
    }
  }
  console.log(runtime ? 'Offline inference and failure checks passed' : 'Offline failure checks passed');
} finally {
  rmSync(dir, { recursive: true, force: true });
}
