import { describe, it, expect } from '@jest/globals';
import { RE2JS } from 're2js';
import { TOOL_DEFINITIONS } from '../src/list-tools-handler.js';
import {
  deleteMasksValidationSchema,
  developSettingKeysValidationSchema,
  developSettingsValidationSchema,
  exportSettingsValidationSchema,
} from '../src/tool-contracts.js';
import { validateToolArgs } from '../src/validate-args.js';

function collectPatterns(node: unknown, at: string, found: Array<{ at: string; pattern: string }>): void {
  if (Array.isArray(node)) {
    node.forEach((item, index) => collectPatterns(item, `${at}/${index}`, found));
    return;
  }
  if (node === null || typeof node !== 'object') return;
  for (const [key, value] of Object.entries(node)) {
    if (key === 'pattern' && typeof value === 'string') found.push({ at: `${at}/pattern`, pattern: value });
    else collectPatterns(value, `${at}/${key}`, found);
  }
}

const advertised: Array<{ at: string; pattern: string }> = [];
for (const tool of TOOL_DEFINITIONS) collectPatterns(tool.inputSchema, tool.name, advertised);

const validated = [...advertised];
collectPatterns({
  deleteMasksValidationSchema,
  developSettingKeysValidationSchema,
  developSettingsValidationSchema,
  exportSettingsValidationSchema,
}, 'validation', validated);

function re2Error(pattern: string): string | null {
  try {
    RE2JS.compile(pattern);
    return null;
  } catch (error) {
    return error instanceof Error ? error.message : String(error);
  }
}

describe('schema patterns', () => {
  it('include the advertised tool schemas and the private validation schemas', () => {
    expect(advertised.map(({ at }) => at)).toContain('export_photo_metadata/properties/destination/pattern');
    expect(validated.map(({ at }) => at)).toEqual(expect.arrayContaining([
      'validation/exportSettingsValidationSchema/properties/tokens/pattern',
      'validation/exportSettingsValidationSchema/properties/tokenCustomString/pattern',
    ]));
  });

  it('compile under RE2, the syntax Go MCP clients validate them with', () => {
    const rejected = validated
      .map(({ at, pattern }) => ({ at, pattern, error: re2Error(pattern) }))
      .filter(({ error }) => error !== null);

    expect(rejected).toEqual([]);
  });

  it('compile as ECMAScript unicode regexes, as Ajv validates them', () => {
    for (const { pattern } of validated) expect(() => new RegExp(pattern, 'u')).not.toThrow();
  });

  it('would catch an ECMAScript-only escape', () => {
    expect(re2Error('^[^\\u0000-\\u001f]*$')).toContain('invalid escape sequence');
    expect(re2Error('(?<=a)b')).not.toBeNull();
  });
});

describe('control-character patterns', () => {
  const exportBase = { photo_ids: ['1'], destination: '/out' };

  it.each(['\u0000', '\u001f'])('reject %j in paths and export text', (control) => {
    expect(validateToolArgs('export_photo_metadata', { destination: `/u/a${control}.json` })).toContain('destination');
    expect(validateToolArgs('export_photos', { ...exportBase, settings: { tokens: `a${control}` } })).toContain('settings.tokens');
    expect(validateToolArgs('export_photos', { ...exportBase, settings: { tokenCustomString: `a${control}` } })).toContain('settings.tokenCustomString');
  });

  it.each([' ', '\u007f', 'ę東'])('accept %j in paths and export text', (text) => {
    expect(validateToolArgs('export_photo_metadata', { destination: `/u/a${text}.json` })).toBeNull();
    expect(validateToolArgs('export_photos', { ...exportBase, settings: { tokens: `a${text}` } })).toBeNull();
    expect(validateToolArgs('export_photos', { ...exportBase, settings: { tokenCustomString: `a${text}` } })).toBeNull();
  });
});
