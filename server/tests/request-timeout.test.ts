import { describe, expect, it } from '@jest/globals';
import fs from 'node:fs';
import path from 'node:path';
import { DEFAULT_REQUEST_TIMEOUT_MS, parseRequestTimeout } from '../src/request-timeout.js';

describe('request timeout parser', () => {
  it.each([undefined, '', '  '])('uses the default for %p', (raw) => {
    expect(parseRequestTimeout(raw)).toBe(DEFAULT_REQUEST_TIMEOUT_MS);
  });
  it.each([['120000', 120_000], [' 5000 ', 5_000], ['1800000', 1_800_000]])('accepts %p', (raw, ms) => {
    expect(parseRequestTimeout(raw)).toBe(ms);
  });
  it.each(['abc', '30s', '-1', '4999', '1800001', '1.5e5', '60000.5'])('rejects %p', (raw) => {
    expect(() => parseRequestTimeout(raw)).toThrow('LIGHTROOM_MCP_TIMEOUT_MS');
  });
  it('accepts the desktop bundle default', () => {
    const manifest = JSON.parse(fs.readFileSync(path.resolve(process.cwd(), '..', 'mcpb/manifest.json'), 'utf8')) as {
      user_config: Record<string, { default: string }>;
      server: { mcp_config: { env: Record<string, string> } };
    };
    expect(manifest.server.mcp_config.env.LIGHTROOM_MCP_TIMEOUT_MS).toBe('${user_config.timeout_ms}');
    expect(parseRequestTimeout(manifest.user_config.timeout_ms.default)).toBe(DEFAULT_REQUEST_TIMEOUT_MS);
  });
});
