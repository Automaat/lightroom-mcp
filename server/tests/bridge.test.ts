import { describe, it, expect, afterEach } from '@jest/globals';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import { createMcpServer } from '../src/create-server.js';
import { Bridge, NO_OWNER_MESSAGE, unreachableOwnerMessage, type Leader } from '../src/bridge.js';
import { BrokerClient, BrokerServer, MAX_FRAME_BYTES, OWNER_LOST_MESSAGE, brokerPath, signNonce, type ToolCaller } from '../src/broker.js';
import { acquireInstanceLock, LockHeldError, type InstanceLock } from '../src/instance-lock.js';
import type { ToolResponse } from '../src/tool-handler.js';

function text(resp: ToolResponse): string {
  return resp.content[0]?.text ?? '';
}

function ok(body: string): ToolResponse {
  return { content: [{ type: 'text', text: body }] };
}

function waitFor(check: () => boolean, timeoutMs = 3000): Promise<void> {
  return new Promise((resolve, reject) => {
    const start = Date.now();
    const tick = () => {
      if (check()) return resolve();
      if (Date.now() - start > timeoutMs) return reject(new Error('waitFor timeout'));
      setTimeout(tick, 10);
    };
    tick();
  });
}

const tmpDirs: string[] = [];
function tmpDir(): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lrmcp-'));
  tmpDirs.push(dir);
  return dir;
}

const isWindows = process.platform === 'win32';
const unixOnly = isWindows ? it.skip : it;

function ipcPath(dir: string): string {
  if (isWindows) return `\\\\.\\pipe\\${path.basename(dir)}`;
  return brokerPath(58763, 58764, dir);
}

afterEach(() => {
  while (tmpDirs.length > 0) {
    fs.rmSync(tmpDirs.pop()!, { recursive: true, force: true });
  }
});

describe('brokerPath', () => {
  it('uses a named pipe on Windows', () => {
    expect(brokerPath(1, 2, '/x', 'win32')).toMatch(/^\\\\\.\\pipe\\lightroom-mcp-.+-bridge-1-2$/);
  });

  it('uses a socket in the config dir when the path fits', () => {
    expect(brokerPath(1, 2, '/cfg', 'darwin')).toBe(path.join('/cfg', 'bridge-1-2.sock'));
  });

  it('measures the socket path in bytes, not characters', () => {
    const p = brokerPath(1, 2, '/' + 'ż'.repeat(45), 'darwin');
    expect(p.startsWith(os.tmpdir())).toBe(true);
  });

  it('falls back to the temp dir when the config path is too long for a Unix socket', () => {
    const long = '/' + 'a'.repeat(120);
    const p = brokerPath(1, 2, long, 'linux');
    expect(p.startsWith(os.tmpdir())).toBe(true);
    expect(p).toMatch(/bridge-1-2\.sock$/);
  });
});

