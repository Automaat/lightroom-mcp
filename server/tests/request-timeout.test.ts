import { describe, expect, it } from '@jest/globals';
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
});
