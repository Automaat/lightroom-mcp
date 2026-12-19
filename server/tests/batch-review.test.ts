import { afterEach, describe, expect, it } from '@jest/globals';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import { createMcpServer } from '../src/create-server.js';

const name = 'preview_batch';
const uri = 'ui://lightroom/batch-review-v1.html';
const request = { items: [{ photo_id: 17, settings: { Exposure2012: 1 } }] };
const proposal = {
  action: 'set_develop_settings', catalog_id: 'catalog', pre_edit_snapshot: true, revision: 'batch-revision',
  changes: [{ photo_id: 17, uuid: 'first', revision: 'rev', settings: { Exposure2012: { before: 0, requested: 1 } } }],
  excluded: [{ photo_id: 42, reason: 'missing' }], warnings: ['Check History'],
};
const close: Array<() => Promise<void>> = [];
afterEach(async () => { await Promise.all(close.splice(0).map(fn => fn())); });

async function connect(apps = false, readOnly = false, develop = true) {
  const calls: unknown[] = [];
  const server = createMcpServer({
    isReady: () => true,
    dispatcher: { call: async (action, params) => {
      calls.push({ action, params });
      return { id: '1', result: action === name ? proposal : { success: true, applied: 1 } };
    } },
  }, { toolsets: develop ? ['develop'] : [], readOnly, allowedCatalogs: null });
  const client = new Client({ name: 'review', version: '1' }, {
    capabilities: apps ? { extensions: { 'io.modelcontextprotocol/ui': { mimeTypes: ['text/html;profile=mcp-app'] } } } : {},
  });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([client.connect(a), server.connect(b)]);
  close.push(() => client.close(), () => server.close());
  const preview = () => client.callTool({ name, arguments: request });
  const act = (args: object, decision = 'approve') =>
    client.callTool({ name: 'approve_batch', arguments: { decision, ...args } });
  return { calls, client, preview, act };
}

describe('batch review', () => {
  it.each([true, false])('uses the same proposal for text and Apps, consumes only once (apps=%p)', async apps => {
    const { client, calls, preview, act } = await connect(apps);
    const result = await preview();
    const args = result.structuredContent as { proposal: typeof proposal; proposal_id: string };
    expect(args.proposal).toEqual(proposal);
    expect(result.content).toEqual([{ type: 'text', text: JSON.stringify(args) }]);
    const tool = (await client.listTools()).tools.find(t => t.name === name);
    expect(tool?._meta).toEqual(apps ? { ui: { resourceUri: uri } } : undefined);
    expect((await client.listResources()).resources.some(r => r.uri === uri)).toBe(apps);
    if (!apps) await expect(client.readResource({ uri })).rejects.toThrow();
    const other = await connect();
    expect((await other.act(args)).isError).toBe(true);
    for (const change of [{ catalog_id: 'other' }, { changes: [] }, { pre_edit_snapshot: false },
      { changes: [{ ...proposal.changes[0], photo_id: 18 }] },
      { changes: [{ ...proposal.changes[0], settings: { Exposure2012: { before: 0, requested: 2 } } }] },
      { warnings: [] }, { excluded: [] }]) {
      expect((await act({ ...args, proposal: { ...proposal, ...change } })).isError).toBe(true);
    }
    expect((await act({ ...args, items: [] })).isError).toBe(true);
    const results = await Promise.all([act(args), act(args)]);
    expect(results.filter(r => r.isError)).toHaveLength(1);
    expect(calls).toEqual([{ action: name, params: request }, {
      action: 'approve_batch', params: {
        proposal_id: args.proposal_id, decision: 'approve', operation_id: expect.any(String),
        proposal: { request, revision: proposal.revision },
      },
    }]);
  });

  it('discards without dispatch and refuses replay', async () => {
    const { calls, preview, act } = await connect();
    const args = (await preview()).structuredContent as object;
    expect(await act(args, 'cancel')).toMatchObject({ structuredContent: { cancelled: true, applied: 0 } });
    expect((await act(args)).isError).toBe(true);
    expect(calls).toHaveLength(1);
  });

  it('keeps preview access in read-only mode without issuing a capability', async () => {
    const { calls, preview, act, client } = await connect(true, true);
    expect((await client.listTools()).tools.some(t => t.name === 'approve_batch')).toBe(false);
    const result = await preview();
    expect(result.structuredContent).toEqual({ proposal });
    expect(result._meta).toEqual({ canApprove: false });
    expect((await act({ proposal, proposal_id: 'a'.repeat(32) })).isError).toBe(true);
    expect(calls).toHaveLength(1);
    const disabled = await connect(true, false, false);
    await expect(disabled.client.readResource({ uri })).rejects.toThrow();
    expect((await disabled.preview()).isError).toBe(true);
  });

  it('validates explicit targets and effective settings before preview', async () => {
    const { client, calls } = await connect();
    for (const args of [{}, { ...request, dry_run: false }, { ...request, ai_photo_ids: [1] },
      { ai_photo_ids: [1, 1] }, { items: [{ photo_id: 1, settings: { MaskGroupBasedCorrections: [] } }] },
      { items: [{ photo_id: '/file', settings: { Exposure2012: 1 } }] }]) {
      expect((await client.callTool({ name, arguments: args })).isError).toBe(true);
    }
    expect(calls).toHaveLength(0);
  });
});
