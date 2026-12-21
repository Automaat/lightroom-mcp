import { describe, expect, it } from '@jest/globals';
import { actionTimeoutsMs } from '../src/action-timeouts.js';
import { TOOL_CONTRACTS } from '../src/tool-contracts.js';

const PING_MS = 10_000;

describe('action timeouts', () => {
  it.each(['apply_develop_preset', 'copy_develop_settings', 'match_photo_style', 'export_photos', 'create_mask', 'update_ai_settings'])(
    'gives %s the long-running budget',
    (action) => {
      expect(actionTimeoutsMs(30_000, PING_MS)[action]).toBe(300_000);
    },
  );

  it('raises the long-running budget to a longer request timeout', () => {
    expect(actionTimeoutsMs(600_000, PING_MS).apply_develop_preset).toBe(600_000);
  });

  it('gives bulk metadata writes their own budget', () => {
    expect(actionTimeoutsMs(30_000, PING_MS).set_keywords).toBe(120_000);
    expect(actionTimeoutsMs(30_000, PING_MS).apply_metadata_preset).toBe(120_000);
  });

  it('uses the given ping timeout', () => {
    expect(actionTimeoutsMs(30_000, PING_MS).ping).toBe(PING_MS);
  });

  it('names only real tools besides ping', () => {
    const tools = new Set(TOOL_CONTRACTS.map((tool) => tool.name));
    const unknown = Object.keys(actionTimeoutsMs(30_000, PING_MS)).filter((action) => action !== 'ping' && !tools.has(action));
    expect(unknown).toEqual([]);
  });
});
