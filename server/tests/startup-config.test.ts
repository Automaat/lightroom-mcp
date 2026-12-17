import { describe, it, expect } from '@jest/globals';
import { parseAllowedCatalogs } from '../src/catalog-guard.js';
import { describeStartupConfig, resolveStartupConfig } from '../src/startup-config.js';

describe('resolveStartupConfig', () => {
  it('uses defaults with no flags and no env', () => {
    const config = resolveStartupConfig({}, {});
    expect(config).toEqual({
      toolsets: { value: ['core'], source: 'default' },
      readOnly: { value: false, source: 'default' },
      requestPort: { value: 58763, source: 'default' },
      responsePort: { value: 58764, source: 'default' },
    });
  });

  it('treats an empty env value as the default', () => {
    const config = resolveStartupConfig({}, { LIGHTROOM_MCP_TOOLSETS: ' ', LIGHTROOM_MCP_READ_ONLY: '' });
    expect(config.toolsets).toEqual({ value: ['core'], source: 'default' });
    expect(config.readOnly).toEqual({ value: false, source: 'default' });
  });

  it('reads env vars', () => {
    const config = resolveStartupConfig({}, {
      LIGHTROOM_MCP_TOOLSETS: 'develop',
      LIGHTROOM_MCP_READ_ONLY: 'false',
      LIGHTROOM_MCP_REQUEST_PORT: '48763',
      LIGHTROOM_MCP_RESPONSE_PORT: '48764',
    });
    expect(config).toEqual({
      toolsets: { value: ['core', 'develop'], source: 'env' },
      readOnly: { value: false, source: 'env' },
      requestPort: { value: 48763, source: 'env' },
      responsePort: { value: 48764, source: 'env' },
    });
  });

  it('lets flags override env vars', () => {
    const config = resolveStartupConfig(
      { toolsets: 'all', readOnly: 'true' },
      { LIGHTROOM_MCP_TOOLSETS: 'develop', LIGHTROOM_MCP_READ_ONLY: 'false' },
    );
    expect(config.toolsets).toEqual({ value: ['core', 'develop', 'masks', 'analysis', 'workflow', 'delivery'], source: 'flag' });
    expect(config.readOnly).toEqual({ value: true, source: 'flag' });
  });

  it('ignores an invalid env var that a flag overrides', () => {
    const config = resolveStartupConfig(
      { toolsets: 'masks', readOnly: '0' },
      { LIGHTROOM_MCP_TOOLSETS: 'typo', LIGHTROOM_MCP_READ_ONLY: 'yes' },
    );
    expect(config.toolsets.value).toEqual(['core', 'masks']);
    expect(config.readOnly.value).toBe(false);
  });

  it('names the flag in an invalid flag value error', () => {
    expect(() => resolveStartupConfig({ toolsets: 'develp' }, {})).toThrow(
      '--toolsets has unknown toolset "develp". Valid names: core, develop, masks, analysis, workflow, delivery, all.',
    );
    expect(() => resolveStartupConfig({ readOnly: 'yes' }, {})).toThrow(
      '--read-only has invalid value "yes". Accepted values: true, 1, false, 0',
    );
  });

  it('keeps the env var name in an invalid env value error', () => {
    expect(() => resolveStartupConfig({}, { LIGHTROOM_MCP_TOOLSETS: 'develp' })).toThrow('LIGHTROOM_MCP_TOOLSETS has unknown toolset');
    expect(() => resolveStartupConfig({}, { LIGHTROOM_MCP_READ_ONLY: 'yes' })).toThrow('LIGHTROOM_MCP_READ_ONLY has invalid value');
    expect(() => resolveStartupConfig({}, { LIGHTROOM_MCP_REQUEST_PORT: '0' })).toThrow('LIGHTROOM_MCP_REQUEST_PORT must be');
  });
});

describe('describeStartupConfig', () => {
  it('names each value and where it came from', () => {
    const config = resolveStartupConfig(
      { toolsets: 'core,develop,masks' },
      { LIGHTROOM_MCP_READ_ONLY: '1', LIGHTROOM_MCP_RESPONSE_PORT: '48764' },
    );
    expect(describeStartupConfig(config)).toBe(
      'toolsets core,develop,masks (flag --toolsets); '
      + 'read-only true (env LIGHTROOM_MCP_READ_ONLY); '
      + 'writes in any catalog (default); '
      + 'request port 58763 (default); '
      + 'response port 48764 (env LIGHTROOM_MCP_RESPONSE_PORT)',
    );
  });

  it('names the read-only flag', () => {
    expect(describeStartupConfig(resolveStartupConfig({ readOnly: 'true' }, {}))).toContain('read-only true (flag --read-only)');
  });

  it.each([
    ['/Lightroom/Main.lrcat', 'writes only in catalogs matching 1 entry (env LIGHTROOM_MCP_ALLOWED_CATALOGS)'],
    ['/Lightroom/Main.lrcat;/Scratch', 'writes only in catalogs matching 2 entries (env LIGHTROOM_MCP_ALLOWED_CATALOGS)'],
  ])('names the catalog write guard for %p', (raw, text) => {
    const guard = parseAllowedCatalogs(raw, 'darwin');
    expect(describeStartupConfig(resolveStartupConfig({}, {}), guard)).toContain(text);
  });
});
