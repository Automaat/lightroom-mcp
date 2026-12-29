import { afterEach, describe, it, expect, jest } from '@jest/globals';
import fs from 'node:fs';
import path from 'node:path';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import type { ToolCaller } from '../src/broker.js';
import { helpText, parseCli } from '../src/cli.js';
import { createMcpServer } from '../src/create-server.js';
import { resolveStartupConfig } from '../src/startup-config.js';
import { TOOL_CONTRACTS } from '../src/tool-contracts.js';
import { parseToolsets, TOOLSET_NAMES } from '../src/toolsets.js';

const manifest = JSON.parse(fs.readFileSync(path.resolve(process.cwd(), '..', 'mcpb/manifest.json'), 'utf8')) as {
  user_config: Record<string, { default: string | boolean; type: string; description: string }>;
  server: { mcp_config: { env: Record<string, string> } };
};

describe('toolset parser', () => {
  it.each([undefined, '', '   ', '\t\n'])('defaults %p to core', (raw) => {
    expect(parseToolsets(raw)).toEqual(['core']);
  });

  it.each([
    ['core', ['core']],
    ['develop', ['core', 'develop']],
    ['masks', ['core', 'masks']],
    ['delivery, analysis, workflow,analysis', ['core', 'analysis', 'workflow', 'delivery']],
    ['masks, develop,core,develop', ['core', 'develop', 'masks']],
    ['all', ['core', 'develop', 'masks', 'analysis', 'workflow', 'delivery']],
    ['all,develop', ['core', 'develop', 'masks', 'analysis', 'workflow', 'delivery']],
  ])('parses %s', (raw, expected) => {
    expect(parseToolsets(raw)).toEqual(expected);
  });

  it.each(['develp', 'Develop', 'all,typo', ',', 'develop,', '${user_config.toolsets}'])('rejects %s with valid names', (raw) => {
    expect(() => parseToolsets(raw)).toThrow('LIGHTROOM_MCP_TOOLSETS');
    expect(() => parseToolsets(raw)).toThrow('Valid names: core, develop, masks, analysis, workflow, delivery, all');
  });

  it('keeps receipt identity optional and forwards the private bundle setting', () => {
    expect(manifest.user_config.receipt_secret).toMatchObject({
      type: 'string', sensitive: true, required: false, default: '',
    });
    expect(bundleEnv('develop', false).LIGHTROOM_MCP_RECEIPT_SECRET).toBe('');
    const secret = 'ab'.repeat(32);
    expect(bundleEnv('develop', false, secret).LIGHTROOM_MCP_RECEIPT_SECRET).toBe(secret);
  });

  it('offers local inference in the desktop bundle, off by default', () => {
    for (const [name, key] of [['inference_python', 'LIGHTROOM_MCP_INFERENCE_PYTHON'], ['clip', 'LIGHTROOM_MCP_CLIP']]) {
      expect(manifest.user_config[name]).toMatchObject({ type: 'string', required: false, default: '' });
      expect(manifest.server.mcp_config.env[key]).toBe(`\${user_config.${name}}`);
    }
  });

  it('wires every bundle environment reference to a defined setting with a default', () => {
    for (const group of TOOLSET_NAMES) {
      expect(manifest.user_config.toolsets.description.toLowerCase()).toContain(group);
      expect(helpText()).toContain(group);
    }
    const env = manifest.server.mcp_config.env;
    expect(env.LIGHTROOM_MCP_TOOLSETS).toBe('${user_config.toolsets}');
    expect(manifest.user_config.toolsets.default).toBe('core');
    expect(env.LIGHTROOM_MCP_READ_ONLY).toBe('${user_config.read_only}');
    expect(manifest.user_config.read_only.default).toBe(false);
    expect(manifest.user_config.read_only.type).toBe('boolean');
    for (const value of Object.values(env)) {
      for (const match of value.matchAll(/\$\{user_config\.([^}]+)\}/g)) {
        expect(manifest.user_config).toHaveProperty(match[1]);
        expect(manifest.user_config[match[1]].default).toBeDefined();
      }
    }
  });
});

function bundleEnv(toolsets: string, readOnly: boolean, receiptSecret?: string): NodeJS.ProcessEnv {
  const values: Record<string, string | boolean> = { toolsets, read_only: readOnly };
  if (receiptSecret !== undefined) values.receipt_secret = receiptSecret;
  return Object.fromEntries(Object.entries(manifest.server.mcp_config.env).map(([key, value]) => [
    key, value.replace(/\$\{user_config\.([^}]+)\}/g, (_, name: string) => String(values[name] ?? manifest.user_config[name].default)),
  ]));
}

describe.each(['analysis', 'workflow', 'delivery'] as const)('%s toolset', group => {
  afterEach(() => { jest.restoreAllMocks(); });

  it.each(['flag', 'env', 'bundle'])('gates discovery and forwarding via %s', async source => {
    // Stand-ins exercise groups that still lack a reader or writer.
    const reads = {
      workflow: ['resolve_photo_uuids', 'list_metadata_presets', 'get_smart_collection_rules'],
      delivery: ['get_publish_status', 'preview_favorites'],
      analysis: ['audit_catalog'],
    }[group];
    const writes = group === 'workflow' ? ['build_smart_previews', 'remove_smart_previews', 'apply_metadata_preset',
      'set_smart_collection_rules', 'rename_collection', 'move_collection', 'rotate_photos']
      : group === 'delivery' ? ['create_favorites_collection'] : ['create_mask'];
    const standIns = group === 'analysis' ? writes : [];
    for (const name of standIns) {
      jest.replaceProperty(TOOL_CONTRACTS.find(tool => tool.name === name)!, 'toolset', group);
    }

    for (const selection of ['core', 'masks', group, 'all']) {
      for (const readOnly of [false, true]) {
        const flags = source === 'flag'
          ? parseCli(['node', 'index.js', '--toolsets', selection, `--read-only=${readOnly}`]).flags
          : {};
        const env = source === 'bundle'
          ? bundleEnv(selection, readOnly)
          : {
            LIGHTROOM_MCP_TOOLSETS: source === 'flag' ? 'develop' : selection,
            LIGHTROOM_MCP_READ_ONLY: String(source === 'flag' ? !readOnly : readOnly),
          };
        const config = resolveStartupConfig(flags, env);
        const callTool = jest.fn<ToolCaller>().mockResolvedValue({ content: [{ type: 'text', text: '{}' }] });
        const server = createMcpServer({ callTool }, {
          toolsets: config.toolsets.value, readOnly: config.readOnly.value, allowedCatalogs: null,
        });
        const client = new Client({ name: 'toolset-test', version: '1' });
        const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
        try {
          await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
          const names = (await client.listTools()).tools.map(tool => tool.name);
          expect(names).toContain('search_photos');
          for (const name of [...reads, ...writes]) {
            const allowed = (selection === group || selection === 'all') && (reads.includes(name) || !readOnly);
            expect(names.includes(name)).toBe(allowed);
            callTool.mockClear();
            const result = await client.callTool({ name });
            expect(Boolean(result.isError)).toBe(!allowed);
            expect(callTool).toHaveBeenCalledTimes(allowed ? 1 : 0);
          }
        } finally {
          await client.close();
          await server.close();
        }
      }
    }
  });
});