describe('broker', () => {
  const closers: Array<() => void> = [];
  afterEach(() => {
    while (closers.length > 0) closers.pop()!();
  });

  async function serve(
    callTool: ToolCaller,
    token = 't',
    log: (msg: string) => void = () => {},
  ) {
    const p = ipcPath(tmpDir());
    const server = new BrokerServer({ path: p, callTool, readToken: () => token, log });
    await server.listen();
    closers.push(() => server.close());
    return { p, server };
  }

  async function connect(p: string, token: string | null = 't', onClose?: () => void) {
    const client = new BrokerClient({ path: p, readToken: () => token, onClose });
    await client.connect();
    closers.push(() => client.close());
    return client;
  }

  it('recovers after owner loss only for the originating MCP caller, without resending the write', async () => {
    let written: string | undefined;
    let writes = 0;
    const plugin: ToolCaller = async (name, args) => {
      const key = (args as { operation_id: string }).operation_id;
      if (name === 'get_operation_status') {
        return ok(JSON.stringify({ status: key === written ? 'completed' : 'unknown' }));
      }
      writes++;
      written = key;
      return new Promise(() => {});
    };
    const first = await serve(plugin);
    let broker = await connect(first.p);
    const caller = async (readOnly: boolean) => {
      const server = createMcpServer({ callTool: (...args) => broker.callTool(...args) }, { readOnly });
      const client = new Client({ name: 'recovery', version: '1' });
      const [a, b] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(a), client.connect(b)]);
      closers.push(() => { void client.close(); void server.close(); });
      return client;
    };
    const client = await caller(false);
    const operation_id = 'e'.repeat(32);
    const write = client.callTool({ name: 'export_photos', arguments: { photo_ids: [42], destination: '/out', operation_id } });
    await waitFor(() => written !== undefined);
    expect(written).not.toEqual(operation_id);
    first.server.close();
    expect(JSON.stringify(await write)).toContain(operation_id);
    broker = await connect((await serve(plugin)).p);
    const lookup = { name: 'get_operation_status', arguments: { operation_id } };
    expect(JSON.stringify(await client.callTool(lookup))).toContain('completed');
    for (const readOnly of [false, true]) {
      expect(JSON.stringify(await (await caller(readOnly)).callTool(lookup))).toContain('unknown');
    }
    expect(writes).toBe(1);
  });

  async function rawHandshake(p: string, token: string) {
    const sock = net.createConnection(p);
    closers.push(() => sock.destroy());
    sock.setEncoding('utf8');
    const lines: string[] = [];
    let buffer = '';
    sock.on('data', (chunk: string) => {
      buffer += chunk;
      let idx: number;
      while ((idx = buffer.indexOf('\n')) !== -1) {
        lines.push(buffer.slice(0, idx));
        buffer = buffer.slice(idx + 1);
      }
    });
    await new Promise<void>((resolve) => sock.once('connect', () => resolve()));
    sock.write(JSON.stringify({ challenge: 'c' }) + '\n');
    await waitFor(() => lines.length > 0);
    const hello = JSON.parse(lines.shift()!) as { nonce: string; proof: string };
    expect(hello.proof).toBe(signNonce(token, 'owner:c'));
    return { sock, hello, lines };
  }

  it('requests comparison frames only for followers that opt in', async () => {
    const { p } = await serve(async (_name, _args, options) =>
      ok(options?.includeComparison ? 'frames' : 'sheet'));
    const client = await connect(p);
    expect(text(await client.callTool('compare_edits', {}))).toBe('sheet');
    expect(text(await client.callTool('compare_edits', {}, { includeComparison: true }))).toBe('frames');
    expect(text(await client.callTool('compare_edits', {}))).toBe('sheet');
  });

  it('forwards tool calls and returns the owner response', async () => {
    const { p } = await serve(async (name, args) => ok(`${name}:${JSON.stringify(args)}`));
    const client = await connect(p);

    const [a, b] = await Promise.all([
      client.callTool('get_selection', {}),
      client.callTool('search_photos', { query: 'x' }),
    ]);

    expect(text(a)).toBe('get_selection:{}');
    expect(text(b)).toBe('search_photos:{"query":"x"}');
  });

  it('adds structured metadata after broker forwarding and leaves errors alone', async () => {
    const metadata = { photo_id: 1, path: '/saved/1.jpg' };
    const reply = ok(JSON.stringify(metadata));
    const { p } = await serve(async name => name === 'get_photo_preview' ? reply : { ...reply, isError: true });
    const broker = await connect(p);
    const server = createMcpServer({ callTool: (name, args, options) => broker.callTool(name, args, options) });
    const client = new Client({ name: 'broker-test', version: '1' });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    try {
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
      const request = { name: 'get_photo_preview', arguments: { photo_id: 1, save_to: '/saved' } };
      expect(await broker.callTool(request.name, request.arguments)).toEqual(reply);
      expect(await client.callTool(request)).toEqual({ ...reply, structuredContent: metadata });
      expect(await client.callTool({ name: 'list_collections' })).toEqual({ ...reply, isError: true });
    } finally {
      await client.close();
      await server.close();
    }
  });

  it('returns an error instead of dropping the connection for an oversized reply', async () => {
    const dir = tmpDir();
    const huge = 'x'.repeat(MAX_FRAME_BYTES + 1);
    const server = new BrokerServer({ path: ipcPath(dir), callTool: async () => ok(huge), readToken: () => 't' });
    await server.listen();
    let closed = false;
    const client = new BrokerClient({ path: ipcPath(dir), readToken: () => 't', onClose: () => { closed = true; } });
    await client.connect();

    const reply = await client.callTool('search_photos', {});

    expect(reply.isError).toBe(true);
    expect(text(reply)).toContain('too large');
    expect(closed).toBe(false);
    client.close();
    await server.close();
  });

  it('refuses to connect a follower whose token does not match', async () => {
    const { p } = await serve(async () => ok('done'));

    await expect(connect(p, 'wrong')).rejects.toThrow(/could not prove/);
    await expect(connect(p, null)).rejects.toThrow(/could not prove/);
  });

  it('rejects a call signed with the wrong token', async () => {
    const calls: string[] = [];
    const { p } = await serve(async (name) => {
      calls.push(name);
      return ok('done');
    });
    const { sock, hello, lines } = await rawHandshake(p, 't');

    sock.write(JSON.stringify({ id: 7, auth: signNonce('wrong', `follower:${hello.nonce}`), name: 'ping' }) + '\n');

    await waitFor(() => lines.length > 0);
    expect(JSON.parse(lines[0]!)).toMatchObject({ id: 7, result: { isError: true } });
    expect(lines[0]).toMatch(/token mismatch/);
    expect(calls).toEqual([]);
  });

  it('fails in-flight calls when the owner goes away', async () => {
    let release: (() => void) | undefined;
    const { p, server } = await serve(
      () => new Promise<ToolResponse>((resolve) => (release = () => resolve(ok('late')))),
    );
    let closed = false;
    const client = await connect(p, 't', () => (closed = true));

    const pending = client.callTool('export_photos', {});
    await waitFor(() => release !== undefined);
    server.close();

    const resp = await pending;
    expect(resp.isError).toBe(true);
    expect(text(resp)).toBe(OWNER_LOST_MESSAGE);
    expect(closed).toBe(true);
    expect(client.isConnected()).toBe(false);
    expect(text(await client.callTool('ping', {}))).toBe(OWNER_LOST_MESSAGE);
    release?.();
  });

  it('reports when follower calls in flight have finished', async () => {
    let release: (() => void) | undefined;
    const { p, server } = await serve(
      () => new Promise<ToolResponse>((resolve) => (release = () => resolve(ok('late')))),
    );
    const client = await connect(p, 't');

    expect(await server.whenIdle(10)).toBe(true);
    const pending = client.callTool('export_photos', {});
    await waitFor(() => release !== undefined);
    expect(server.inFlightCalls()).toBe(1);
    expect(await server.whenIdle(20)).toBe(false);

    const idle = server.whenIdle(2000);
    release?.();
    expect(await idle).toBe(true);
    expect(text(await pending)).toBe('late');
    expect(server.inFlightCalls()).toBe(0);
  });

  unixOnly('replaces a stale socket file left by a dead owner', async () => {
    const p = ipcPath(tmpDir());
    fs.writeFileSync(p, '', { mode: 0o600, flag: 'wx' });
    const server = new BrokerServer({ path: p, callTool: async () => ok('x'), readToken: () => null });
    await server.listen();
    closers.push(() => server.close());

    const client = await connect(p, null);
    expect(text(await client.callTool('ping', {}))).toBe('x');
  });

  it.each(['not json', 'null', '[]', '1', '"x"', '{"id":"1","name":"ping"}', '{"id":1,"name":"ping","auth":5}'])(
    'survives a malformed request line %s',
    async (line) => {
      const logs: string[] = [];
      const { p } = await serve(async () => ok('x'), 't', (m) => logs.push(m));
      const { sock } = await rawHandshake(p, 't');

      sock.write(line + '\n');

      await waitFor(() => logs.length > 0);
      expect(logs[0]).toMatch(/malformed request/);
      const client = await connect(p);
      expect(text(await client.callTool('ping', {}))).toBe('x');
    },
  );

  it('drops a follower that opens without a challenge', async () => {
    const logs: string[] = [];
    const { p } = await serve(async () => ok('x'), 't', (m) => logs.push(m));
    const sock = net.createConnection(p);
    closers.push(() => sock.destroy());
    const closed = new Promise<void>((resolve) => sock.once('close', () => resolve()));
    await new Promise<void>((resolve) => sock.once('connect', () => resolve()));

    sock.write('{"id":1,"name":"ping","auth":null}\n');

    await closed;
    expect(logs[0]).toMatch(/without a challenge/);
  });

  it('drops a peer that streams an oversized unterminated frame', async () => {
    const { p } = await serve(async () => ok('x'));
    const sock = net.createConnection(p);
    closers.push(() => sock.destroy());
    sock.on('error', () => {});
    const closed = new Promise<void>((resolve) => sock.once('close', () => resolve()));
    await new Promise<void>((resolve) => sock.once('connect', () => resolve()));

    sock.write('x'.repeat(4096));

    await closed;
  });

  it('refuses an impostor owner without leaking the token', async () => {
    const p = ipcPath(tmpDir());
    const received: string[] = [];
    const squatter = net.createServer((sock) => {
      sock.setEncoding('utf8');
      sock.on('data', (chunk: string) => {
        received.push(chunk);
        sock.write(JSON.stringify({ nonce: 'n', proof: 'forged' }) + '\n');
      });
    });
    await new Promise<void>((resolve) => squatter.listen(p, () => resolve()));
    closers.push(() => squatter.close());
    const client = new BrokerClient({ path: p, readToken: () => 'secret-token' });

    await expect(client.connect()).rejects.toThrow(/could not prove/);
    expect(client.isConnected()).toBe(false);
    expect(received.join('')).not.toContain('secret-token');
  });

  it('gives up on an owner that never greets', async () => {
    const p = ipcPath(tmpDir());
    const silent = net.createServer(() => {});
    await new Promise<void>((resolve) => silent.listen(p, () => resolve()));
    closers.push(() => silent.close());
    const client = new BrokerClient({ path: p, readToken: () => null, helloTimeoutMs: 50 });

    await expect(client.connect()).rejects.toThrow(/did not greet/);
    expect(client.isConnected()).toBe(false);
  });

  it('gives up on an owner that hangs up before greeting', async () => {
    const p = ipcPath(tmpDir());
    const rude = net.createServer((sock) => sock.destroy());
    await new Promise<void>((resolve) => rude.listen(p, () => resolve()));
    closers.push(() => rude.close());
    const client = new BrokerClient({ path: p, readToken: () => null });

    await expect(client.connect()).rejects.toThrow();
  });
});

