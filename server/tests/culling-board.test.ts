import { describe, expect, it } from '@jest/globals';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import jpeg from 'jpeg-js';
import { createMcpServer } from '../src/create-server.js';

const mimeType = 'text/html;profile=mcp-app';
const uri = 'ui://lightroom/culling-board-v1.html';
const name = 'get_culling_board';
const photo_ids = ['/first.nef', 2, 33, 44, 55];
const pixels = Buffer.alloc(16 * 16 * 4, 150);
const image = { mime_type: 'image/jpeg', data: jpeg.encode({ data: pixels, width: 16, height: 16 }).data.toString('base64') };
const previews = [
  { requested_id: photo_ids[0], photo_id: 91, flag_revision: 'a', pickStatus: -1, suggested_keeper: true, image },
  { requested_id: 2, photo_id: 2, error: 'missing' },
  { requested_id: 33, photo_id: 33, flag_revision: 'b', pickStatus: 0, image },
  { requested_id: 44, photo_id: 44, flag_revision: 'c', pickStatus: 1, image },
];

async function board(types?: string[], readOnly = false) {
  const calls: string[] = [];
  const server = createMcpServer({
    isReady: () => true,
    dispatcher: { call: async action => {
      calls.push(action);
      return { id: '1', result: { previews, complete: false, remaining_ids: [55] } };
    } },
  }, { readOnly, allowedCatalogs: null });
  const client = new Client({ name: 'board-test', version: '1' }, {
    capabilities: types ? { extensions: { 'io.modelcontextprotocol/ui': { mimeTypes: types } } } : {},
  });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([client.connect(a), server.connect(b)]);
  try {
    const tool = (await client.listTools()).tools.find(t => t.name === name);
    const resources = (await client.listResources()).resources.filter(r => r.uri.startsWith('ui:'));
    const result = await client.callTool({ name, arguments: { photo_ids, suggested_keeper_ids: [91, 55] } });
    if (readOnly) {
      expect(await client.callTool({ name: 'set_rating_and_flag', arguments: { photo_ids: [91], flag: 'pick' } }))
        .toMatchObject({ isError: true });
    }
    expect(calls).toEqual([name]);
    if (!types?.includes(mimeType)) {
      expect(resources).toEqual([]);
      expect(tool?._meta).toBeUndefined();
      await expect(client.readResource({ uri })).rejects.toThrow();
      return { result, html: '' };
    }
    expect(tool?._meta).toEqual({ ui: { resourceUri: uri } });
    expect(resources).toMatchObject([{ uri, mimeType }]);
    await expect(client.readResource({ uri: uri + '?x' })).rejects.toThrow();
    const [resource] = (await client.readResource({ uri })).contents;
    expect(resource).toMatchObject({ mimeType, _meta: { ui: { csp: { connectDomains: [], resourceDomains: [] } } } });
    if (!('text' in resource)) throw new Error('Expected HTML');
    return { result, html: resource.text };
  } finally {
    await Promise.all([client.close(), server.close()]);
  }
}

describe('culling board', () => {
  it.each([undefined, ['text/html']])('falls back to indexed text and one contact sheet without Apps (%p)', async types => {
    const { result } = await board(types);
    expect(result).toMatchObject({
      structuredContent: { remaining_ids: [55], tiles: [
        { tile: 1, requested_id: '/first.nef', photo_id: 91, suggested_keeper: true },
        { tile: 2, error: 'missing' }, { tile: 3, photo_id: 33 }, { tile: 4, photo_id: 44 },
        { tile: 5, error: 'No matching preview returned' },
      ] },
      content: [{ type: 'text' }, { type: 'image', mimeType: 'image/jpeg' }],
    });
  });

  it.each([true, false])('discovers the UI and conveys the caller write policy (readOnly=%p)', async readOnly => {
    const { html, result } = await board([mimeType], readOnly);
    expect(html).toContain("default-src 'none'");
    expect(html).not.toContain('/first.nef');
    expect(result).toMatchObject({ _meta: { canFlag: !readOnly } });
  });
});
