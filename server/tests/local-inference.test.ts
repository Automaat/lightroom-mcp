import { afterEach, beforeAll, beforeEach, expect, it, jest } from '@jest/globals';
import { EventEmitter } from 'node:events';
import { resolve } from 'node:path';
import type { inferImage as InferImage } from '../src/local-inference.js';

const kill = jest.fn();
const end = jest.fn();
const stdin = Object.assign(new EventEmitter(), { end });
type Callback = (err: Error | null, output: string) => void;
let complete: Callback;
const execFile = jest.fn((_python: string, _args: string[], _options: object, callback: Callback) => {
  complete = callback;
  return { kill, stdin };
});
let inferImage: typeof InferImage;
beforeAll(async () => {
  jest.doMock('node:child_process', () => ({ execFile }));
  ({ inferImage } = await import('../src/local-inference.js'));
});

const request = {
  python: resolve('trusted/python'), model: resolve('private model'),
  image: resolve('private image'), sha256: 'A'.repeat(64), allowProcessing: true,
};
let controller: AbortController;
beforeEach(() => {
  jest.clearAllMocks();
  stdin.removeAllListeners();
  controller = new AbortController();
});
afterEach(() => { jest.useRealTimers(); });

it('refuses missing consent, untrusted paths and missing integrity pins before launch', async () => {
  for (const [changes, error] of [
    [{ allowProcessing: false }, 'processing_disabled'],
    [{ python: undefined }, 'runtime_unavailable'],
    [{ python: 'python' }, 'runtime_unavailable'],
    [{ image: '//host/file.jpg' }, 'invalid_request'],
    [{ model: 'https://example.org/model' }, 'invalid_request'],
    [{ sha256: 'bad' }, 'invalid_request'],
  ] as const) {
    await expect(inferImage({ ...request, ...changes }, controller.signal)).resolves.toEqual({ ok: false, error });
  }
  controller.abort();
  await expect(inferImage(request, controller.signal)).resolves.toMatchObject({ error: 'cancelled' });
  expect(execFile).not.toHaveBeenCalled();
});

it('passes private paths only on stdin and keeps the interpreter isolated', async () => {
  const result = inferImage(request, controller.signal);
  const [python, args, options] = execFile.mock.calls[0];
  expect(python).toBe(request.python);
  expect(args.slice(0, 3)).toEqual(['-I', '-B', '-c']);
  expect(args.join(' ')).not.toContain('private');
  expect(options).toMatchObject({ env: { ORT_DISABLE_TELEMETRY: '1' } });
  expect(options).not.toHaveProperty('env.PATH');
  expect(end).toHaveBeenCalledWith(JSON.stringify([request.model, 'a'.repeat(64), request.image]));
  complete(null, '{"shape":[1,2],"values":[0,1]}');
  await expect(result).resolves.toEqual({ ok: true, sha256: 'a'.repeat(64), shape: [1, 2], values: [0, 1] });
  controller.abort();
  expect(kill).not.toHaveBeenCalled();
});

it.each(['cancelled', 'timeout'])('kills and reaps a worker on %s', async error => {
  jest.useFakeTimers();
  const result = inferImage(request, controller.signal);
  if (error === 'timeout') jest.advanceTimersByTime(30000);
  else controller.abort();
  expect(kill).toHaveBeenCalledWith('SIGKILL');
  complete(new Error('private data'), '');
  await expect(result).resolves.toEqual({ ok: false, error });
  expect(jest.getTimerCount()).toBe(0);
});

it.each([{ signal: 'SIGALRM' }, { code: 124 }])('reports a worker deadline %j', async reason => {
  const result = inferImage(request, controller.signal);
  complete(Object.assign(new Error(), reason), '');
  await expect(result).resolves.toEqual({ ok: false, error: 'timeout' });
});

it.each([
  ['"invalid_model"', 'invalid_model'],
  ['"private path"', 'inference_failed'],
  ['{"shape":[1],"values":[1e999]}', 'inference_failed'],
  ['{"shape":[1],"values":[2,3]}', 'inference_failed'],
  ['{"shape":[0],"values":[]}', 'inference_failed'],
  ['not json', 'inference_failed'],
])('bounds and sanitizes worker output %s', async (output, error) => {
  const result = inferImage(request, controller.signal);
  complete(null, output);
  await expect(result).resolves.toEqual({ ok: false, error });
});

it('handles a missing interpreter and broken pipe without leaking diagnostics', async () => {
  const result = inferImage(request, controller.signal);
  stdin.emit('error', new Error('EPIPE'));
  complete(new Error('private path'), '');
  await expect(result).resolves.toEqual({ ok: false, error: 'runtime_unavailable' });
});
