import { describe, it, expect } from '@jest/globals';
import { helpText, parseCli } from '../src/cli.js';

describe('parseCli', () => {
  function p(...args: string[]) {
    return parseCli(['node', 'index.js', ...args]);
  }

  it('defaults to stdio with no args', () => {
    expect(p().command).toBe('stdio');
  });

  it('parses explicit stdio', () => {
    expect(p('stdio').command).toBe('stdio');
  });

  it('parses install-plugin command', () => {
    expect(p('install-plugin').command).toBe('install-plugin');
  });

  it('requires per-image consent separately from the MCP toolsets', () => {
    const files = ['model', 'hash', 'jpeg'];
    expect(() => p('infer-image', ...files)).toThrow(/--allow-processing/);
    expect(() => p('infer-image', '--allow-processing', ...files, 'extra')).toThrow();
    expect(() => p('stdio', '--toolsets', 'all', '--allow-processing')).toThrow();
    expect(p('infer-image', '--allow-processing', ...files)).toMatchObject({
      command: 'infer-image', model: 'model', sha256: 'hash', image: 'jpeg',
    });
  });

  it('accepts one saved manifest for offline verification', () => {
    expect(p('verify-export', 'Ślub 1.json')).toMatchObject({ command: 'verify-export', manifest: 'Ślub 1.json' });
    expect(() => p('verify-export')).toThrow(/one manifest/);
    expect(() => p('verify-export', 'one', 'two')).toThrow(/one manifest/);
    expect(helpText()).toContain('verify-export FILE');
  });

  it('parses help', () => {
    expect(p('--help').command).toBe('help');
    expect(p('-h').command).toBe('help');
  });

  it('parses version', () => {
    expect(p('--version').command).toBe('version');
    expect(p('-v').command).toBe('version');
  });

  it('throws on unknown command', () => {
    expect(() => p('frobnicate')).toThrow(/Unknown command/);
  });

  it('runs stdio without flags by default', () => {
    expect(p().flags).toEqual({});
    expect(p('stdio').flags).toEqual({});
  });

  it.each([
    [['--toolsets', 'all'], { toolsets: 'all' }],
    [['stdio', '--toolsets', 'all'], { toolsets: 'all' }],
    [['--toolsets=core,develop,masks'], { toolsets: 'core,develop,masks' }],
    [['--read-only'], { readOnly: 'true' }],
    [['--read-only=false'], { readOnly: 'false' }],
    [['stdio', '--read-only=0', '--toolsets', 'develop'], { readOnly: '0', toolsets: 'develop' }],
  ])('parses %j', (args, flags) => {
    const parsed = p(...args);
    expect(parsed.command).toBe('stdio');
    expect(parsed.flags).toEqual(flags);
  });

  it('parses help and version after stdio and flags', () => {
    expect(p('stdio', '--help').command).toBe('help');
    expect(p('--toolsets', 'all', '--version').command).toBe('version');
  });

  it.each([
    [['--toolsets'], '--toolsets needs a value'],
    [['--toolsets='], '--toolsets needs a value'],
    [['--toolsets', '--read-only'], '--toolsets needs a value'],
    [['--toolsets', 'all', '--toolsets', 'core'], '--toolsets is given more than once'],
    [['--read-only', '--read-only=false'], '--read-only is given more than once'],
    [['--read-only', 'false'], 'Unknown command: false'],
    [['--readonly'], 'Unknown option: --readonly'],
    [['stdio', 'install-plugin'], 'Unknown command: install-plugin'],
  ])('rejects %j', (args, message) => {
    expect(() => p(...args)).toThrow(message);
  });

  it('documents the flags in help', () => {
    expect(helpText()).toContain('--toolsets <list>');
    expect(helpText()).toContain('--read-only[=<value>]');
  });
});