describe('Bridge', () => {
  const bridges: Bridge[] = [];
  afterEach(() => {
    while (bridges.length > 0) bridges.pop()!.stop();
  });

  function makeBridge(
    dir: string,
    label: string,
    started: string[],
    stopped: string[] = [],
    call?: ToolCaller,
  ) {
    const bridge = new Bridge({
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: (): Leader => {
        started.push(label);
        return {
          callTool: call ?? (async (name) => ok(`${label}:${name}`)),
          stop: () => stopped.push(label),
        };
      },
      readToken: () => 'tok',
      retryMs: 20,
      readyWaitMs: 2000,
      log: () => {},
    });
    bridges.push(bridge);
    return bridge;
  }


  it('forwards progress and cancel from a follower across the broker', async () => {
    const dir = tmpDir();
    let cancelled = false;
    const a = makeBridge(dir, 'a', [], [], async (_name, _args, options) => {
      options?.onProgress?.({ progress: 1, total: 2, message: 'a.jpg' });
      await new Promise<void>((resolve) => options?.signal?.addEventListener('abort', () => {
        cancelled = true; resolve();
      }, { once: true }));
      return ok('stopped after first photo');
    });
    const b = makeBridge(dir, 'b', []);
    await a.start();
    await b.start();
    const controller = new AbortController();
    const progress: unknown[] = [];

    const pending = b.callTool('export_photos', {}, { signal: controller.signal, onProgress: (value) => {
      progress.push(value); controller.abort();
    } });

    expect(text(await pending)).toBe('stopped after first photo');
    expect(cancelled).toBe(true);
    expect(progress).toEqual([{ progress: 1, total: 2, message: 'a.jpg' }]);
    expect(b.role()).toBe('follower');
  });

  it('lets a second bridge start and forwards its calls to the owner', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const a = makeBridge(dir, 'a', started);
    const b = makeBridge(dir, 'b', started);

    await a.start();
    await b.start();

    expect(a.role()).toBe('leader');
    expect(b.role()).toBe('follower');
    expect(started).toEqual(['a']);
    expect(text(await b.callTool('get_selection', {}))).toBe('a:get_selection');
    expect(text(await a.callTool('get_selection', {}))).toBe('a:get_selection');
  });

  it('promotes a follower when the owner exits', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    const a = makeBridge(dir, 'a', started, stopped);
    const b = makeBridge(dir, 'b', started, stopped);
    await a.start();
    await b.start();

    a.stop();

    await waitFor(() => b.role() === 'leader');
    expect(stopped).toEqual(['a']);
    expect(started).toEqual(['a', 'b']);
    expect(text(await b.callTool('ping', {}))).toBe('b:ping');
  });

  it('finishes calls from other bridges before shutting down', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    let release: (() => void) | undefined;
    const a = makeBridge(dir, 'a', started, stopped, (name) =>
      new Promise<ToolResponse>((resolve) => (release = () => resolve(ok(`a:${name}`)))),
    );
    const b = makeBridge(dir, 'b', started, stopped);
    await a.start();
    await b.start();

    const pending = b.callTool('apply_denoise', {});
    await waitFor(() => release !== undefined);
    const done = a.shutdown(2000);
    await new Promise((resolve) => setTimeout(resolve, 50));

    expect(a.role()).toBe('leader');
    expect(stopped).toEqual([]);
    release?.();
    await done;
    expect(text(await pending)).toBe('a:apply_denoise');
    expect(stopped).toEqual(['a']);
    await waitFor(() => b.role() === 'leader');
  });

  it('gives up on calls from other bridges after the grace period', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    let called = false;
    const a = makeBridge(dir, 'a', started, stopped, () => {
      called = true;
      return new Promise<ToolResponse>(() => {});
    });
    const b = makeBridge(dir, 'b', started, stopped);
    await a.start();
    await b.start();

    const pending = b.callTool('export_photos', {});
    await waitFor(() => called);
    await a.shutdown(50);

    expect(text(await pending)).toBe(OWNER_LOST_MESSAGE);
    expect(stopped).toEqual(['a']);
  });

  it('shuts down at once when no call from another bridge is running', async () => {
    const dir = tmpDir();
    const stopped: string[] = [];
    const a = makeBridge(dir, 'a', [], stopped);
    const b = makeBridge(dir, 'b', [], stopped);
    await a.start();
    await b.start();
    expect(text(await b.callTool('ping', {}))).toBe('a:ping');

    const startedAt = Date.now();
    await a.shutdown(10_000);

    expect(Date.now() - startedAt).toBeLessThan(1000);
    expect(stopped).toEqual(['a']);
  });

  it('holds a call until the election settles', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const a = makeBridge(dir, 'a', started);
    const b = makeBridge(dir, 'b', started);
    await a.start();
    await b.start();
    a.stop();

    await waitFor(() => b.role() !== 'follower');
    expect(text(await b.callTool('ping', {}))).toBe('b:ping');
  });

  it('releases the lock and retries when the owner fails to start', async () => {
    const dir = tmpDir();
    let attempts = 0;
    const logs: string[] = [];
    const bridge = new Bridge({
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => {
        attempts += 1;
        if (attempts === 1) throw new Error('boom');
        return { callTool: async () => ok('second'), stop: () => {} };
      },
      readToken: () => null,
      retryMs: 20,
      log: (m) => logs.push(m),
    });
    bridges.push(bridge);

    await bridge.start();

    await waitFor(() => bridge.role() === 'leader');
    expect(logs[0]).toMatch(/failed to start as owner: boom/);
    expect(text(await bridge.callTool('ping', {}))).toBe('second');
  });

  unixOnly('releases the lock without taking the plugin when it cannot serve other bridges', async () => {
    const dir = tmpDir();
    const blocker = path.join(dir, 'blocked');
    fs.mkdirSync(path.join(blocker, 'bridge-58763-58764.sock'), { recursive: true, mode: 0o700 });
    fs.writeFileSync(path.join(blocker, 'bridge-58763-58764.sock', 'keep'), '', { mode: 0o600, flag: 'wx' });
    const started: string[] = [];
    const logs: string[] = [];
    const bridge = new Bridge({
      ipcPath: ipcPath(blocker),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => {
        started.push('x');
        return { callTool: async () => ok('x'), stop: () => {} };
      },
      readToken: () => null,
      retryMs: 1000,
      log: (m) => logs.push(m),
    });
    bridges.push(bridge);

    await bridge.start();

    expect(bridge.role()).toBe('none');
    expect(started).toEqual([]);
    expect(logs[0]).toMatch(/failed to serve other bridges/);
    expect(() => acquireInstanceLock(58763, 58764, dir).release()).not.toThrow();
  });

  function fakeLock(): { lock: InstanceLock; lose: () => void } {
    let listener: (() => void) | null = null;
    return {
      lock: { release: () => {}, onLost: (l) => (listener = l) },
      lose: () => listener?.(),
    };
  }

  unixOnly('steps down when another bridge reclaims its lock', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    const stale = fakeLock();
    let electionsA = 0;
    const a = new Bridge({
      ipcPath: ipcPath(dir),
      acquireLock: () => (electionsA++ === 0 ? stale.lock : acquireInstanceLock(58763, 58764, dir)),
      startLeader: () => {
        started.push('a');
        return { callTool: async (name) => ok(`a:${name}`), stop: () => stopped.push('a') };
      },
      readToken: () => 'tok',
      retryMs: 20,
      log: () => {},
    });
    bridges.push(a);
    await a.start();
    const b = makeBridge(dir, 'b', started, stopped);
    await b.start();
    expect(a.role()).toBe('leader');
    expect(b.role()).toBe('leader');

    stale.lose();

    await waitFor(() => a.role() === 'follower');
    expect(stopped).toEqual(['a']);
    expect(text(await a.callTool('ping', {}))).toBe('b:ping');
    expect(fs.existsSync(ipcPath(dir))).toBe(true);
    const c = makeBridge(dir, 'c', started);
    await c.start();
    expect(c.role()).toBe('follower');
    expect(text(await c.callTool('ping', {}))).toBe('b:ping');
  });

  async function followHungOwner(
    dir: string,
    watch: { holderUnresponsive?: () => boolean; lockHolder?: () => number | null; hungPid?: number },
  ) {
    const hung = fakeLock();
    const a = new Bridge({
      ipcPath: ipcPath(dir),
      acquireLock: () => hung.lock,
      startLeader: () => ({ callTool: () => new Promise<ToolResponse>(() => {}), stop: () => {} }),
      readToken: () => 'tok',
      log: () => {},
    });
    bridges.push(a);
    await a.start();
    let elections = 0;
    const logs: string[] = [];
    const b = new Bridge({
      ipcPath: ipcPath(dir),
      acquireLock: () => {
        if (elections++ === 0) throw new LockHeldError(watch.hungPid ?? process.pid, 58763, 58764);
        return acquireInstanceLock(58763, 58764, dir);
      },
      startLeader: () => ({ callTool: async (name) => ok(`b:${name}`), stop: () => {} }),
      readToken: () => 'tok',
      holderUnresponsive: watch.holderUnresponsive,
      lockHolder: watch.lockHolder,
      holderCheckMs: 10,
      retryMs: 20,
      log: (m) => logs.push(m),
    });
    bridges.push(b);
    await b.start();
    expect(b.role()).toBe('follower');
    return { b, logs, elections: () => elections };
  }

  it('drops a hung owner once its heartbeat goes stale', async () => {
    let unresponsive = false;
    const { b, logs, elections } = await followHungOwner(tmpDir(), { holderUnresponsive: () => unresponsive });
    const stuck = b.callTool('export_photos', {});

    unresponsive = true;

    expect(text(await stuck)).toBe(OWNER_LOST_MESSAGE);
    await waitFor(() => elections() > 1);
    expect(logs).toContain('[bridge] owning bridge stopped responding, re-electing');
  });

  it('drops a hung owner once another follower has taken its lock', async () => {
    const hungPid = 111111;
    let holder = hungPid;
    const { b, logs, elections } = await followHungOwner(tmpDir(), {
      holderUnresponsive: () => false,
      lockHolder: () => holder,
      hungPid,
    });
    const stuck = b.callTool('export_photos', {});

    holder = 222222;

    expect(text(await stuck)).toBe(OWNER_LOST_MESSAGE);
    await waitFor(() => elections() > 1);
    expect(logs).toContain('[bridge] another bridge took over from the owning bridge, re-electing');
  });

  // A hung owner on Windows keeps its named pipe, so only Unix can take over its listener.
  unixOnly('takes over from a hung owner that still holds its listener', async () => {
    let unresponsive = false;
    const { b } = await followHungOwner(tmpDir(), { holderUnresponsive: () => unresponsive });

    unresponsive = true;

    await waitFor(() => b.role() === 'leader');
    expect(text(await b.callTool('ping', {}))).toBe('b:ping');
  });

  it('keeps forwarding through a single missed owner beat', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const a = makeBridge(dir, 'a', started);
    await a.start();
    let checks = 0;
    const b = new Bridge({
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => ({ callTool: async () => ok('b'), stop: () => {} }),
      readToken: () => 'tok',
      holderUnresponsive: () => checks++ % 2 === 0,
      holderCheckMs: 10,
      log: () => {},
    });
    bridges.push(b);
    await b.start();

    await waitFor(() => checks >= 10);

    expect(b.role()).toBe('follower');
    expect(text(await b.callTool('ping', {}))).toBe('a:ping');
  });

  it('elects on the first tool call when start was never called', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const a = makeBridge(dir, 'a', started);

    expect(a.role()).toBe('none');
    expect(text(await a.callTool('ping', {}))).toBe('a:ping');
    expect(started).toEqual(['a']);
  });

  it('names the lock holder when it does not serve other bridges', async () => {
    const dir = tmpDir();
    const lock = acquireInstanceLock(58763, 58764, dir);
    const bridge = new Bridge({
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => ({ callTool: async () => ok('x'), stop: () => {} }),
      readToken: () => null,
      retryMs: 20,
      readyWaitMs: 50,
      log: () => {},
    });
    bridges.push(bridge);
    try {
      const resp = await bridge.callTool('ping', {});
      expect(resp.isError).toBe(true);
      expect(text(resp)).toBe(unreachableOwnerMessage(process.pid));
    } finally {
      lock.release();
    }
  });

  it('surfaces a lock error instead of a bare retry hint', async () => {
    const logs: string[] = [];
    const bridge = new Bridge({
      ipcPath: ipcPath(tmpDir()),
      acquireLock: () => {
        throw new Error('EACCES: permission denied');
      },
      startLeader: () => ({ callTool: async () => ok('x'), stop: () => {} }),
      readToken: () => null,
      retryMs: 10,
      readyWaitMs: 100,
      log: (m) => logs.push(m),
    });
    bridges.push(bridge);

    const resp = await bridge.callTool('ping', {});

    expect(text(resp)).toBe(`${NO_OWNER_MESSAGE} Last error: EACCES: permission denied`);
    expect(logs.filter((m) => m.includes('cannot take the bridge lock'))).toHaveLength(1);
  });

  it('forgets callers that timed out waiting for an owner', async () => {
    const bridge = new Bridge({
      ipcPath: ipcPath(tmpDir()),
      acquireLock: () => {
        throw new Error('EACCES');
      },
      startLeader: () => ({ callTool: async () => ok('x'), stop: () => {} }),
      readToken: () => null,
      retryMs: 10,
      readyWaitMs: 20,
      log: () => {},
    });
    bridges.push(bridge);

    await bridge.callTool('ping', {});
    await bridge.callTool('ping', {});

    expect(bridge.pendingWaiters()).toBe(0);
  });
});
