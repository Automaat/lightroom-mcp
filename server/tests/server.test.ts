import { describe, it, expect, afterEach, jest } from '@jest/globals';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import jpeg from 'jpeg-js';
import { createMcpServer } from '../src/create-server.js';
import { parseToolsets } from '../src/toolsets.js';
import { TOOL_CONTRACTS } from '../src/tool-contracts.js';
import { publishedInputSchema } from '../src/list-tools-handler.js';
import { Dispatcher, type CallOptions, type PluginResponse } from '../src/dispatcher.js';
import type { ToolCaller } from '../src/broker.js';
import type { ToolResponse } from '../src/tool-handler.js';
import { parseAllowedCatalogs } from '../src/catalog-guard.js';
import path from 'node:path';

const TOOL_CLASSES: Record<string, 'read-only' | 'additive' | 'destructive'> = {
  update_visual_index: 'destructive',
  suggest_photo_metadata: 'read-only',
  apply_photo_suggestions: 'destructive',
  search_immich: 'read-only',
  search_visual_index: 'read-only',
  suggest_corrections: 'read-only',
  search_photos: 'read-only',
  get_selected_photos: 'read-only',
  resolve_photo_uuids: 'read-only',
  get_photo_metadata: 'read-only',
  summarize_develop_settings: 'read-only',
  get_photo_preview: 'read-only',
  get_photo_previews: 'read-only',
  get_culling_board: 'read-only',
  get_photo_stats: 'read-only',
  find_duplicate_groups: 'read-only',
  set_gps: 'destructive',
  set_location: 'destructive',
  set_metadata: 'destructive',
  sync_xmp_metadata: 'destructive',
  list_metadata_presets: 'read-only',
  apply_metadata_preset: 'destructive',
  set_ai_metadata: 'destructive',
  get_ai_metadata: 'read-only',
  get_catalog_info: 'read-only',
  get_operation_status: 'read-only',
  list_folders: 'read-only',
  get_folder_photos: 'read-only',
  resolve_photo_ids: 'read-only',
  list_collections: 'read-only',
  get_publish_status: 'read-only',
  preview_favorites: 'read-only',
  create_favorites_collection: 'additive',
  audit_catalog: 'read-only',
  create_collection: 'additive',
  create_smart_collection: 'additive',
  get_smart_collection_rules: 'read-only',
  set_smart_collection_rules: 'destructive',
  rename_collection: 'destructive',
  move_collection: 'destructive',
  add_to_collection: 'additive',
  get_collection_photos: 'read-only',
  remove_from_collection: 'destructive',
  delete_collection: 'destructive',
  delete_collection_set: 'destructive',
  set_keywords: 'destructive',
  remove_keyword_subtree: 'destructive',
  list_keywords: 'read-only',
  rename_keyword: 'destructive',
  set_keyword_synonyms: 'destructive',
  set_rating_and_flag: 'destructive',
  undo_last_step: 'destructive',
  remove_photos_from_catalog: 'destructive',
  build_smart_previews: 'additive',
  remove_smart_previews: 'destructive',
  rotate_photos: 'destructive',
  set_color_label: 'destructive',
  import_photos: 'additive',
  export_photos: 'destructive',
  export_photo_metadata: 'destructive',
  list_export_presets: 'read-only',
  list_develop_presets: 'read-only',
  get_develop_preset: 'read-only',
  compare_develop_presets: 'read-only',
  create_develop_preset: 'additive',
  export_develop_preset: 'additive',
  export_develop_settings: 'destructive',
  apply_develop_preset: 'destructive',
  copy_develop_settings: 'destructive',
  resume_operation: 'destructive',
  match_photo_style: 'destructive',
  compare_edits: 'destructive',
  preview_batch: 'read-only',
  approve_batch: 'destructive',
  set_develop_settings: 'destructive',
  get_point_colors: 'read-only',
  edit_point_colors: 'destructive',
  get_lens_blur: 'read-only',
  set_lens_blur: 'destructive',
  get_develop_range: 'read-only',
  set_process_version: 'destructive',
  set_upright_guides: 'destructive',
  set_crop: 'destructive',
  list_develop_snapshots: 'read-only',
  create_develop_snapshot: 'destructive',
  create_virtual_copies: 'additive',
  apply_develop_snapshot: 'destructive',
  delete_develop_snapshot: 'destructive',
  reset_develop_adjustments: 'destructive',
  update_ai_settings: 'destructive',
  apply_denoise: 'destructive',
  apply_auto_adjustments: 'destructive',
  list_masks: 'read-only',
  list_spots: 'read-only',
  update_spot: 'destructive',
  delete_spot: 'destructive',
  create_gradient_mask: 'destructive',
  update_gradient_mask: 'destructive',
  create_brush_mask: 'additive',
  add_brush_strokes: 'destructive',
  create_range_mask: 'destructive',
  delete_masks: 'destructive',
  set_mask_adjustments: 'destructive',
  get_mask: 'read-only',
  set_mask_visibility: 'destructive',
  invert_mask: 'destructive',
  create_mask: 'additive',
  create_mask_batch: 'additive',
  set_mask_curves: 'destructive',
  edit_mask_point_colors: 'destructive',
  combine_mask: 'destructive',
};

interface ToolResult {
  content: Array<{ type: string; text: string }>;
  isError?: boolean;
}

function asToolResult(r: unknown): ToolResult {
  return r as ToolResult;
}

type CallFn = (action: string, params: unknown, timeout?: number, options?: CallOptions) => Promise<PluginResponse>;

interface Pair {
  server: ReturnType<typeof createMcpServer>;
  client: Client;
}

describe('unknown tools', () => {
  it.each(['set_selection', 'cancel', 'ping', 'not_a_tool'])('refuses %s before dispatch', async (name) => {
    const call = jest.fn<CallFn>();
    const pair = await connect({ readOnly: false, call });
    const result = asToolResult(await pair.client.callTool({ name, arguments: {} }));
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toContain('Unknown tool');
    expect(call).not.toHaveBeenCalled();
    await pair.client.close();
    await pair.server.close();
  });
});

