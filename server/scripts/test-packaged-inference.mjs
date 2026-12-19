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
// Original ONNX IR 8, opset 13. x float[1,3,2,2] -> GlobalAveragePool -> y float[1,3,1,1].
const graph = Buffer.from('CAg6WwoZCgF4EgF5IhFHbG9iYWxBdmVyYWdlUG9vbBIEdGVzdFobCgF4EhYKFAgBEhAKAggBCgIIAwoCCAIKAggCYhsKAXkSFgoUCAESEAoCCAEKAggDCgIIAQoCCAFCAhAN', 'base64');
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
    writeFileSync(model, bad);
    call(runtime, 'invalid_model', digest(bad));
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
