import { afterEach, beforeEach, expect, it, jest } from '@jest/globals';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import { createServer, type ServerResponse } from 'node:http';
import { once } from 'node:events';
import { join, resolve } from 'node:path';
import type { AddressInfo } from 'node:net';
import { createMcpServer } from '../src/create-server.js';
import { immichSearch } from '../src/immich.js';
import type { ToolCaller } from '../src/broker.js';

const catalog_id = 'a'.repeat(64);
const key = 'synthetic-key-for-tests';
const local_root = resolve('synthetic-library');
const request = { catalog_id, query: 'birds in flight', allow_remote: true };
const asset = (n: number, originalPath?: string) => ({
  id: '00000000-0000-4000-8000-' + String(n).padStart(12, '0'), originalPath,
});
const requests: object[] = [];
let origin: string;
let respond: (response: ServerResponse) => void;
const mock = createServer((req, res) => {
  let payload = '';
  req.setEncoding('utf8');
  req.on('data', chunk => { payload += chunk; });
  req.on('end', () => {
    requests.push({ method: req.method, url: req.url, key: req.headers['x-api-key'], body: JSON.parse(payload) as object });
    respond(res);
  });
});

function configuration(extra = {}) {
  return JSON.stringify({ origin, api_key: key, catalog_id, immich_root: '/library', local_root, ...extra });
}

beforeEach(async () => {
  requests.length = 0;
  respond = res => res.end(JSON.stringify({ assets: { items: [] } }));
  mock.listen(0, '127.0.0.1');
  await once(mock, 'listening');
  origin = 'http://127.0.0.1:' + (mock.address() as AddressInfo).port;
});

afterEach(async () => {
  mock.closeAllConnections();
  await new Promise<void>(done => mock.close(() => done()));
});

it('keeps queries and credentials out of the bridge and catalog data off the network in read-only mode', async () => {
  respond = res => res.end(JSON.stringify({ assets: requests.length === 1 ? {
    items: [asset(1, '/library/sub/a.jpg'), asset(2, '/library-other/a.jpg'), asset(3, '/library/../a.jpg')],
    nextPage: '2',
  } : {
    items: [{ ...asset(4, '/library/offline.jpg'), isOffline: true }, asset(5), asset(6, '/library/a.jpg'),
      asset(7, '/library/sub\\..\\private.jpg'), asset(8, '/library//a.jpg')],
    nextPage: null,
  } }));
  const rows = [
    { status: 'ambiguous', candidate_ids: [4, 8], original: 'online' },
    { status: 'matched', photo_id: 3, original: 'offline' },
    { status: 'missing' },
  ];
  const dispatch = jest.fn(async (_name: string, params: unknown) =>
    ({ id: 'mock', result: { catalog_id, rows: (params as { paths: string[] }).paths.length ? rows : [] } }));
  const saved = process.env.LIGHTROOM_MCP_IMMICH;
  process.env.LIGHTROOM_MCP_IMMICH = configuration();
  const server = createMcpServer({ dispatcher: { call: dispatch }, isReady: () => true },
    { readOnly: true, toolsets: ['analysis'] });
  if (saved === undefined) delete process.env.LIGHTROOM_MCP_IMMICH;
  else process.env.LIGHTROOM_MCP_IMMICH = saved;
  const client = new Client({ name: 'immich-test', version: '1' });
  const [a, b] = InMemoryTransport.createLinkedPair();
  try {
    await Promise.all([client.connect(a), server.connect(b)]);
    const result = await client.callTool({ name: 'search_immich', arguments: request });
    expect(result.structuredContent).toEqual({
      catalog_id, truncated: false, approval_required: true,
      rows: [rows[0], { status: 'out_of_scope' }, { status: 'out_of_scope' }, rows[1], { status: 'no_original_path' },
        rows[2], { status: 'out_of_scope' }, { status: 'out_of_scope' }]
        .map((row, i) => ({ asset_id: asset(i + 1).id, immich_offline: i === 3, ...row })),
    });
    expect(dispatch.mock.calls.map(([name, params]) => [name, params])).toEqual([
      ['search_immich', { catalog_id, paths: [] }],
      ['search_immich', { catalog_id, paths: ['sub/a.jpg', 'offline.jpg', 'a.jpg'].map(p => join(local_root, p)) }],
    ]);
    expect(requests).toEqual([{}, { page: 2 }].map(position => ({
      method: 'POST', url: '/api/search/smart', key,
      body: { query: request.query, size: 25, withExif: false, ...position },
    })));
    expect(JSON.stringify(result)).not.toContain(key);
  } finally {
    await Promise.all([client.close(), server.close()]);
  }
});

const empty: ToolCaller = async () => ({ content: [{ type: 'text', text: JSON.stringify({ catalog_id, rows: [] }) }] });