describe('read-only mode', () => {
  let pair: Pair | undefined;
  afterEach(async () => {
    await pair?.client.close();
    await pair?.server.close();
    pair = undefined;
  });

  it('classifies every contract explicitly with the audited read-only annotation', () => {
    expect(Object.keys(TOOL_CLASSES).sort()).toEqual(TOOL_CONTRACTS.map((tool) => tool.name).sort());
    for (const tool of TOOL_CONTRACTS) {
      expect(typeof tool.annotations.readOnlyHint).toBe('boolean');
      expect(tool.annotations.readOnlyHint).toBe(TOOL_CLASSES[tool.name] === 'read-only');
    }
  });

  it.each([undefined, 'core', 'develop', 'masks', 'all'])('lists exactly enabled read tools for %p', async (toolsets) => {
    pair = await connect({ toolsets, readOnly: true });
    const listed = await pair.client.listTools();
    const enabled = new Set(parseToolsets(toolsets));
    expect(listed.tools.map((tool) => tool.name)).toEqual(TOOL_CONTRACTS
      .filter((tool) => enabled.has(tool.toolset) && TOOL_CLASSES[tool.name] === 'read-only')
      .map((tool) => tool.name));
  });

  it('rejects every write, hidden read, unknown and test-only call before dispatch', async () => {
    const call = jest.fn<CallFn>();
    pair = await connect({ readOnly: true, call });
    const names = TOOL_CONTRACTS.filter((tool) => !tool.annotations.readOnlyHint || tool.toolset !== 'core')
      .map((tool) => tool.name);
    for (const name of [...names, 'set_rating', 'set_selection', 'not_a_tool']) {
      const result = asToolResult(await pair.client.callTool({ name, arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toContain('LIGHTROOM_MCP_READ_ONLY');
    }
    expect(call).not.toHaveBeenCalled();
  });

  it('refuses preview save_to, which writes files, before dispatch', async () => {
    const call = jest.fn<CallFn>();
    pair = await connect({ readOnly: true, call });
    for (const [name, args] of [['get_photo_preview', { photo_id: 1, save_to: '/tmp/x' }],
      ['get_photo_previews', { photo_ids: [1], save_to: '/tmp/x' }]] as const) {
      const result = asToolResult(await pair.client.callTool({ name, arguments: args }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toContain('save_to writes files');
    }
    const render = asToolResult(await pair.client.callTool({ name: 'get_photo_preview', arguments: { photo_id: 1, render: 'export' } }));
    expect(render.isError).toBe(true);
    expect(render.content[0].text).toContain("photo's History");
    expect(call).not.toHaveBeenCalled();
  });

  it('enforces before the broker follower call and fixes the list at startup', async () => {
    const callTool = jest.fn<ToolCaller>().mockResolvedValue({ content: [{ type: 'text', text: 'forwarded' }] });
    const options = { readOnly: true, toolsets: parseToolsets('all') };
    const server = createMcpServer({ callTool }, options);
    const client = new Client({ name: 'follower-test', version: '1.0.0' });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    pair = { server, client };
    await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
    const before = await client.listTools();
    options.readOnly = false;
    const blocked = asToolResult(await client.callTool({ name: 'set_rating_and_flag', arguments: { photo_ids: [914], rating: 3 } }));
    expect(blocked.isError).toBe(true);
    expect(callTool).not.toHaveBeenCalled();
    const read = asToolResult(await client.callTool({ name: 'list_collections', arguments: {} }));
    expect(read.content[0].text).toBe('forwarded');
    expect(callTool).toHaveBeenCalledTimes(1);
    expect(await client.listTools()).toEqual(before);
  });

  it.each([undefined, 'all'])('preserves listing bytes and write dispatch when off for %p', async (toolsets) => {
    const call = jest.fn<CallFn>().mockResolvedValue({ id: 'x', result: { success: true } });
    pair = await connect({ toolsets, readOnly: false, call });
    const listed = await pair.client.listTools();
    const enabled = new Set(parseToolsets(toolsets));
    const { listToolsHandler } = await import('../src/list-tools-handler.js');
    expect(listed).toEqual(listToolsHandler(enabled));
    await pair.client.callTool({ name: 'set_rating_and_flag', arguments: { photo_ids: [914], rating: 3 } });
    expect(call).toHaveBeenCalledTimes(1);
    await pair.client.close();
    await pair.server.close();
    pair = await connect({ toolsets });
    expect(JSON.stringify(await pair.client.listTools())).toBe(JSON.stringify(listed));
  });
});

async function connect(opts: { ready?: boolean; call?: CallFn; toolsets?: string; readOnly?: boolean; protocolVersion?: string; receiptSecret?: string } = {}): Promise<Pair> {
  const server = createMcpServer({
    isReady: () => opts.ready ?? true,
    dispatcher: {
      call: opts.call ?? (async () => ({ id: 'x', result: null })),
    },
  }, { toolsets: parseToolsets(opts.toolsets), readOnly: opts.readOnly ?? false, receiptSecret: opts.receiptSecret });
  const client = new Client({ name: 'test-client', version: '1.0.0' }, {
    supportedProtocolVersions: opts.protocolVersion ? [opts.protocolVersion] : undefined,
  });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
  return { server, client };
}

describe('createMcpServer', () => {
  let pair: Pair | null = null;

  it('keeps checked Develop arguments out of legacy writes and scopes the operation receipt', async () => {
    const wire: Record<string, unknown>[] = [];
    pair = await connect({ toolsets: 'develop', call: async (_name, args) => {
      wire.push(args as Record<string, unknown>);
      return { id: '1', result: {} };
    } });
    const name = 'set_develop_settings';
    const item = { photo_id: 1, settings: { Exposure2012: 1 } };
    const operation_id = 'e'.repeat(32);
    const batch = { items: [{ ...item, expected_revision: 'f'.repeat(64) }] };
    for (const args of [item, { ...item, dry_run: true }, { ...batch, operation_id },
      { ...item, pre_edit_snapshot: true }, { ...item, verify: true }]) {
      expect((await pair.client.callTool({ name, arguments: args })).isError).toBeFalsy();
    }
    await pair.client.callTool({ name: 'get_operation_status', arguments: { operation_id } });
    expect(wire[0]).toEqual(item);
    for (const args of wire.slice(1, 5)) {
      expect(Object.keys(args).sort()).toEqual(['checked', 'operation_id']);
      expect(args.operation_id).toMatch(/^[a-f0-9]{32}$/);
    }
    expect(wire[1].checked).toEqual({ ...item, dry_run: true });
    expect(wire[2].checked).toEqual(batch);
    expect(wire[2].operation_id).not.toEqual(operation_id);
    expect(wire[5].operation_id).toEqual(wire[2].operation_id);
  });

  it('binds receipts to the initiating client across restarts and uses a distinct wire action', async () => {
    const identity = { catalog_id: 'c'.repeat(64), idempotency_key: 'd'.repeat(64) };
    const wire: Record<string, unknown>[] = [];
    for (const [index, secret] of ['a', 'a', 'b'].entries()) {
      pair = await connect({ toolsets: 'develop', receiptSecret: secret.repeat(64), call: async (name, args) => {
        expect(name).toBe('resume_operation');
        wire.push(args as Record<string, unknown>);
        return { id: '1', result: { complete: true } };
      } });
      const request = index === 0
        ? { name: 'copy_develop_settings', arguments: { ...identity, source_id: 1, target_ids: [2], pre_edit_snapshot: true } }
        : { name: 'resume_operation', arguments: identity };
      expect((await pair.client.callTool(request)).isError).toBeFalsy();
      await pair.client.close();
      await pair.server.close();
      pair = null;
    }
    expect(wire[0]).toMatchObject({ batch_action: 'copy_develop_settings', pre_edit_snapshot: true });
    expect(wire[1]).not.toHaveProperty('batch_action');
    const keys = wire.map((args) => String(args.idempotency_key));
    expect(keys[0]).not.toBe(identity.idempotency_key);
    expect(keys[0]).toBe(keys[1]);
    expect(keys[1]).not.toBe(keys[2]);
    expect(keys[1].slice(0, 32)).toBe(keys[2].slice(0, 32));
    expect(wire[0].operation_id).not.toBe(wire[1].operation_id);
  });

  it('rejects unscoped receipts, invalid combinations and forged resume payloads before dispatch', async () => {
    const call = jest.fn<CallFn>();
    const identity = { catalog_id: 'c'.repeat(64), idempotency_key: 'd'.repeat(64) };
    pair = await connect({ toolsets: 'develop', receiptSecret: '', call });
    expect((await pair.client.callTool({ name: 'resume_operation', arguments: identity })).isError).toBe(true);
    await pair.client.close();
    await pair.server.close();
    pair = await connect({ toolsets: 'develop', receiptSecret: 'b'.repeat(64), call });
    for (const extra of [{ pre_edit_snapshot: true }, { ...identity, dry_run: true }, { idempotency_key: 'x' }]) {
      const reply = await pair.client.callTool({
        name: 'apply_develop_preset', arguments: { photo_ids: [1], preset_uuid: 'test', ...extra },
      });
      expect(reply.isError).toBe(true);
    }
    expect((await pair.client.callTool({
      name: 'resume_operation', arguments: { ...identity, batch_action: 'copy_develop_settings' },
    })).isError).toBe(true);
    expect(call).not.toHaveBeenCalled();
  });

  it('returns static shared instructions to the client on initialize', async () => {
    pair = await connect();
    const instructions = pair.client.getInstructions();
    for (const phrase of [
      'Develop-driving calls run one at a time', 'a second call is rejected',
      'Lightroom Classic 15.6', 'process version 15.4', 'read back', 'roll back',
      'normalized 0 to 1', 'top-left', 'uncropped', 'y increasing down',
      'rotated or mirrored', 'crop does not move the origin',
    ]) expect(instructions).toContain(phrase);
    const second = await connect();
    try {
      expect(second.client.getInstructions()).toBe(instructions);
    } finally {
      await second.client.close();
      await second.server.close();
    }
  });

  it('keeps instructions shared and descriptions within the issue budgets', () => {
    const oldLengths: Record<string, number> = {
      create_range_mask: 4488, create_brush_mask: 2483, create_gradient_mask: 2184,
      create_mask_batch: 1751, combine_mask: 1578, edit_mask_point_colors: 1505,
      set_mask_curves: 1445, set_mask_adjustments: 1367,
      create_mask: 1289, invert_mask: 1201,
      add_brush_strokes: 1052,
    };
    for (const tool of TOOL_CONTRACTS) {
      expect(tool.description).not.toMatch(/Develop-driving|a second call is rejected|One call runs at a time/);
      expect(tool.description.length).toBeLessThan(4096);
    }
    for (const [name, oldLength] of Object.entries(oldLengths)) {
      const tool = TOOL_CONTRACTS.find((entry) => entry.name === name);
      expect(tool).toBeDefined();
      expect(tool?.description.length).toBeLessThanOrEqual(Math.floor(oldLength / 2));
    }
    expect(TOOL_CONTRACTS.reduce((sum, tool) => sum + tool.description.length, 0)).toBeLessThanOrEqual(26500);
  });

  it('keeps load-bearing tool guidance reachable alongside instructions', async () => {
    pair = await connect();
    const instructions = pair.client.getInstructions() ?? '';
    const required: Record<string, string[]> = {
      create_range_mask: ['sRGB', 'copy_sample_from', 'second sample point', 'Lightroom crashes', '0.01', 'different colors'],
      create_mask: ['No sky detected', 'modal alert', 'OK', 'omitted slider', 'AI process is running', 'single-person', '120'],
      create_mask_batch: ['No sky detected', 'not_attempted', 'remaining_ids', '230'],
      invert_mask: ['only one component', 'returned mask_id'],
      combine_mask: ['intersect', 'inverted true', 'No sky detected'],
    };
    for (const [name, phrases] of Object.entries(required)) {
      const tool = TOOL_CONTRACTS.find((entry) => entry.name === name);
      expect(tool).toBeDefined();
      const reachable = `${tool?.description} ${JSON.stringify(tool?.inputSchema)} ${instructions}`;
      for (const phrase of phrases) expect(reachable).toContain(phrase);
    }
    for (const name of ['create_gradient_mask', 'update_gradient_mask', 'create_brush_mask', 'add_brush_strokes', 'create_range_mask']) {
      const tool = TOOL_CONTRACTS.find((entry) => entry.name === name);
      expect(tool?.description).toContain('coordinate rules');
      expect(instructions).toContain('Photo coordinates');
    }
  });

  afterEach(async () => {
    if (pair) {
      await pair.client.close();
      await pair.server.close();
      pair = null;
    }
  });

  describe('toolset selection', () => {
    const coreNames = [
      'search_photos', 'get_selected_photos', 'get_photo_metadata', 'get_photo_preview',
      'get_photo_previews', 'get_culling_board', 'find_duplicate_groups', 'get_photo_stats', 'set_gps',
      'set_location', 'set_metadata', 'sync_xmp_metadata', 'set_ai_metadata', 'get_ai_metadata', 'get_catalog_info', 'get_operation_status', 'list_folders',
      'get_folder_photos', 'resolve_photo_ids', 'list_collections', 'create_collection', 'create_smart_collection',
      'add_to_collection', 'get_collection_photos', 'remove_from_collection', 'delete_collection',
      'delete_collection_set',
      'set_keyword_synonyms',
      'set_keywords', 'remove_keyword_subtree', 'list_keywords', 'rename_keyword', 'undo_last_step',
      'set_rating_and_flag', 'set_color_label', 'remove_photos_from_catalog', 'import_photos',
      'export_photos', 'export_photo_metadata', 'list_export_presets',
    ];

    it.each([undefined, '', '   ', 'core'])('toolset %p lists only approved core tools', async (toolsets) => {
      pair = await connect({ toolsets });
      expect((await pair.client.listTools()).tools.map((tool) => tool.name).sort()).toEqual([...coreNames].sort());
    });

    it.each([
      ['develop', 75, ['core', 'develop']],
      ['masks', 56, ['core', 'masks']],
      ['develop,masks', 91, ['core', 'develop', 'masks']],
      ['all', 111, ['core', 'develop', 'masks', 'analysis', 'workflow', 'delivery']],
    ] as const)('toolset %s preserves contract order and definitions', async (toolsets, count, groups) => {
      const privateContracts = structuredClone(TOOL_CONTRACTS);
      pair = await connect({ toolsets });
      const first = await pair.client.listTools();
      const contracts = TOOL_CONTRACTS.filter((tool) => groups.some((group) => group === tool.toolset));
      expect(first.tools).toHaveLength(count);
      expect(first.tools.map((tool) => tool.name)).toEqual(contracts.map((tool) => tool.name));
      first.tools.forEach((tool, index) => {
        expect(tool.description).toBe(contracts[index].description);
        const schema = structuredClone(publishedInputSchema(contracts[index].inputSchema));
        if (tool.name === 'find_duplicate_groups' && toolsets !== 'all') delete schema.properties?.local_focus;
        expect(tool.inputSchema).toEqual(schema);
      });
      expect(TOOL_CONTRACTS).toEqual(privateContracts);
      expect(JSON.stringify(await pair.client.listTools())).toBe(JSON.stringify(first));
      expect(pair.client.getServerCapabilities()?.tools).not.toHaveProperty('listChanged');
    });

    it('requires analysis for local burst focus even on direct calls', async () => {
      pair = await connect({});
      const result = await pair.client.callTool({ name: 'find_duplicate_groups', arguments: {
        photo_ids: [1, 2], rank_keepers: true, local_focus: { mode: 'eyes', catalog_id: 'a'.repeat(64), allow_processing: true },
      } });
      expect(result.isError).toBe(true);
      expect(result.content).toEqual([{ type: 'text', text: expect.stringContaining('analysis') }]);
    });

    it.each([
      ['set_develop_settings', 'develop'], ['create_virtual_copies', 'develop'],
      ['summarize_develop_settings', 'develop'], ['list_masks', 'masks'],
    ])('toolset default refuses hidden %s before dispatcher', async (name, group) => {
      let called = false;
      pair = await connect({ call: async () => { called = true; return { id: '1', result: null }; } });
      const result = asToolResult(await pair.client.callTool({ name, arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toContain('LIGHTROOM_MCP_TOOLSETS');
      expect(result.content[0].text).toContain(group);
      expect(called).toBe(false);
    });

    it('toolset selection copies options at startup and ignores later env changes', async () => {
      const toolsets: Array<'core' | 'develop' | 'masks'> = ['core'];
      const server = createMcpServer({ callTool: async () => ({ content: [{ type: 'text', text: '{}' }] }) }, { toolsets });
      const client = new Client({ name: 'fixed-toolsets', version: '1.0.0' });
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
      const original = process.env.LIGHTROOM_MCP_TOOLSETS;
      try {
        const first = JSON.stringify(await client.listTools());
        toolsets.push('develop', 'masks');
        process.env.LIGHTROOM_MCP_TOOLSETS = 'all';
        expect(JSON.stringify(await client.listTools())).toBe(first);
        expect((await client.callTool({ name: 'list_masks' })).isError).toBe(true);
      } finally {
        if (original === undefined) delete process.env.LIGHTROOM_MCP_TOOLSETS;
        else process.env.LIGHTROOM_MCP_TOOLSETS = original;
        await client.close();
        await server.close();
      }
    });

    it('toolset gate refuses hidden tools before a forwarding caller', async () => {
      let called = false;
      const server = createMcpServer({ callTool: async () => { called = true; return { content: [{ type: 'text', text: '{}' }] }; } });
      const client = new Client({ name: 'forwarding-toolsets', version: '1.0.0' });
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
      try {
        expect((await client.callTool({ name: 'set_develop_settings' })).isError).toBe(true);
        expect(called).toBe(false);
      } finally {
        await client.close();
        await server.close();
      }
    });
  });

  it('loads only three hot catalog tools upfront over the wire', async () => {
    pair = await connect();
    const { tools } = await pair.client.listTools();
    const hotNames = ['search_photos', 'get_photo_preview', 'set_rating_and_flag'];
    expect(tools.filter((tool) => tool._meta?.['anthropic/alwaysLoad'] === true).map((tool) => tool.name)).toEqual(hotNames);
    for (const tool of tools) {
      if (hotNames.includes(tool.name)) expect(tool._meta).toEqual({ 'anthropic/alwaysLoad': true });
      else expect(tool).not.toHaveProperty('_meta');
    }
  });

  it('keeps tool lists byte-identical across calls and fresh servers', async () => {
    pair = await connect({ toolsets: 'all' });
    const first = await pair.client.listTools();
    const repeated = await pair.client.listTools();
    const second = await connect({ toolsets: 'all' });
    try {
      expect(JSON.stringify(repeated)).toBe(JSON.stringify(first));
      expect(JSON.stringify(await second.client.listTools())).toBe(JSON.stringify(first));
      expect(first.tools.map((tool) => tool.name)).toEqual(TOOL_CONTRACTS.map((tool) => tool.name));
    } finally {
      await second.client.close();
      await second.server.close();
    }
  });


  it('sends progress to the connected client without resolving the tool early', async () => {
    pair = await connect({ call: async (_action, _params, _timeout, options) => {
      options?.onProgress?.({ progress: 1, total: 2, message: 'a.jpg' });
      options?.onProgress?.({ progress: 2, total: 2, message: 'b.jpg' });
      return { id: '1', result: { exported: 2 } };
    } });
    const progress: unknown[] = [];

    const result = asToolResult(await pair.client.callTool({ name: 'export_photos', arguments: {
      photo_ids: ['1', '2'], destination: '/out',
    } }, { onprogress: (value) => progress.push(value) }));

    expect(progress).toEqual([
      { progress: 0, message: expect.stringMatching(/^operation_id=[0-9a-f]{32}$/) },
      { progress: 1, total: 2, message: 'a.jpg' },
      { progress: 2, total: 2, message: 'b.jpg' },
    ]);
    expect(JSON.parse(result.content[0].text)).toEqual({ exported: 2 });
  });

  it('no progressToken leaves the result unchanged and requests no progress', async () => {
    let reporting = true;
    pair = await connect({ call: async (_action, _params, _timeout, options) => {
      reporting = options?.onProgress !== undefined;
      return { id: '1', result: { exported: 2 } };
    } });

    const result = asToolResult(await pair.client.callTool({ name: 'export_photos', arguments: {
      photo_ids: ['1', '2'], destination: '/out',
    } }));

    expect(reporting).toBe(false);
    expect(JSON.parse(result.content[0].text)).toEqual({ exported: 2 });
  });

  it('never counts an operation ID as a Lens Blur setting or suggests recovery before dispatch', async () => {
    const call = jest.fn<CallFn>();
    pair = await connect({ toolsets: 'develop', call });
    for (const args of [{}, { operation_id: 'a'.repeat(32) }, { amount: 500 }]) {
      const reply = asToolResult(await pair.client.callTool({
        name: 'set_lens_blur', arguments: { photo_id: 5, ...args },
      }));
      expect(reply.isError).toBe(true);
      expect(reply.content[0].text).toContain('Invalid arguments');
      expect(reply.content[0].text).not.toContain('get_operation_status');
    }
    expect(call).not.toHaveBeenCalled();
  });

  it('does not suggest a lookup when the plug-in was not connected', async () => {
    pair = await connect({ toolsets: 'develop', ready: false });
    const reply = asToolResult(await pair.client.callTool({
      name: 'set_lens_blur', arguments: { photo_id: 5, amount: 50 },
    }));
    expect(reply.isError).toBe(true);
    expect(reply.content[0].text).not.toContain('get_operation_status');
  });

  it('returns a lookup ID on timeout even without progress and accepts a late result without replay', async () => {
    const sent: { id: string; action: string; params: { operation_id: string } }[] = [];
    const dispatcher = new Dispatcher({
      send: (line) => { sent.push(JSON.parse(line) as typeof sent[number]); return true; },
      getToken: () => 'secret', timeoutMs: 20, isWriteAction: (action) => action === 'apply_develop_preset',
      log: () => {},
    });
    pair = await connect({ toolsets: 'develop', call: dispatcher.call.bind(dispatcher) });
    const result = asToolResult(await pair.client.callTool({
      name: 'apply_develop_preset', arguments: { photo_ids: [5], preset_name: 'AI' },
    }));
    expect(result.content[0].text).toContain('timeout');
    const operation_id = /operation_id=([0-9a-f]{32})/.exec(result.content[0].text)?.[1];
    expect(operation_id).toBeDefined();
    dispatcher.handleResponseLine(JSON.stringify({ id: sent[0].id, result: { applied: 1 } }));
    const lookup = pair.client.callTool({ name: 'get_operation_status', arguments: { operation_id } });
    await new Promise<void>((resolve) => setImmediate(resolve));
    expect(sent.map((r) => r.action)).toEqual(['apply_develop_preset', 'get_operation_status']);
    expect(sent[1].params.operation_id).toEqual(sent[0].params.operation_id);
    dispatcher.handleResponseLine(JSON.stringify({ id: sent[1].id, result: { status: 'completed', result: { applied: 1 } } }));
    expect(JSON.stringify(await lookup)).toContain('completed');
  });

  it('announces an ID before cancellation and recovers both lists after the client drops the reply', async () => {
    let entered: () => void = () => {};
    const started = new Promise<void>((resolve) => { entered = resolve; });
    let cancelled: () => void = () => {};
    const stopped = new Promise<void>((resolve) => { cancelled = resolve; });
    let written: string | undefined;
    const partial = { complete: false, pending_ai_ids: [1], remaining_ids: ['2'] };
    pair = await connect({ toolsets: 'develop', call: async (action, params, _timeout, options) => {
      const key = (params as { operation_id: string }).operation_id;
      if (action === 'get_operation_status') {
        expect(key).toBe(written);
        return { id: '2', result: { status: 'partial', result: partial } };
      }
      written = key;
      entered();
      await new Promise<void>((resolve) => options?.signal?.addEventListener('abort', () => {
        cancelled(); resolve();
      }, { once: true }));
      return { id: '1', result: partial };
    } });
    const controller = new AbortController();
    let operation_id: string | undefined;
    const pending = pair.client.callTool({ name: 'copy_develop_settings', arguments: {
      target_ids: ['1', '2'], source_id: '3',
    } }, { signal: controller.signal, onprogress: ({ message }) => { operation_id = message?.split('=')[1]; } });
    const rejection = expect(pending).rejects.toThrow();

    await started;
    expect(operation_id).toMatch(/^[a-f0-9]{32}$/);
    controller.abort();

    await stopped;
    await rejection;
    const recovered = asToolResult(await pair.client.callTool({ name: 'get_operation_status', arguments: { operation_id } }));
    expect(JSON.parse(recovered.content[0].text)).toEqual({ status: 'partial', result: partial });
  });

  describe('ListTools', () => {
    it('exposes tool annotations and titles for every classified tool', async () => {
      pair = await connect({ toolsets: 'all' });
      const { tools } = await pair.client.listTools();
      expect(tools.map((tool) => tool.name).sort()).toEqual(Object.keys(TOOL_CLASSES).sort());
      for (const tool of tools) {
        const classification = TOOL_CLASSES[tool.name];
        expect({ name: tool.name, title: tool.title }).toEqual({
          name: tool.name,
          title: expect.stringMatching(/\S/),
        });
        expect({ name: tool.name, annotations: tool.annotations }).toEqual({
          name: tool.name,
          annotations: classification === 'read-only'
            ? { readOnlyHint: true, openWorldHint: tool.name === 'search_immich' }
            : { readOnlyHint: false, destructiveHint: classification === 'destructive', openWorldHint: false },
        });
      }
    });

    it('returns all 111 tools', async () => {
      pair = await connect({ toolsets: 'all' });
      const { tools } = await pair.client.listTools();
      expect(tools).toHaveLength(111);
    });

    it('includes search_photos and set_develop_settings', async () => {
      pair = await connect({ toolsets: 'all' });
      const { tools } = await pair.client.listTools();
      const names = tools.map((t) => t.name);
      expect(names).toContain('search_photos');
      expect(names).toContain('set_develop_settings');
    });

    it('each tool has a non-empty description and object inputSchema', async () => {
      pair = await connect();
      const { tools } = await pair.client.listTools();
      for (const tool of tools) {
        expect(tool.description!.length).toBeGreaterThan(0);
        expect(tool.inputSchema.type).toBe('object');
      }
    });
  });

  it('preserves preview image blocks over MCP', async () => {
    pair = await connect({ call: async () => ({
      id: '1',
      result: { photo_id: 914, bytes: 3, image: { mime_type: 'image/jpeg', data: 'QUJD' } },
    }) });

    const result = await pair.client.callTool({ name: 'get_photo_preview', arguments: { photo_id: 914 } });

    expect(result.isError).toBeUndefined();
    expect(result.structuredContent).toEqual({ photo_id: 914, bytes: 3 });
    expect(result.content).toEqual([
      { type: 'text', text: '{"photo_id":914,"bytes":3}' },
      { type: 'image', data: 'QUJD', mimeType: 'image/jpeg' },
    ]);
  });

  it('preserves all batch preview image blocks over MCP', async () => {
    pair = await connect({ call: async () => ({ id: '1', result: {
      complete: true, remaining_ids: [], previews: [1, 2, 3].map(id => ({
        requested_id: id, photo_id: id, image: { mime_type: 'image/jpeg', data: 'QUJD' },
      })),
    } }) });
    const result = await pair.client.callTool({ name: 'get_photo_previews', arguments: { photo_ids: [1, 2, 3] } });
    expect(result.isError).toBeUndefined();
    expect(result.structuredContent).toEqual({
      complete: true, remaining_ids: [],
      previews: [1, 2, 3].map(id => ({ requested_id: id, photo_id: id, image_index: id })),
    });
    expect(result.content).toEqual([
      { type: 'text', text: JSON.stringify({ complete: true, remaining_ids: [],
        previews: [1, 2, 3].map(id => ({ requested_id: id, photo_id: id, image_index: id })) }) },
      ...[1, 2, 3].map(() => ({ type: 'image', data: 'QUJD', mimeType: 'image/jpeg' })),
    ]);
  });

  it('returns a single numbered sheet in read-only mode and keeps the option server-side', async () => {
    const data = jpeg.encode({ width: 8, height: 8, data: Buffer.alloc(8 * 8 * 4, 192) }).data.toString('base64');
    const call = jest.fn<CallFn>().mockResolvedValue({ id: '1', result: {
      complete: false, remaining_ids: [7], previews: [
        { requested_id: 7, photo_id: 7, freshness: 'unknown', image: { mime_type: 'image/jpeg', data } },
        { requested_id: '/missing', error: 'Photo not found' },
      ],
    } });
    pair = await connect({ readOnly: true, call });
    const args = { photo_ids: [7, '/missing', 7], size: 128, contact_sheet: true };
    const result = await pair.client.callTool({ name: 'get_photo_previews', arguments: args });
    expect(call.mock.calls[0][1]).toEqual({ photo_ids: args.photo_ids, size: 128 });
    expect(result.isError).toBeUndefined();
    expect(result.structuredContent).toMatchObject({
      complete: false, remaining_ids: [7], tiles: [
        { tile: 1, requested_id: 7, photo_id: 7, freshness: 'unknown' },
        { tile: 2, requested_id: '/missing', error: 'Photo not found' },
        { tile: 3, requested_id: 7, error: expect.any(String) },
      ],
    });
    expect(result.content).toEqual([
      { type: 'text', text: JSON.stringify(result.structuredContent) },
      { type: 'image', data: expect.any(String), mimeType: 'image/jpeg' },
    ]);
    expect(JSON.stringify(result.structuredContent)).not.toContain(data);
    const refused = await pair.client.callTool({ name: 'get_photo_previews', arguments: { ...args, save_to: '/tmp/x' } });
    expect(refused.isError).toBe(true);
    expect(call).toHaveBeenCalledTimes(1);
  });

  it('indexes only returned images in a partial batch and keeps failures and remaining IDs', async () => {
    const error = { requested_id: 1, error: 'missing photo' };
    const data = 'QUJD'.repeat(100_000);
    pair = await connect({ call: async () => ({ id: '1', result: {
      complete: false, remaining_ids: [3],
      previews: [error, { requested_id: 2, photo_id: 2, image: { mime_type: 'image/jpeg', data } }],
    } }) });
    const result = await pair.client.callTool({ name: 'get_photo_previews', arguments: { photo_ids: [1, 2, 3] } });
    const metadata = {
      complete: false, remaining_ids: [3],
      previews: [error, { requested_id: 2, photo_id: 2, image_index: 1 }],
    };
    expect(result.structuredContent).toEqual(metadata);
    expect(result.content).toEqual([
      { type: 'text', text: JSON.stringify(metadata) },
      { type: 'image', data, mimeType: 'image/jpeg' },
    ]);
    const bytes = (value: unknown) => Buffer.byteLength(JSON.stringify(value));
    expect(bytes(result) - bytes({ content: result.content })).toBe(bytes(metadata) + Buffer.byteLength(',"structuredContent":'));
  });

  it.each(['2025-03-26', '2025-06-18'])('preserves preview compatibility on MCP %s', async protocolVersion => {
    pair = await connect({ protocolVersion, call: async () => ({
      id: '1', result: { photo_id: 1, image: { mime_type: 'image/jpeg', data: 'QUJD' } },
    }) });
    expect(pair.server.getNegotiatedProtocolVersion()).toBe(protocolVersion);
    const result = await pair.client.callTool({ name: 'get_photo_preview', arguments: { photo_id: 1 } });
    expect(result.content).toEqual([
      { type: 'text', text: '{"photo_id":1}' },
      { type: 'image', data: 'QUJD', mimeType: 'image/jpeg' },
    ]);
    if (protocolVersion === '2025-03-26') expect(result).not.toHaveProperty('structuredContent');
    else expect(result.structuredContent).toEqual({ photo_id: 1 });
  });

  it.each([null, 0, 'text', false, [1, 2]] as unknown[])('keeps non-object result %j text-only', async value => {
    pair = await connect({ call: async () => ({ id: '1', result: value }) });
    const result = await pair.client.callTool({ name: 'list_collections' });
    expect(result).not.toHaveProperty('structuredContent');
    expect(result.content).toEqual([{ type: 'text', text: JSON.stringify(value) }]);
  });

  it('serves the bundled skill prompt with its workflow references', async () => {
    pair = await connect({ ready: false });
    expect(pair.client.getServerCapabilities()).toMatchObject({ prompts: {}, tools: {} });
    const { prompts } = await pair.client.listPrompts();
    expect(prompts.map(prompt => prompt.name)).toEqual([
      'raw-photo-lightroom-preset', 'photo-culling', 'catalog-cleanup', 'photo-keywording',
      'client-proofing', 'export-quality-control',
      'wedding-workflow', 'real-estate-editing', 'reference-style-matching',
    ]);
    expect(prompts[0].name).toBe('raw-photo-lightroom-preset');
    const result = await pair.client.getPrompt({ name: prompts[0].name });
    expect(result.messages).toEqual([{
      role: 'user',
      content: { type: 'text', text: expect.stringContaining('Judge color only from RAW files rendered by Lightroom/Camera Raw.') },
    }]);
    expect(result.messages[0].content).toMatchObject({
      text: expect.stringContaining('# RAW-First Lightroom Workflow v2'),
    });
    const curve = '[0, 0, 64, 48, 192, 210, 255, 255]';
    expect(result.messages[0].content).toMatchObject({ text: expect.stringContaining(curve) });
    expect(JSON.stringify(TOOL_CONTRACTS)).not.toContain(curve);
  });

  it('rejects an unknown skill prompt', async () => {
    pair = await connect();
    await expect(pair.client.getPrompt({ name: 'unknown' })).rejects.toThrow('Unknown prompt: unknown');
  });

  describe('CallTool — connection gate', () => {
    it('returns isError when plugin sockets not ready', async () => {
      pair = await connect({ ready: false });
      const result = asToolResult(await pair.client.callTool({ name: 'list_collections', arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toMatch(/not connected/i);
    });

    it('does not call dispatcher when not ready', async () => {
      let called = false;
      pair = await connect({
        ready: false,
        call: async () => { called = true; return { id: '1', result: null }; },
      });
      await pair.client.callTool({ name: 'list_collections', arguments: {} });
      expect(called).toBe(false);
    });
  });

  describe('CallTool — happy path', () => {
    it('forwards tool name and args to dispatcher', async () => {
      let captured: { action: string; params: unknown } | null = null;
      pair = await connect({
        call: async (action, params) => {
          captured = { action, params };
          return { id: '1', result: [] };
        },
      });
      await pair.client.callTool({ name: 'search_photos', arguments: { rating: 5 } });
      expect(captured).toEqual({ action: 'search_photos', params: { rating: 5 } });
    });

    it('returns the same object as structured data and JSON text on success', async () => {
      const data = { count: 2, items: ['a', 'b'] };
      pair = await connect({ call: async () => ({ id: '1', result: data }) });
      const result = asToolResult(await pair.client.callTool({ name: 'get_selected_photos', arguments: {} }));
      expect(result.isError).toBeFalsy();
      expect(result).toHaveProperty('structuredContent', data);
      expect(JSON.parse(result.content[0].text)).toEqual(data);
    });

    it('passes undefined args as empty object to dispatcher', async () => {
      let capturedParams: unknown = 'not-set';
      pair = await connect({
        toolsets: 'all',
        call: async (_action, params) => {
          capturedParams = params;
          return { id: '1', result: null };
        },
      });
      await pair.client.callTool({ name: 'list_develop_presets' });
      expect(capturedParams).toEqual({});
    });
  });

  describe('CallTool — error paths', () => {
    it('returns isError with prefixed message on plugin error response', async () => {
      pair = await connect({ call: async () => ({ id: '1', error: 'No catalog open' }) });
      const result = asToolResult(await pair.client.callTool({ name: 'list_collections', arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result).not.toHaveProperty('structuredContent');
      expect(result.content[0].text).toBe('Error: No catalog open');
    });

    it('returns isError when dispatcher throws timeout', async () => {
      pair = await connect({
        call: async () => { throw new Error('Plugin response timeout (30s)'); },
      });
      const result = asToolResult(await pair.client.callTool({ name: 'search_photos', arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toBe('Plugin response timeout (30s)');
    });

    it('returns isError when dispatcher throws socket-dropped error', async () => {
      pair = await connect({
        call: async () => { throw new Error('Failed to send request to plugin (socket dropped)'); },
      });
      const result = asToolResult(await pair.client.callTool({
        name: 'set_rating_and_flag',
        arguments: { photo_ids: [914], rating: 3 },
      }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toMatch(/socket dropped/);
    });

    it('stringifies non-Error throws', async () => {
      pair = await connect({
        call: async () => { throw 'raw string error'; },
      });
      const result = asToolResult(await pair.client.callTool({ name: 'list_collections', arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toBe('raw string error');
    });
  });
});

describe('LIGHTROOM_MCP_ALLOWED_CATALOGS', () => {
  const guard = parseAllowedCatalogs('/Cats/Scratch', 'darwin');
  let pair: Pair | undefined;
  afterEach(async () => {
    await pair?.client.close();
    await pair?.server.close();
    pair = undefined;
  });

  function infoReply(catalogPath: string): ToolResponse {
    return { content: [{ type: 'text', text: JSON.stringify({ path: catalogPath, name: 'x', lightroom_version: { major: 15 } }) }] };
  }

  async function follower(open: () => Promise<ToolResponse>, allowedCatalogs = guard, toolsets = 'all') {
    const callTool = jest.fn<ToolCaller>(async (name) => name === 'get_catalog_info'
      ? open()
      : { content: [{ type: 'text', text: 'forwarded' }] });
    const server = createMcpServer({ callTool }, { toolsets: parseToolsets(toolsets), readOnly: false, allowedCatalogs });
    const client = new Client({ name: 'catalog-guard-test', version: '1.0.0' });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    pair = { server, client };
    await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
    return { client, callTool };
  }

  const rating = { name: 'set_rating_and_flag', arguments: { photo_ids: [914], rating: 3 } };

  it('audits outside allowed catalogs but guards both review collection writes', async () => {
    const { client, callTool } = await follower(async () => infoReply('/Other/catalog.lrcat'));
    expect((await client.callTool({ name: 'audit_catalog' })).isError).toBeFalsy();
    expect((await client.callTool({ name: 'create_collection', arguments: { name: 'Review' } })).isError).toBe(true);
    expect((await client.callTool({
      name: 'add_to_collection', arguments: { collection_name: 'Review', photo_ids: [1] },
    })).isError).toBe(true);
    expect(callTool.mock.calls.map(([name]) => name)).toEqual(['audit_catalog', 'get_catalog_info', 'get_catalog_info']);
  });

  it('checks the caller catalog rules before forwarding a status lookup', async () => {
    const { client, callTool } = await follower(async () => infoReply('/Other/catalog.lrcat'));
    const reply = await client.callTool({ name: 'get_operation_status', arguments: { operation_id: 'a'.repeat(32) } });
    expect(reply.isError).toBe(true);
    expect(callTool.mock.calls.map(([name]) => name)).toEqual(['get_catalog_info']);
  });

  it('refuses every write tool when the open catalog does not match', async () => {
    const { client, callTool } = await follower(async () => infoReply('/Users/me/Pictures/Real.lrcat'));
    const writes = TOOL_CONTRACTS.filter((tool) => !tool.annotations.readOnlyHint);
    for (const tool of writes) {
      const result = asToolResult(await client.callTool({ name: tool.name, arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toBe(`Tool "${tool.name}" was not run: the open catalog /Users/me/Pictures/Real.lrcat is not allowed by LIGHTROOM_MCP_ALLOWED_CATALOGS. Open an allowed catalog in Lightroom, or change the setting and restart the server.`);
    }
    expect(callTool.mock.calls.map(([name]) => name)).toEqual(writes.map(() => 'get_catalog_info'));
  });

  it('forwards a write once the open catalog matches, reading the catalog on every call', async () => {
    const { client, callTool } = await follower(async () => infoReply('/cats/scratch/Scratch.lrcat'));
    for (let i = 0; i < 2; i++) {
      expect(asToolResult(await client.callTool(rating)).content[0].text).toBe('forwarded');
    }
    expect(callTool.mock.calls.map(([name, args]) => [name, args])).toEqual([
      ['get_catalog_info', {}], ['set_rating_and_flag', rating.arguments],
      ['get_catalog_info', {}], ['set_rating_and_flag', rating.arguments],
    ]);
  });

  it('follows a catalog switch between calls', async () => {
    const open = jest.fn<() => Promise<ToolResponse>>()
      .mockResolvedValueOnce(infoReply('/Cats/Scratch/S.lrcat'))
      .mockResolvedValueOnce(infoReply('/Users/me/Real.lrcat'));
    const { client } = await follower(open);
    expect(asToolResult(await client.callTool(rating)).isError).toBeFalsy();
    expect(asToolResult(await client.callTool(rating)).isError).toBe(true);
  });

  it('leaves read tools alone', async () => {
    const { client, callTool } = await follower(async () => infoReply('/Users/me/Real.lrcat'));
    for (const name of ['list_collections', 'get_catalog_info', 'list_masks']) {
      expect(asToolResult(await client.callTool({ name, arguments: {} })).isError).toBeFalsy();
    }
    expect(asToolResult(await client.callTool({ name: 'get_photo_preview', arguments: { photo_id: 1 } })).isError).toBeFalsy();
    expect(callTool.mock.calls.map(([name]) => name))
      .toEqual(['list_collections', 'get_catalog_info', 'list_masks', 'get_photo_preview']);
  });

  it.each([
    ['get_photo_preview', { photo_id: 1, save_to: '/tmp/x' }],
    ['get_photo_preview', { photo_id: 1, render: 'export' }],
    ['get_photo_previews', { photo_ids: [1], save_to: '/tmp/x' }],
  ])('treats %s with %p as a write', async (name, args) => {
    const { client, callTool } = await follower(async () => infoReply('/Users/me/Real.lrcat'));
    const result = asToolResult(await client.callTool({ name, arguments: args }));
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toContain('is not allowed by LIGHTROOM_MCP_ALLOWED_CATALOGS');
    expect(callTool).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['a plugin error', async (): Promise<ToolResponse> => ({ isError: true, content: [{ type: 'text', text: 'Lightroom plugin not connected.' }] }), 'Lightroom plugin not connected.'],
    ['a reply that is not JSON', async (): Promise<ToolResponse> => ({ content: [{ type: 'text', text: 'pong' }] }), 'pong'],
    ['a reply without a path', async (): Promise<ToolResponse> => ({ content: [{ type: 'text', text: '{"path":""}' }] }), '{"path":""}'],
    ['a thrown error', async (): Promise<ToolResponse> => { throw new Error('broker gone'); }, 'broker gone'],
  ])('refuses the write when the catalog cannot be read: %s', async (_name, open, detail) => {
    const { client, callTool } = await follower(open);
    const result = asToolResult(await client.callTool(rating));
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toBe(`Tool "set_rating_and_flag" was not run: LIGHTROOM_MCP_ALLOWED_CATALOGS is set and the open catalog could not be read (${detail}).`);
    expect(callTool).toHaveBeenCalledTimes(1);
  });

  it('skips the check when unset', async () => {
    const { client, callTool } = await follower(async () => infoReply('/Users/me/Real.lrcat'), null);
    expect(asToolResult(await client.callTool(rating)).content[0].text).toBe('forwarded');
    expect(callTool.mock.calls.map(([name]) => name)).toEqual(['set_rating_and_flag']);
  });

  it('reads the setting from the environment by default', async () => {
    const previous = process.env.LIGHTROOM_MCP_ALLOWED_CATALOGS;
    process.env.LIGHTROOM_MCP_ALLOWED_CATALOGS = path.join(path.parse(process.cwd()).root, 'lrmcp-allowed-nowhere');
    try {
      const callTool = jest.fn<ToolCaller>().mockResolvedValue(infoReply(path.join(process.cwd(), 'Real.lrcat')));
      const server = createMcpServer({ callTool }, { toolsets: parseToolsets('core'), readOnly: false });
      const client = new Client({ name: 'catalog-guard-env', version: '1.0.0' });
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      pair = { server, client };
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
      expect(asToolResult(await client.callTool(rating)).content[0].text).toContain('is not allowed by');
    } finally {
      if (previous === undefined) delete process.env.LIGHTROOM_MCP_ALLOWED_CATALOGS;
      else process.env.LIGHTROOM_MCP_ALLOWED_CATALOGS = previous;
    }
  });

  it('asks the leader dispatcher for the catalog before the write', async () => {
    const call = jest.fn<CallFn>(async (action) => action === 'get_catalog_info'
      ? { id: 'x', result: { path: '/Cats/Scratch/S.lrcat', name: 'S', lightroom_version: { major: 15 } } }
      : { id: 'x', result: { success: true } });
    const server = createMcpServer({ isReady: () => true, dispatcher: { call } },
      { toolsets: parseToolsets('core'), readOnly: false, allowedCatalogs: guard });
    const client = new Client({ name: 'catalog-guard-leader', version: '1.0.0' });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    pair = { server, client };
    await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
    expect(asToolResult(await client.callTool(rating)).isError).toBeFalsy();
    expect(call.mock.calls.map(([action]) => action)).toEqual(['get_catalog_info', 'set_rating_and_flag']);
  });
});