it.each(['NFC', 'NFD'] as const)('matches a %s folder across Unicode forms without matching a sibling', async form => {
  const root = '/external/Zdjęcia';
  const remote = root.normalize(form === 'NFC' ? 'NFD' : 'NFC');
  respond = res => res.end(JSON.stringify({ assets: {
    items: [asset(1, remote + '/a.jpg'), asset(2, remote + '-other/a.jpg')],
  } }));
  const call = jest.fn<ToolCaller>().mockImplementationOnce(empty).mockResolvedValue({
    content: [{ type: 'text', text: JSON.stringify({ catalog_id, rows: [{ status: 'matched', photo_id: 7 }] }) }],
  });
  const result = await immichSearch(call, configuration({ immich_root: root.normalize(form) }))('search_immich', request);
  expect(call.mock.calls[1][1]).toEqual({ catalog_id, paths: [join(local_root, 'a.jpg')] });
  expect(JSON.parse(result.content[0].text)).toMatchObject({
    rows: [{ status: 'matched', photo_id: 7 }, { status: 'out_of_scope' }],
  });
});

it('rejects a catalog switch during remote search', async () => {
  const call = jest.fn<ToolCaller>().mockImplementationOnce(empty).mockResolvedValue({
    content: [{ type: 'text', text: JSON.stringify({ catalog_id: 'b'.repeat(64), rows: [] }) }],
  });
  const result = await immichSearch(call, configuration())('search_immich', request);
  expect(result.isError).toBe(true);
  expect(requests).toHaveLength(1);
});

it('keeps catalog search local with Immich configured', async () => {
  const call = jest.fn<ToolCaller>().mockImplementation(empty);
  const saved = process.env.LIGHTROOM_MCP_IMMICH;
  process.env.LIGHTROOM_MCP_IMMICH = configuration();
  const server = createMcpServer({ callTool: call }, { toolsets: ['analysis'] });
  if (saved === undefined) delete process.env.LIGHTROOM_MCP_IMMICH;
  else process.env.LIGHTROOM_MCP_IMMICH = saved;
  const client = new Client({ name: 'local-test', version: '1' });
  const [a, b] = InMemoryTransport.createLinkedPair();
  try {
    await Promise.all([client.connect(a), server.connect(b)]);
    await client.callTool({ name: 'search_photos', arguments: { limit: 1 } });
    expect(call.mock.calls.at(-1)?.slice(0, 2)).toEqual(['search_photos', { limit: 1 }]);
    expect(requests).toHaveLength(0);
  } finally {
    await Promise.all([client.close(), server.close()]);
  }
});

it('honors cursors and reports truncation without forwarding an arbitrary next URL', async () => {
  respond = res => res.end(JSON.stringify({ assets: {
    items: [asset(requests.length)], nextCursor: 'opaque-' + requests.length,
  } }));
  const result = await immichSearch(empty, configuration())('search_immich', { ...request, limit: 2 });
  expect(requests).toHaveLength(2);
  expect(requests[1]).toMatchObject({ body: { cursor: 'opaque-1' } });
  expect(JSON.parse(result.content[0].text)).toMatchObject({ truncated: true });
});

it('requires valid private configuration, matching catalog and consent before any request', async () => {
  const call = jest.fn<ToolCaller>();
  for (const raw of ['', key, configuration({ origin: 'http://example.invalid' }), configuration({ api_key: '' }),
    configuration({ origin: origin + '/other' }), configuration({ catalog_id: 'b'.repeat(64) }),
    configuration({ immich_root: '/' }), configuration({ local_root: '../relative' })]) {
    const reply = await immichSearch(call, raw)('search_immich', request);
    expect(reply.isError).toBe(true);
    expect(JSON.stringify(reply)).not.toContain(key);
  }
  for (const args of [{ allow_remote: false }, { query: ' ' }, { origin }, { api_key: key }, { limit: 101 }]) {
    expect((await immichSearch(call, configuration())('search_immich', { ...request, ...args })).isError).toBe(true);
  }
  expect(call).not.toHaveBeenCalled();
  call.mockResolvedValue({ isError: true, content: [{ type: 'text', text: key }] });
  const reply = await immichSearch(call, configuration())('search_immich', request);
  expect(reply.isError).toBe(true);
  expect(JSON.stringify(reply)).not.toContain(key);
  expect(requests).toHaveLength(0);
});

it.each([401, 403, 307, 500, 200])('redacts remote errors and refuses redirects (%i)', async status => {
  respond = res => {
    res.writeHead(status, { location: origin + '/trap' });
    res.end(key);
  };
  const reply = await immichSearch(empty, configuration())('search_immich', request);
  expect(requests).toHaveLength(1);
  expect(reply.isError).toBe(true);
  if (status === 401 || status === 403) expect(reply.content[0].text).toContain('authentication');
  expect(JSON.stringify(reply)).not.toContain(key);
});

it.each([
  { items: [], nextPage: 'https://other.invalid' },
  { items: [{ id: key }] },
  { items: [], extra: 'x'.repeat(2 * 1024 * 1024) },
])('rejects invalid or oversized pages without further requests (case %#)', async assets => {
  respond = res => res.end(JSON.stringify({ assets }));
  const reply = await immichSearch(empty, configuration())('search_immich', request);
  expect(reply.isError).toBe(true);
  expect(JSON.stringify(reply)).not.toContain(key);
  expect(requests).toHaveLength(1);
});

it('times out a stalled response body and honors cancellation', async () => {
  respond = res => { res.write('{'); };
  const run = immichSearch(empty, configuration(), 150);
  expect((await run('search_immich', request)).content[0].text).toContain('timed out');
  const reply = await run('search_immich', request, { signal: AbortSignal.abort() });
  expect(reply.content[0].text).toContain('cancelled');
  expect(requests).toHaveLength(1);
});
