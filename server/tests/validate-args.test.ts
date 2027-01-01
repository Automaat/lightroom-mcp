import { describe, it, expect, jest } from '@jest/globals';
import { validateToolArgs } from '../src/validate-args.js';
import { createCallToolHandler } from '../src/tool-handler.js';
import type { Dispatcher } from '../src/dispatcher.js';

describe('validateToolArgs', () => {
  it('accepts revision reads and catalog-bound batches of 1–100 UUIDs', () => {
    for (const [name, args] of [
      ['search_photos', {}], ['get_selected_photos', {}], ['get_photo_metadata', { photo_id: 1 }],
    ] as const) {
      expect(validateToolArgs(name, { ...args, include_revision: true, include_path: false })).toBeNull();
      expect(validateToolArgs(name, { ...args, include_revision: 'true' })).toContain('include_revision');
    }
    const catalog_id = 'a'.repeat(64);
    const uuid = 'fe40a3ef-cb76-485f-88b6-59eb56a3681d';
    const name = 'resolve_photo_uuids';
    expect(validateToolArgs(name, { catalog_id, uuids: Array(100).fill(uuid) })).toBeNull();
    for (const digest of [catalog_id.toUpperCase(), 'aA'.repeat(32)]) {
      expect(validateToolArgs(name, { catalog_id: digest, uuids: [uuid] })).toBeNull();
    }
    for (const args of [
      { catalog_id: 'g'.repeat(64), uuids: [uuid] }, { catalog_id: catalog_id + 'a', uuids: [uuid] },
      { uuids: [uuid] }, { catalog_id }, { catalog_id, uuids: [] }, { catalog_id, uuids: [42] },
      { catalog_id, uuids: Array(101).fill(uuid) }, { catalog_id, uuids: ['/private/photo'] },
      { catalog_id: 'wrong', uuids: [uuid] }, { catalog_id, uuids: [uuid], include_path: true },
    ]) expect(validateToolArgs(name, args)).not.toBeNull();
  });

  it('requires an explicit quarter turn and 1–100 rotation targets', () => {
    const photo_ids = [1, '/photo.jpg', '1'];
    for (const direction of ['left', 'right']) {
      expect(validateToolArgs('rotate_photos', { photo_ids, direction })).toBeNull();
    }
    for (const args of [
      { photo_ids }, { photo_ids, direction: 'flip' }, { direction: 'left' },
      { photo_ids: [], direction: 'right' }, { photo_ids: Array(101).fill(1), direction: 'left' },
      { photo_ids, direction: 'right', angle: 90 },
    ]) {
      expect(validateToolArgs('rotate_photos', args)).not.toBeNull();
    }
  });

  it('reports a single photo_id type clause', () => {
    expect(validateToolArgs('get_photo_metadata', { photo_id: true })).toBe(
      'Invalid arguments for get_photo_metadata: photo_id must be string or number',
    );
    expect(validateToolArgs('set_rating_and_flag', { photo_ids: [true], rating: 3 })).toBe(
      'Invalid arguments for set_rating_and_flag: photo_ids.0 must be string or number',
    );
    expect(validateToolArgs('get_photo_metadata', { photo_id: '' })).toContain('photo_id');
    expect(validateToolArgs('get_photo_metadata', { photo_id: 914 })).toBeNull();
  });

  describe.each([
    ['create_gradient_mask', { photo_id: 1, shape: 'radial', center: { x: 0.5, y: 0.5 }, width: 0.4, height: 0.6 }],
    ['create_brush_mask', { photo_id: 1, strokes: [{ points: [{ x: 0.5, y: 0.5 }] }] }],
    ['create_range_mask', { photo_id: 1, type: 'luminance', luminance: { min: 0.3, max: 0.6 } }],
  ])('%s creation adjustments', (name, base) => {
    it('accepts shared unprefixed sliders and preserves calls without adjustments', () => {
      expect(validateToolArgs(name, base)).toBeNull();
      expect(validateToolArgs(name, { ...base, adjustments: { exposure: 1, noise: -20, contrast: 0 } })).toBeNull();
      expect(validateToolArgs(name, { ...base, mask_id: 'existing' })).toBeNull();
    });

    it.each([{}, { exposure: 5 }, { contrast: -101 }, { exposure: '1' }, { local_Exposure: 1 }, { unknown: 1 }])(
      'rejects invalid adjustments before dispatch: %p', async (adjustments) => {
        const dispatch = jest.fn<Dispatcher['call']>();
        const result = await createCallToolHandler({ dispatcher: { call: dispatch }, isReady: () => true })(
          name, { ...base, adjustments },
        );
        expect(result.isError).toBe(true);
        expect(dispatch).not.toHaveBeenCalled();
      },
    );

    it('rejects adjustments on an existing mask before dispatch', async () => {
      const dispatch = jest.fn<Dispatcher['call']>();
      const result = await createCallToolHandler({ dispatcher: { call: dispatch }, isReady: () => true })(
        name, { ...base, mask_id: 'existing', adjustments: { exposure: 1 } },
      );
      expect(result.isError).toBe(true);
      expect(JSON.stringify(result.content)).toContain('adjustments');
      expect(dispatch).not.toHaveBeenCalled();
    });
  });
  it('requires explicit Smart Preview targets and confirmation for removal', () => {
    const photo_ids = [1, '/photo.jpg'];
    expect(validateToolArgs('get_photo_metadata', { photo_ids, sections: ['availability'] })).toBeNull();
    expect(validateToolArgs('build_smart_previews', { photo_ids })).toBeNull();
    expect(validateToolArgs('remove_smart_previews', { photo_ids, confirm: true })).toBeNull();
    for (const confirm of [undefined, false, 'true', 1]) {
      expect(validateToolArgs('remove_smart_previews', { photo_ids, confirm })).toContain('confirm');
    }
    for (const ids of [[], Array(101).fill(1), ['']]) {
      expect(validateToolArgs('build_smart_previews', { photo_ids: ids })).toContain('photo_ids');
      expect(validateToolArgs('remove_smart_previews', { photo_ids: ids, confirm: true })).toContain('photo_ids');
    }
  });

  describe('get_photo_metadata batches', () => {
    it('accepts mixed selectors, repeats and the cap with shared sections', () => {
      for (const photo_ids of [[914, '/a.jpg', 914], Array.from({ length: 100 }, (_, i) => i + 1)]) {
        expect(validateToolArgs('get_photo_metadata', { photo_ids })).toBeNull();
        expect(validateToolArgs('get_photo_metadata', { photo_ids, sections: ['developSettings'] })).toBeNull();
      }
    });

    it.each([
      {}, { photo_id: 1, photo_ids: [1] }, { photo_ids: [] },
      { photo_ids: Array.from({ length: 101 }, () => 1) },
      { photo_ids: [null] }, { photo_ids: [''] }, { photo_ids: [true] },
      { photo_ids: [1], sections: ['unknown'] }, { photo_ids: [1], extra: true },
    ])('rejects invalid selectors before dispatch: %p', async (args) => {
      const call = jest.fn((_action: string, _params: unknown) => Promise.resolve({ id: 'test', result: {} }));
      const handler = createCallToolHandler({ dispatcher: { call }, isReady: () => true });
      const result = await handler('get_photo_metadata', args);
      expect(result.isError).toBe(true);
      expect(call).not.toHaveBeenCalled();
      expect(result.content[0]).toMatchObject({ type: 'text', text: expect.stringContaining('Invalid arguments for get_photo_metadata') });
    });
  });

  describe('set_develop_settings items', () => {
    it('validates preview and per-photo guards before any dispatch', () => {
      const item = { photo_id: 1, settings: { Exposure2012: 0.25 } };
      for (const args of [
        { ...item, verify: 1 }, { ...item, dry_run: 'true' }, { ...item, pre_edit_snapshot: 1 },
        { ...item, expected_revision: 'bad' }, { items: [item], expected_revision: 'a'.repeat(64) },
        { items: [{ ...item, expected_revision: 42 }] },
        { dry_run: true, items: [{ ...item, settings: { MaskGroupBasedCorrections: [] } }] },
      ]) expect(validateToolArgs('set_develop_settings', args)).not.toBeNull();
    });

    it('accepts per-photo settings up to the cap', () => {
      const items = Array.from({ length: 100 }, (_, i) => ({ photo_id: i + 1, settings: { Exposure2012: 0.5 } }));
      expect(validateToolArgs('set_develop_settings', { items })).toBeNull();
      expect(validateToolArgs('set_develop_settings', {
        items: [{ photo_id: '/a.jpg', settings: { WhiteBalance: 'As Shot', ToneCurvePV2012: [0, 0, 255, 255] } }],
      })).toBeNull();
    });

    it.each([
      {}, { photo_id: 1 }, { settings: { Exposure2012: 0 } }, { items: [] },
      { items: [{ photo_id: 1, settings: { Exposure2012: 0 } }], photo_id: 1 },
      { items: [{ photo_id: 1, settings: { Exposure2012: 0 } }], settings: { Exposure2012: 0 } },
      { items: Array.from({ length: 101 }, () => ({ photo_id: 1, settings: { Exposure2012: 0 } })) },
      { items: [{ photo_id: 1 }] }, { items: [{ photo_id: 1, settings: {} }] },
      { items: [{ photo_id: 1, settings: { NotAKey: 1 } }] },
      { items: [{ photo_id: 1, settings: { ToneCurvePV2012: 1 } }] },
      { items: [{ photo_id: 1, settings: { Exposure2012: 0 }, extra: true }] },
    ])('rejects invalid arguments before dispatch: %p', async (args) => {
      const call = jest.fn((_action: string, _params: unknown) => Promise.resolve({ id: 'test', result: {} }));
      const handler = createCallToolHandler({ dispatcher: { call }, isReady: () => true });
      const result = await handler('set_develop_settings', args);
      expect(result.isError).toBe(true);
      expect(call).not.toHaveBeenCalled();
    });

    it('names the entry 0-based, as the plugin does', () => {
      const ok = { photo_id: 1, settings: { Exposure2012: 0 } };
      expect(validateToolArgs('set_develop_settings', { items: [ok, { photo_id: 2, settings: { NotAKey: 1 } }] }))
        .toContain('items.1.settings has unknown property "NotAKey"');
      expect(validateToolArgs('set_develop_settings', { items: [ok, { photo_id: 2 }] }))
        .toContain("items.1 must have required property 'settings'");
    });
  });

  it.each(['cull', 'detail', 64, 512.5, 1024, 2048])('get_photo_preview accepts size %s', size => {
    expect(validateToolArgs('get_photo_preview', { photo_id: 914, size })).toBeNull();
  });

  it.each(['huge', 5000])('get_photo_preview explains accepted sizes for %s', size => {
    expect(validateToolArgs('get_photo_preview', { photo_id: 914, size })).toMatch(/cull.*detail.*64.*2048/);
  });

  it.each([{}, { limit: 0 }, { limit: 10.5, offset: 2.5, query: 'vi', folder: 'User Presets' }])(
    'list_develop_presets accepts paging and filters %p', (args) => {
      expect(validateToolArgs('list_develop_presets', args)).toBeNull();
    });

  it.each([{ limit: -1 }, { offset: -1 }, { query: '' }, { folder: '' }, { scope: 'plugin' }, { extra: true }])(
    'list_develop_presets rejects invalid arguments %p', (args) => {
      expect(validateToolArgs('list_develop_presets', args)).not.toBeNull();
    });

  it.each(['Circle', 'SoapBubble', 'Blade', 'Ring', 'Anamorphic'])('set_lens_blur accepts %s bokeh', (bokeh) => {
    expect(validateToolArgs('set_lens_blur', { photo_id: 914, bokeh })).toBeNull();
  });

  it.each([
    { bokeh: 'Square' }, { amount: -1 }, { amount: 101 }, { amount: '50' },
    { cat_eye: Infinity }, { highlights_boost: NaN }, { active: 1 },
    { focal_range: { near: 0, far: 101 } }, { focal_range: { near: 0 } },
  ])('set_lens_blur rejects invalid controls %p', (controls) => {
    expect(validateToolArgs('set_lens_blur', { photo_id: 914, ...controls })).not.toBeNull();
  });

  it('set_lens_blur requires a change and accepts combined controls', () => {
    expect(validateToolArgs('set_lens_blur', { photo_id: 914 })).not.toBeNull();
    expect(validateToolArgs('set_lens_blur', { photo_id: 914, active: false, amount: 50,
      cat_eye: 0, highlights_boost: 100, focal_range: { near: 10, far: 30 }, bokeh: 'Ring' })).toBeNull();
    expect(validateToolArgs('get_lens_blur', { photo_id: 914 })).toBeNull();
  });

  it('get_develop_range accepts 1-50 unique slider names', () => {
    expect(validateToolArgs('get_develop_range', { photo_id: 914, names: ['Temperature', 'Exposure2012'] })).toBeNull();
    const fifty = Array.from({ length: 50 }, (_, index) => `Slider${index}`);
    expect(validateToolArgs('get_develop_range', { photo_id: 914, names: fifty })).toBeNull();
  });

  it.each([
    [{ photo_id: 914 }],
    [{ names: ['Tint'] }],
    [{ photo_id: 914, names: [] }],
    [{ photo_id: 914, names: ['Tint', 'Tint'] }],
    [{ photo_id: 914, names: [''] }],
    [{ photo_id: 914, names: ['two words'] }],
    [{ photo_id: 914, names: [7] }],
    [{ photo_id: 914, names: Array.from({ length: 51 }, (_, index) => `Slider${index}`) }],
    [{ photo_id: 914, names: ['Tint'], value: 5 }],
  ])('get_develop_range rejects %p', (args) => {
    expect(validateToolArgs('get_develop_range', args)).not.toBeNull();
  });

  it('create_develop_preset accepts a source photo with keys, or values', () => {
    expect(validateToolArgs('create_develop_preset',
      { photo_id: 914, preset_name: 'Warm v1', settings: ['Exposure2012'] })).toBeNull();
    expect(validateToolArgs('create_develop_preset', { preset_name: 'Warm v2', values: {
      Exposure2012: 0.5, WhiteBalance: 'Custom', ConvertToGrayscale: false,
      ToneCurvePV2012: [0, 0, 128, 140, 255, 255],
    } })).toBeNull();
  });

  it.each([
    [{ preset_name: 'P' }, 'photo_id and settings are both required without values'],
    [{ preset_name: 'P', photo_id: 914 }, 'photo_id and settings are both required without values'],
    [{ preset_name: 'P', settings: ['Exposure2012'] }, 'photo_id and settings are both required without values'],
    [{ preset_name: 'P', values: { Exposure2012: 1 }, photo_id: 914 }, 'provide photo_id and settings, or values, not both'],
    [{ preset_name: 'P', values: { Exposure2012: 1 }, settings: ['Exposure2012'] },
      'provide photo_id and settings, or values, not both'],
    [{ values: { Exposure2012: 1 } }, 'preset_name'],
    [{ preset_name: 'P', values: { Bogus: 1 } }, 'values has unknown property "Bogus"'],
    [{ preset_name: 'P', values: { Exposure2012: [0, 0, 255, 255] } }, 'values.Exposure2012'],
    [{ preset_name: 'P', values: { ToneCurvePV2012: [0, 0, 128, 120, 255] } }, 'values.ToneCurvePV2012'],
    [{ preset_name: 'P', values: {} }, 'values'],
  ])('create_develop_preset rejects %p', (args, message) => {
    expect(validateToolArgs('create_develop_preset', args)).toContain(message);
  });

  it.each([
    ['copy_develop_settings', { source_id: 1, target_ids: [2] }],
    ['apply_develop_preset', { preset_name: 'Heavy', photo_ids: [2] }],
  ])('%s accepts only boolean dry_run values', (name, args) => {
    for (const dry_run of [undefined, false, true]) {
      expect(validateToolArgs(name, { ...args, dry_run })).toBeNull();
    }
    for (const dry_run of ['true', 1, null]) {
      expect(validateToolArgs(name, { ...args, dry_run })).toContain('dry_run');
    }
  });

  it('remove_photos_from_catalog requires confirm true and at most 100 photo_ids', () => {
    for (const confirm of [undefined, false, 'true', 1, null]) {
      expect(validateToolArgs('remove_photos_from_catalog', { photo_ids: [1], confirm })).not.toBeNull();
    }
    expect(validateToolArgs('remove_photos_from_catalog', { photo_ids: [1], confirm: true })).toBeNull();
    expect(validateToolArgs('remove_photos_from_catalog', { photo_ids: Array.from({ length: 100 }, (_, i) => i + 1), confirm: true })).toBeNull();
    expect(validateToolArgs('remove_photos_from_catalog', { photo_ids: Array.from({ length: 101 }, (_, i) => i + 1), confirm: true })).not.toBeNull();
  });

  it('restricts guarded removal to integer IDs and a master only with the copy guard', () => {
    const name = 'remove_photos_from_catalog';
    const request = { photo_ids: [2, 3], confirm: true, virtual_copies_only: true };
    expect(validateToolArgs(name, request)).toBeNull();
    expect(validateToolArgs(name, { ...request, expected_master_id: 1 })).toBeNull();
    expect(validateToolArgs(name, { ...request, confirm: false })).toContain('confirm');
    expect(validateToolArgs(name, { ...request, virtual_copies_only: 'true' })).toContain('virtual_copies_only');
    for (const virtual_copies_only of [false, undefined]) {
      expect(validateToolArgs(name, { ...request, virtual_copies_only, expected_master_id: 1 })).toContain('virtual_copies_only');
      expect(validateToolArgs(name, { ...request, virtual_copies_only, photo_ids: ['/a.jpg', '2'] })).toBeNull();
    }
    for (const id of ['2', '/a.jpg', 0, -1, 1.5, Number.MAX_SAFE_INTEGER + 1]) {
      expect(validateToolArgs(name, { ...request, photo_ids: [2, id] })).toContain('photo_ids');
      expect(validateToolArgs(name, { ...request, expected_master_id: id })).toContain('expected_master_id');
    }
  });

  it('set_ai_metadata bounds scores and reasons and requires a change', () => {
    for (const score of [0, 72, 100, '']) {
      expect(validateToolArgs('set_ai_metadata', { photo_ids: [1, 2], score })).toBeNull();
    }
    for (const score of [-1, 101, 1.5, '72', null, false, NaN, Infinity]) {
      expect(validateToolArgs('set_ai_metadata', { photo_ids: [1], score })).not.toBeNull();
    }
    for (const reason of ['', 'eyes closed', 'é'.repeat(1024)]) {
      expect(validateToolArgs('set_ai_metadata', { photo_ids: [1], reason })).toBeNull();
    }
    for (const reason of [42, null, 'a'.repeat(1025), 'é'.repeat(1025)]) {
      expect(validateToolArgs('set_ai_metadata', { photo_ids: [1], reason })).not.toBeNull();
    }
    expect(validateToolArgs('set_ai_metadata', { photo_ids: [1] })).not.toBeNull();
    expect(validateToolArgs('set_ai_metadata', { photo_ids: [] , score: 72 })).not.toBeNull();
  });

  it('get_ai_metadata accepts 200 photos and rejects malformed batches', () => {
    expect(validateToolArgs('get_ai_metadata', { photo_ids: Array.from({ length: 200 }, (_, i) => i + 1) })).toBeNull();
    for (const photo_ids of [[], [null], Array.from({ length: 1001 }, () => 1)]) {
      expect(validateToolArgs('get_ai_metadata', { photo_ids })).not.toBeNull();
    }
  });

  it('bounds virtual-copy batches and accepts an optional nonblank copy name', () => {
    expect(validateToolArgs('create_virtual_copies', { photo_ids: [914, '/a.jpg'] })).toBeNull();
    expect(validateToolArgs('create_virtual_copies', { photo_ids: [914], copy_name: 'Experiment' })).toBeNull();
    expect(validateToolArgs('create_virtual_copies', { photo_ids: [] })).toContain('photo_ids');
    expect(validateToolArgs('create_virtual_copies', { photo_ids: Array.from({ length: 26 }, () => 914) })).toContain('photo_ids');
    expect(validateToolArgs('create_virtual_copies', { photo_ids: [914], copy_name: ' ' })).toContain('copy_name');
  });

  it('apply_auto_adjustments requires tone or white_balance to be true', () => {
    expect(validateToolArgs('apply_auto_adjustments', { photo_ids: [914] })).not.toBeNull();
    expect(validateToolArgs('apply_auto_adjustments', { photo_ids: [914], tone: false, white_balance: false })).not.toBeNull();
    expect(validateToolArgs('apply_auto_adjustments', { photo_ids: [914], tone: true })).toBeNull();
    expect(validateToolArgs('apply_auto_adjustments', { photo_ids: [914], white_balance: true })).toBeNull();
    expect(validateToolArgs('apply_auto_adjustments', { photo_ids: [914], tone: true, white_balance: true })).toBeNull();
    expect(validateToolArgs('apply_auto_adjustments', { photo_ids: [914], tone: 'true' })).not.toBeNull();
    expect(validateToolArgs('apply_auto_adjustments', { photo_ids: Array.from({ length: 101 }, () => '1'), tone: true })).not.toBeNull();
  });

  it('search_photos accepts intersecting Library filters', () => {
    expect(validateToolArgs('search_photos', {
      camera: 'Sony ILCE-7M3', lens: '24-70mm', iso: 100, focal_length: 32, flag: 'reject',
      color_label: 'red', edited: false, file_type: 'RAW', folder: 'Photos Travel', rating: 5,
    })).toBeNull();
    for (const flag of ['pick', 'reject', 'none']) {
      expect(validateToolArgs('search_photos', { flag })).toBeNull();
    }
    for (const color_label of ['red', 'yellow', 'green', 'blue', 'purple', 'none']) {
      expect(validateToolArgs('search_photos', { color_label })).toBeNull();
    }
  });

  it.each([
    ['flag', 'maybe'], ['file_type', 'GIF'], ['color_label', 'pink'],
    ['camera', ''], ['lens', 42], ['folder', '  '], ['iso', 0], ['iso', Infinity], ['edited', 'false'],
    ['focal_length', 0], ['focal_length', -32], ['focal_length', Infinity], ['focal_length', NaN], ['focal_length', '32 mm'],
  ])('search_photos rejects invalid %s filter %s', (key, value) => {
    expect(validateToolArgs('search_photos', { [key]: value })).toContain(key);
  });

  it('accepts arguments that satisfy the published schema', () => {
    expect(validateToolArgs('get_photo_metadata', { photo_id: 914, sections: [] })).toBeNull();
    expect(validateToolArgs('get_photo_metadata', {
      photo_id: 914, sections: ['developSettings', 'developSettings'],
    })).toBeNull();
    const invalidSection = validateToolArgs('get_photo_metadata', { photo_id: 914, sections: ['unknown'] });
    expect(invalidSection).toContain('Invalid arguments for get_photo_metadata');
    expect(invalidSection).toContain('sections');
    expect(validateToolArgs('get_photo_metadata', { photo_id: 914, sections: ['masks'] })).toBeNull();
    expect(validateToolArgs('get_photo_metadata', {
      photo_id: 914, sections: ['developSettings', 'masks'],
    })).toBeNull();
    expect(validateToolArgs('get_photo_metadata', { photo_id: 914 })).toBeNull();
    expect(validateToolArgs('get_photo_metadata', { photo_id: '/a.jpg' })).toBeNull();
    expect(validateToolArgs('set_rating_and_flag', { photo_ids: [914], rating: 3 })).toBeNull();
    expect(validateToolArgs('search_photos', {})).toBeNull();
  });

  it('set_process_version accepts only named versions and explicit confirmation', () => {
    const args = { photo_ids: [914], version: 'Version 6', confirm: true };
    for (let version = 1; version <= 6; version++) {
      expect(validateToolArgs('set_process_version', { ...args, version: `Version ${version}` })).toBeNull();
    }
    for (const version of ['Version 7', '2012']) {
      expect(validateToolArgs('set_process_version', { ...args, version })).toContain('version');
    }
    expect(validateToolArgs('set_process_version', { ...args, confirm: false })).toContain('confirm');
    expect(validateToolArgs('set_process_version', { ...args, photo_ids: Array.from({ length: 101 }, () => '1') })).toContain('photo_ids');
  });

  it('bounds apply_denoise amount and batch size', () => {
    expect(validateToolArgs('apply_denoise', { photo_ids: [914], amount: 45 })).toBeNull();
    expect(validateToolArgs('apply_denoise', { photo_ids: [914], amount: 0 })).toContain('amount');
    expect(validateToolArgs('apply_denoise', { photo_ids: [914], amount: 101 })).toContain('amount');
    expect(validateToolArgs('apply_denoise', { photo_ids: [914], amount: 30.5 })).toContain('amount');
    expect(validateToolArgs('apply_denoise', { photo_ids: [914] })).toContain('amount');
    const tooMany = Array.from({ length: 101 }, (_, i) => i + 1);
    expect(validateToolArgs('apply_denoise', { photo_ids: tooMany, amount: 30 })).toContain('photo_ids');
  });

  it('requires a single photo for list_masks', () => {
    expect(validateToolArgs('list_masks', { photo_id: 914 })).toBeNull();
    expect(validateToolArgs('list_masks', { photo_id: '/a.dng' })).toBeNull();
    expect(validateToolArgs('list_masks', {})).toContain('photo_id');
    expect(validateToolArgs('list_masks', { photo_id: [914] })).toContain('photo_id');
    expect(validateToolArgs('list_masks', { photo_id: 914, extra: 1 })).toContain('unknown property "extra"');
  });

  describe('gradient mask tools', () => {
    const linear = {
      photo_id: 1,
      shape: 'linear',
      start: { x: 0.5, y: 0.2 },
      end: { x: 0.5, y: 0.6 },
    };
    const radial = {
      photo_id: '/a.dng',
      shape: 'radial',
      center: { x: 0.5, y: 0.5 },
      width: 0.4,
      height: 0.6,
      rotation: 30,
      feather: 20,
      area: 'outside',
      mask_id: 'abc',
      mode: 'subtract',
    };

    it('accepts linear and radial gradients', () => {
      expect(validateToolArgs('create_gradient_mask', linear)).toBeNull();
      expect(validateToolArgs('create_gradient_mask', radial)).toBeNull();
      expect(validateToolArgs('create_gradient_mask', { ...linear, name: 'Sky' })).toBeNull();
    });

    it('requires a photo and a shape', () => {
      expect(validateToolArgs('create_gradient_mask', { shape: 'linear' })).toContain('photo_id');
      expect(validateToolArgs('create_gradient_mask', { photo_id: 1 })).toContain('shape');
      expect(validateToolArgs('create_gradient_mask', { ...linear, shape: 'brush' })).toContain('shape');
    });

    it('rejects coordinates outside the image', () => {
      expect(validateToolArgs('create_gradient_mask', { ...linear, end: { x: 0.5, y: 1.1 } })).toContain('end');
      expect(validateToolArgs('create_gradient_mask', { ...linear, start: { x: -0.1, y: 0.5 } })).toContain('start');
      expect(validateToolArgs('create_gradient_mask', { ...radial, center: { x: 2, y: 0.5 } })).toContain('center');
    });

    it('rejects pixel-style or incomplete points and unknown properties', () => {
      expect(validateToolArgs('create_gradient_mask', { ...linear, start: { x: 0.5 } })).toContain('start');
      expect(validateToolArgs('create_gradient_mask', { ...linear, start: [0.5, 0.5] })).toContain('start');
      expect(validateToolArgs('create_gradient_mask', { ...linear, start: { x: '0.5', y: 0.5 } })).toContain('start');
      expect(validateToolArgs('create_gradient_mask', { ...linear, extra: 1 })).toContain('unknown property "extra"');
    });

    it('bounds the radial fields', () => {
      expect(validateToolArgs('create_gradient_mask', { ...radial, width: 0 })).toContain('width');
      expect(validateToolArgs('create_gradient_mask', { ...radial, height: 3 })).toContain('height');
      expect(validateToolArgs('create_gradient_mask', { ...radial, feather: 101 })).toContain('feather');
      expect(validateToolArgs('create_gradient_mask', { ...radial, rotation: 400 })).toContain('rotation');
      expect(validateToolArgs('create_gradient_mask', { ...radial, area: 'around' })).toContain('area');
      expect(validateToolArgs('create_gradient_mask', { ...radial, mode: 'intersect' })).toContain('mode');
    });

    it('updates a gradient by tool id with any subset of fields', () => {
      expect(validateToolArgs('update_gradient_mask', { photo_id: 1, tool_id: 'T1', feather: 5 })).toBeNull();
      expect(
        validateToolArgs('update_gradient_mask', { photo_id: 1, tool_id: 'T1', end: { x: 0.1, y: 0.9 } }),
      ).toBeNull();
      expect(validateToolArgs('update_gradient_mask', { photo_id: 1, feather: 5 })).toContain('tool_id');
      expect(validateToolArgs('update_gradient_mask', { photo_id: 1, tool_id: 'T1', feather: 500 })).toContain('feather');
      expect(
        validateToolArgs('update_gradient_mask', { photo_id: 1, tool_id: 'T1', shape: 'radial' }),
      ).toContain('unknown property "shape"');
    });
  });

  describe('create_mask people and landscape', () => {
    it.each([
      [{ photo_id: 1, type: 'sky', parts: ['hair'] }, 'parts'],
      [{ photo_id: 1, type: 'subject', categories: ['sky'] }, 'categories'],
      [{ photo_id: 1, type: 'background', parts: [] }, 'parts'],
      [{ photo_id: 1, type: 'people', parts: ['hair'], categories: ['sky'] }, 'categories'],
      [{ photo_id: 1, type: 'landscape', categories: ['sky'], parts: ['hair'] }, 'parts'],
      [{ photo_id: 1, type: 'people', parts: ['hair'], adjustments: {} }, 'adjustments'],
      [{ photo_id: 1, type: 'landscape', categories: ['sky'], adjustments: { exposure: 1 } }, 'adjustments'],
    ])('rejects mismatched fields in %j', (args, field) => {
      expect(validateToolArgs('create_mask', args)).toContain(field);
    });
    it('allows combine_parts only as a boolean for People', () => {
      const args = { photo_id: 1, type: 'people', parts: ['face_skin', 'body_skin'] };
      for (const combine_parts of [true, false]) {
        expect(validateToolArgs('create_mask', { ...args, combine_parts })).toBeNull();
      }
      for (const invalid of [
        { ...args, combine_parts: 'yes' },
        { photo_id: 1, type: 'sky', combine_parts: true },
        { photo_id: 1, type: 'landscape', categories: ['sky'], combine_parts: false },
      ]) expect(validateToolArgs('create_mask', invalid)).toContain('combine_parts');
    });

    it('accepts known parts for all people', () => {
      expect(validateToolArgs('create_mask', { type: 'people', photo_id: 1, parts: ['hair', 'face_skin'] })).toBeNull();
      expect(validateToolArgs('create_mask', { type: 'people', photo_id: 1, parts: ['entire_person'] })).toBeNull();
    });

    it('rejects unknown, duplicate or missing people parts and a person option', () => {
      expect(validateToolArgs('create_mask', { type: 'people', photo_id: 1, parts: ['ears'] })).toContain('parts');
      expect(validateToolArgs('create_mask', { type: 'people', photo_id: 1, parts: ['hair', 'hair'] })).toContain('parts');
      expect(validateToolArgs('create_mask', { type: 'people', photo_id: 1, parts: [] })).toContain('parts');
      expect(validateToolArgs('create_mask', { type: 'people', photo_id: 1 })).toContain('parts');
      expect(validateToolArgs('create_mask', { type: 'people', parts: ['hair'] })).toContain('photo_id');
      expect(validateToolArgs('create_mask', { type: 'people', photo_id: 1, parts: ['hair'], person: 2 })).toContain(
        'unknown property "person"',
      );
    });

    it('accepts known landscape categories and rejects the rest', () => {
      expect(
        validateToolArgs('create_mask', { type: 'landscape', photo_id: '/a.dng', categories: ['water', 'sky'] }),
      ).toBeNull();
      expect(validateToolArgs('create_mask', { type: 'landscape', photo_id: 1, categories: ['lava'] })).toContain(
        'categories',
      );
      expect(validateToolArgs('create_mask', { type: 'landscape', photo_id: 1, categories: ['sky', 'sky'] })).toContain(
        'categories',
      );
      expect(validateToolArgs('create_mask', { type: 'landscape', photo_id: 1 })).toContain('categories');
      expect(validateToolArgs('create_mask', { type: 'landscape', photo_id: 1, categories: ['sky'], extra: 1 })).toContain(
        'unknown property "extra"',
      );
    });
  });

  describe('brush mask tools', () => {
    const stroke = { points: [{ x: 0.2, y: 0.3 }, { x: 0.4, y: 0.3 }], radius: 0.05, flow: 0.5 };
    const create = { photo_id: 1, strokes: [stroke] };

    it('accepts strokes with optional radius and flow', () => {
      expect(validateToolArgs('create_brush_mask', create)).toBeNull();
      expect(validateToolArgs('create_brush_mask', { ...create, name: 'Face' })).toBeNull();
      expect(validateToolArgs('create_brush_mask', { ...create, mask_id: 'abc' })).toBeNull();
      expect(validateToolArgs('create_brush_mask', { photo_id: 1, strokes: [{ points: [{ x: 0, y: 1 }] }] })).toBeNull();
      expect(validateToolArgs('add_brush_strokes', { ...create, tool_id: 'T1' })).toBeNull();
    });

    it('rejects an empty stroke list, a stroke without points and a missing list', () => {
      expect(validateToolArgs('create_brush_mask', { photo_id: 1, strokes: [] })).toContain('strokes');
      expect(validateToolArgs('create_brush_mask', { photo_id: 1, strokes: [{ points: [] }] })).toContain('points');
      expect(validateToolArgs('create_brush_mask', { photo_id: 1, strokes: [{}] })).toContain('points');
      expect(validateToolArgs('create_brush_mask', { photo_id: 1 })).toContain('strokes');
      expect(validateToolArgs('add_brush_strokes', { photo_id: 1, strokes: [stroke] })).toContain('tool_id');
    });

    it('rejects points outside the image', () => {
      expect(
        validateToolArgs('create_brush_mask', { photo_id: 1, strokes: [{ points: [{ x: 1.2, y: 0.5 }] }] }),
      ).toContain('points');
      expect(
        validateToolArgs('add_brush_strokes', { photo_id: 1, tool_id: 'T1', strokes: [{ points: [{ x: 0.5, y: -1 }] }] }),
      ).toContain('points');
    });

    it('bounds radius and flow', () => {
      expect(validateToolArgs('create_brush_mask', { ...create, strokes: [{ ...stroke, radius: 0 }] })).toContain('radius');
      expect(validateToolArgs('create_brush_mask', { ...create, strokes: [{ ...stroke, radius: 2 }] })).toContain('radius');
      expect(validateToolArgs('create_brush_mask', { ...create, strokes: [{ ...stroke, flow: 0 }] })).toContain('flow');
      expect(validateToolArgs('create_brush_mask', { ...create, strokes: [{ ...stroke, flow: 2 }] })).toContain('flow');
    });

    it('accepts feather, density and erase and bounds them', () => {
      const withExtra = (extra: object) => ({ ...create, strokes: [{ ...stroke, ...extra }] });
      expect(validateToolArgs('create_brush_mask', withExtra({ feather: 0, density: 0.3 }))).toBeNull();
      expect(validateToolArgs('create_brush_mask', withExtra({ feather: 100, density: 1 }))).toBeNull();
      expect(validateToolArgs('create_brush_mask', withExtra({ erase: true, feather: 20 }))).toBeNull();
      expect(validateToolArgs('add_brush_strokes', { ...create, tool_id: 'T1', strokes: [{ ...stroke, erase: true }] })).toBeNull();
      expect(validateToolArgs('create_brush_mask', withExtra({ feather: -1 }))).toContain('feather');
      expect(validateToolArgs('create_brush_mask', withExtra({ feather: 101 }))).toContain('feather');
      expect(validateToolArgs('create_brush_mask', withExtra({ density: 0 }))).toContain('density');
      expect(validateToolArgs('create_brush_mask', withExtra({ density: 2 }))).toContain('density');
      expect(validateToolArgs('create_brush_mask', withExtra({ erase: 'yes' }))).toContain('erase');
    });

    it('has no size option and no whole-brush mode', () => {
      expect(validateToolArgs('create_brush_mask', { ...create, strokes: [{ ...stroke, size: 0.1 }] })).toContain(
        'unknown property "size"',
      );
      expect(validateToolArgs('create_brush_mask', { ...create, mode: 'subtract' })).toContain('unknown property "mode"');
    });
  });

  describe('create_range_mask', () => {
    const luminance = { photo_id: 1, type: 'luminance', luminance: { min: 0.3, max: 0.6, falloff: 0.1 } };
    const sample = { x: 0.2, y: 0.8, l: 0.46, a: 0.5, b: 0.52 };
    const color = { photo_id: '/a.dng', type: 'color', color: { sample, amount: 0.4 } };
    const depth = { photo_id: 7, type: 'depth', depth: { min: 0, max: 0.1, falloff: 0.25 } };

    it('accepts luminance, color and depth ranges', () => {
      expect(validateToolArgs('create_range_mask', luminance)).toBeNull();
      expect(validateToolArgs('create_range_mask', color)).toBeNull();
      expect(validateToolArgs('create_range_mask', depth)).toBeNull();
      expect(
        validateToolArgs('create_range_mask', { ...luminance, mask_id: 'C1', mode: 'subtract', invert: true }),
      ).toBeNull();
      expect(validateToolArgs('create_range_mask', { ...color, name: 'Foliage' })).toBeNull();
    });

    it('requires a photo and a type, and rejects an unknown type', () => {
      expect(validateToolArgs('create_range_mask', { type: 'luminance' })).toContain('photo_id');
      expect(validateToolArgs('create_range_mask', { photo_id: 1 })).toContain('type');
      expect(validateToolArgs('create_range_mask', { ...luminance, type: 'hue' })).toContain('type');
    });

    it('bounds the depth numbers and rejects unknown depth properties', () => {
      expect(validateToolArgs('create_range_mask', { ...depth, depth: { min: -0.1, max: 0.5 } })).toContain(
        'depth.min',
      );
      expect(validateToolArgs('create_range_mask', { ...depth, depth: { min: 0.1 } })).toContain('max');
      expect(validateToolArgs('create_range_mask', { ...depth, depth: { min: 0.1, max: 0.5, falloff: 2 } })).toContain(
        'depth.falloff',
      );
      expect(validateToolArgs('create_range_mask', { ...depth, depth: { min: 0.1, max: 0.5, x: 0.5 } })).toContain(
        'unknown property "x"',
      );
    });

    it('accepts one sample point only', () => {
      expect(validateToolArgs('create_range_mask', { ...color, color: { sample: [sample, sample] } })).toContain(
        'color.sample',
      );
      expect(validateToolArgs('create_range_mask', { ...color, color: { samples: [sample] } })).toContain(
        'unknown property "samples"',
      );
    });

    it('accepts copy_sample_from with only its ids required', () => {
      const copy = { photo_id: 1, type: 'color', copy_sample_from: { mask_id: 'C1', tool_id: 'C1T1' } };
      expect(validateToolArgs('create_range_mask', copy)).toBeNull();
      expect(validateToolArgs('create_range_mask', { ...copy, color: { amount: 0.3 }, invert: true })).toBeNull();
      expect(
        validateToolArgs('create_range_mask', {
          ...copy,
          mask_id: 'C2',
          mode: 'subtract',
          copy_sample_from: { photo_id: '/b.dng', mask_id: 'C1', tool_id: 'C1T1' },
        }),
      ).toBeNull();
      expect(validateToolArgs('create_range_mask', { ...copy, copy_sample_from: { mask_id: 'C1' } })).toContain(
        'tool_id',
      );
      expect(validateToolArgs('create_range_mask', { ...copy, copy_sample_from: { tool_id: 'T' } })).toContain(
        'mask_id',
      );
      expect(
        validateToolArgs('create_range_mask', { ...copy, copy_sample_from: { mask_id: 'C1', tool_id: 'T', x: 1 } }),
      ).toContain('unknown property "x"');
      expect(validateToolArgs('create_range_mask', { ...copy, color: { amount: 0 } })).toContain('color.amount');
    });

    it('takes Lightroom l, a and b, not sRGB', () => {
      const { l: _l, a: _a, b: _b, ...position } = sample;
      expect(validateToolArgs('create_range_mask', { ...color, color: { sample: position } })).toContain("'l'");
      expect(
        validateToolArgs('create_range_mask', { ...color, color: { sample: { ...sample, red: 0.5 } } }),
      ).toContain('unknown property "red"');
      expect(validateToolArgs('create_range_mask', { ...color, color: { sample: { ...sample, a: 1.5 } } })).toContain(
        'color.sample.a',
      );
    });

    it('bounds the numbers', () => {
      expect(
        validateToolArgs('create_range_mask', { ...luminance, luminance: { min: -0.1, max: 0.5 } }),
      ).toContain('luminance.min');
      expect(validateToolArgs('create_range_mask', { ...luminance, luminance: { min: 0.1 } })).toContain('max');
      expect(
        validateToolArgs('create_range_mask', { ...luminance, luminance: { min: 0.1, max: 0.5, falloff: 2 } }),
      ).toContain('luminance.falloff');
      expect(
        validateToolArgs('create_range_mask', { ...color, color: { sample: { ...sample, x: 1.5 } } }),
      ).toContain('color.sample.x');
      expect(validateToolArgs('create_range_mask', { ...color, color: { sample, amount: 0 } })).toContain(
        'color.amount',
      );
      expect(validateToolArgs('create_range_mask', { ...color, color: { sample, amount: 1.1 } })).toContain(
        'color.amount',
      );
      expect(validateToolArgs('create_range_mask', { ...luminance, mode: 'intersect' })).toContain('mode');
    });

    it('rejects unknown properties', () => {
      expect(validateToolArgs('create_range_mask', { ...luminance, hue: {} })).toContain('unknown property "hue"');
      expect(
        validateToolArgs('create_range_mask', { ...luminance, luminance: { min: 0, max: 1, extra: 1 } }),
      ).toContain('unknown property "extra"');
    });
  });

  it('requires a destination or an export preset for export_photos', () => {
    expect(validateToolArgs('export_photos', { photo_ids: [1], destination: '/out' })).toBeNull();
    expect(validateToolArgs('export_photos', { photo_ids: [1], export_preset: 'BlueSky' })).toBeNull();
    expect(validateToolArgs('export_photos', { photo_ids: [1], destination: '/out', export_preset: 'BlueSky' })).toBeNull();
    expect(validateToolArgs('export_photos', { photo_ids: [1] })).toContain('anyOf');
    expect(validateToolArgs('export_photos', { photo_ids: [1], export_preset_folder: 'User Presets' })).toContain('anyOf');
  });

  it('rejects a blank folder for list_export_presets', () => {
    expect(validateToolArgs('list_export_presets', {})).toBeNull();
    expect(validateToolArgs('list_export_presets', { folder: 'User Presets' })).toBeNull();
    expect(validateToolArgs('list_export_presets', { folder: '' })).toContain('folder');
    expect(validateToolArgs('list_export_presets', { folder: '   ' })).toContain('folder');
  });

  it('requires exactly one deletion target for delete_masks', () => {
    expect(validateToolArgs('delete_masks', { photo_id: 914, mask_ids: ['m-1'] })).toBeNull();
    expect(validateToolArgs('delete_masks', { photo_id: 914, tool_ids: ['t-1', 't-2'] })).toBeNull();
    expect(validateToolArgs('delete_masks', { photo_id: '/a.dng', all: true })).toBeNull();
    expect(validateToolArgs('delete_masks', { photo_id: 914 })).toContain('Invalid arguments for delete_masks');
    expect(validateToolArgs('delete_masks', { photo_id: 914, mask_ids: ['m'], all: true })).toContain('oneOf');
    expect(validateToolArgs('delete_masks', { photo_id: 914, mask_ids: ['m'], tool_ids: ['t'] })).toContain('oneOf');
    expect(validateToolArgs('delete_masks', { photo_id: 914, all: false })).toContain('all');
    expect(validateToolArgs('delete_masks', { photo_id: 914, mask_ids: [] })).toContain('mask_ids');
    expect(validateToolArgs('delete_masks', { photo_id: 914, mask_ids: [7] })).toContain('mask_ids');
    expect(validateToolArgs('delete_masks', { mask_ids: ['m'] })).toContain('photo_id');
    const tooMany = Array.from({ length: 101 }, (_, i) => `m-${i}`);
    expect(validateToolArgs('delete_masks', { photo_id: 914, mask_ids: tooMany })).toContain('mask_ids');
  });

  it('uses only a photo list for empty-mask deletion through delete_masks', () => {
    expect(validateToolArgs('delete_masks', { photo_ids: [914, '/a.dng'] })).toBeNull();
    expect(validateToolArgs('delete_masks', {})).toContain('photo_ids');
    expect(validateToolArgs('delete_masks', { photo_ids: [] })).toContain('photo_ids');
    expect(validateToolArgs('delete_masks', { photo_ids: 914 })).toContain('photo_ids');
    expect(validateToolArgs('delete_masks', { photo_ids: [914], extra: 1 })).toContain('unknown property "extra"');
    expect(validateToolArgs('delete_masks', { photo_ids: [914], photo_id: 914 })).toContain('oneOf');
    for (const target of [{ mask_ids: ['m'] }, { tool_ids: ['t'] }, { all: true }]) {
      expect(validateToolArgs('delete_masks', { photo_ids: [914], ...target })).toContain('oneOf');
      expect(validateToolArgs('delete_masks', { photo_id: 914, photo_ids: [914], ...target })).toContain('oneOf');
    }
    expect(validateToolArgs('delete_masks', { photo_ids: [914], empty: true })).toContain('unknown property "empty"');
    expect(validateToolArgs('delete_masks', { photo_ids: [true] })).toContain('photo_ids');
    expect(validateToolArgs('delete_masks', { photo_ids: Array(1001).fill(914) })).toContain('photo_ids');
  });

  it('requires photo, mask and a known numeric slider for set_mask_adjustments', () => {
    const ok = { photo_id: 914, mask_id: 'm-1', adjustments: { local_Exposure: 0.5, local_Shadows: -20 } };

    expect(validateToolArgs('set_mask_adjustments', ok)).toBeNull();
    expect(validateToolArgs('set_mask_adjustments', { ...ok, photo_id: '/a.dng' })).toBeNull();
    expect(validateToolArgs('set_mask_adjustments', { ...ok, mask_id: undefined })).toContain('mask_id');
    expect(validateToolArgs('set_mask_adjustments', { ...ok, mask_id: '' })).toContain('mask_id');
    expect(validateToolArgs('set_mask_adjustments', { ...ok, adjustments: undefined })).toContain('adjustments');
    expect(validateToolArgs('set_mask_adjustments', { ...ok, adjustments: {} })).toContain('adjustments');
    expect(validateToolArgs('set_mask_adjustments', { ...ok, adjustments: { local_Bogus: 1 } })).toContain(
      'unknown property "local_Bogus"',
    );
    expect(validateToolArgs('set_mask_adjustments', { ...ok, adjustments: { local_Exposure: '1' } })).toContain(
      'adjustments.local_Exposure',
    );
    expect(validateToolArgs('set_mask_adjustments', { ...ok, extra: 1 })).toContain('unknown property "extra"');
  });

  it('requires photo and mask for get_mask', () => {
    expect(validateToolArgs('get_mask', { photo_id: 914, mask_id: 'm-1' })).toBeNull();
    expect(validateToolArgs('get_mask', { photo_id: 914 })).toContain('mask_id');
    expect(validateToolArgs('get_mask', { mask_id: 'm-1' })).toContain('photo_id');
    expect(validateToolArgs('get_mask', { photo_id: 914, mask_id: 7 })).toContain('mask_id');
    const base = { photo_id: 914, mask_id: 'm-1' };
    expect(validateToolArgs('get_mask', { ...base, kinds: ['curves'] })).toBeNull();
    expect(validateToolArgs('get_mask', { ...base, kinds: ['adjustments', 'point_colors'] })).toBeNull();
    for (const kinds of [[], ['curves', 'curves'], ['unknown'], 'curves', [1]]) {
      expect(validateToolArgs('get_mask', { ...base, kinds })).toContain('kinds');
    }
    expect(validateToolArgs('get_mask', { ...base, extra: 1 })).toContain('unknown property "extra"');

  });

  it('requires a desired visibility and scopes optional components to a mask', () => {
    const valid = { photo_id: 914, mask_id: 'm', hidden: false };
    expect(validateToolArgs('set_mask_visibility', valid)).toBeNull();
    expect(validateToolArgs('set_mask_visibility', { ...valid, tool_id: 't', hidden: true })).toBeNull();
    expect(validateToolArgs('set_mask_visibility', { photo_id: 914, mask_id: 'm' })).toContain('hidden');
    for (const [key, value] of Object.entries({ hidden: 'false', mask_id: '', tool_id: '', extra: 1 })) {
      expect(validateToolArgs('set_mask_visibility', { ...valid, [key]: value })).toContain(key);
    }
  });

  it('requires a photo, a mask id and a mode for invert_mask', () => {
    const valid = { photo_id: 914, mask_id: 'abc', mode: 'in_place' };
    expect(validateToolArgs('invert_mask', valid)).toBeNull();
    expect(validateToolArgs('invert_mask', { ...valid, mode: 'copy' })).toBeNull();
    expect(validateToolArgs('invert_mask', { photo_id: 914, mode: 'copy' })).toContain('mask_id');
    expect(validateToolArgs('invert_mask', { photo_id: 914, mask_id: 'abc' })).toContain('mode');
    expect(validateToolArgs('invert_mask', { ...valid, mode: 'toggle' })).toContain('mode');
    expect(validateToolArgs('invert_mask', { ...valid, mask_id: '' })).toContain('mask_id');
    expect(validateToolArgs('invert_mask', { ...valid, extra: 1 })).toContain('unknown property "extra"');
  });

  it('validates create_mask type and adjustment ranges', () => {
    expect(validateToolArgs('create_mask', { photo_id: 914, type: 'sky' })).toBeNull();
    expect(validateToolArgs('create_mask', { photo_id: '/a.dng', type: 'subject', adjustments: {} })).toBeNull();
    expect(validateToolArgs('create_mask', {
      photo_id: 914,
      type: 'background',
      adjustments: { exposure: -4, noise: 100, temperature: -100, tint: 12.5 },
    })).toBeNull();
    expect(validateToolArgs('create_mask', { photo_id: 914 })).toContain('type');
    expect(validateToolArgs('create_mask', { type: 'sky' })).toContain('photo_id');
    expect(validateToolArgs('create_mask', { photo_id: 914, type: 'people' })).toContain('parts');
    expect(validateToolArgs('create_mask', { photo_id: [914], type: 'sky' })).toContain('photo_id');
    expect(validateToolArgs('create_mask', {
      photo_id: 914,
      type: 'sky',
      adjustments: { exposure: 4.1 },
    })).toContain('adjustments.exposure');
    expect(validateToolArgs('create_mask', {
      photo_id: 914,
      type: 'sky',
      adjustments: { contrast: -101 },
    })).toContain('adjustments.contrast');
    expect(validateToolArgs('create_mask', {
      photo_id: 914,
      type: 'sky',
      adjustments: { exposure: '1' },
    })).toContain('adjustments.exposure');
    expect(validateToolArgs('create_mask', {
      photo_id: 914,
      type: 'sky',
      adjustments: { vibrance: 1 },
    })).toContain('unknown property "vibrance"');
  });

  it('validates create_mask_batch photo ids, type and adjustment ranges', () => {
    expect(validateToolArgs('create_mask_batch', { photo_ids: [914, '/a.dng'], type: 'sky' })).toBeNull();
    expect(validateToolArgs('create_mask_batch', {
      photo_ids: [914],
      type: 'subject',
      adjustments: { exposure: 0.7, noise: -100 },
    })).toBeNull();
    expect(validateToolArgs('create_mask_batch', { type: 'sky' })).toContain('photo_ids');
    expect(validateToolArgs('create_mask_batch', { photo_ids: [914] })).toContain('type');
    expect(validateToolArgs('create_mask_batch', { photo_ids: [], type: 'sky' })).toContain('photo_ids');
    expect(validateToolArgs('create_mask_batch', {
      photo_ids: Array.from({ length: 201 }, (_, index) => index + 1),
      type: 'sky',
    })).toContain('photo_ids');
    expect(validateToolArgs('create_mask_batch', {
      photo_ids: Array.from({ length: 200 }, (_, index) => index + 1),
      type: 'sky',
    })).toBeNull();
    expect(validateToolArgs('create_mask_batch', { photo_ids: [914], type: 'people' })).toContain('type');
    expect(validateToolArgs('create_mask_batch', { photo_ids: 914, type: 'sky' })).toContain('photo_ids');
    expect(validateToolArgs('create_mask_batch', {
      photo_ids: [914],
      type: 'sky',
      adjustments: { exposure: 4.1 },
    })).toContain('adjustments.exposure');
    expect(validateToolArgs('create_mask_batch', {
      photo_ids: [914],
      type: 'sky',
      adjustments: { vibrance: 1 },
    })).toContain('unknown property "vibrance"');
    expect(validateToolArgs('create_mask_batch', {
      photo_id: 914,
      photo_ids: [914],
      type: 'sky',
    })).toContain('unknown property "photo_id"');
  });

  it('validates set_mask_curves channels and point arrays', () => {
    const base = { photo_id: 914, mask_id: 'm-1' };
    expect(validateToolArgs('set_mask_curves', { ...base, curves: { main: [0, 0, 64, 48, 255, 255] } })).toBeNull();
    expect(validateToolArgs('set_mask_curves', {
      ...base,
      curves: { red: [0, 0, 255, 255], blue: [0, 10, 255, 255] },
    })).toBeNull();
    expect(validateToolArgs('set_mask_curves', base)).toContain('curves');
    expect(validateToolArgs('set_mask_curves', { ...base, curves: {} })).toContain('curves');
    expect(validateToolArgs('set_mask_curves', { ...base, curves: { alpha: [0, 0, 255, 255] } }))
      .toContain('unknown property "alpha"');
    expect(validateToolArgs('set_mask_curves', { ...base, curves: { main: [0, 0] } })).toContain('curves.main');
    expect(validateToolArgs('set_mask_curves', { ...base, curves: { main: [0, 0, 256, 255] } })).toContain('curves.main');
    expect(validateToolArgs('set_mask_curves', { ...base, curves: { main: [0, 0, 12.5, 255] } })).toContain('curves.main');
    expect(validateToolArgs('set_mask_curves', { photo_id: 914, curves: { main: [0, 0, 255, 255] } })).toContain('mask_id');
  });

  it('separates global Point Color requests from mask edits', () => {
    const photo = { photo_id: 1 };
    const args = { ...photo, action: 'update', index: 1, swatch: { HueShift: 0.3 } };
    expect(validateToolArgs('get_point_colors', photo)).toBeNull();
    expect(validateToolArgs('edit_point_colors', args)).toBeNull();
    expect(validateToolArgs('edit_point_colors', { ...args, mask_id: 'a' })).not.toBeNull();
    expect(validateToolArgs('edit_point_colors', { ...args, swatch: { HueShift: 2 } })).toContain('HueShift');
    expect(validateToolArgs('edit_point_colors', { ...args, index: 9 })).toContain('index');
    expect(validateToolArgs('edit_mask_point_colors', args)).toContain('mask_id');
  });

  it('validates edit_mask_point_colors actions, indexes and swatch fields', () => {
    const base = { photo_id: 914, mask_id: 'm-1' };
    const swatch = { SrcHue: 1.5, SrcSat: 0.4, SrcLum: 0.6, HueShift: -0.2 };
    expect(validateToolArgs('edit_mask_point_colors', { ...base, action: 'add', swatch })).toBeNull();
    expect(validateToolArgs('edit_mask_point_colors', {
      ...base,
      action: 'update',
      index: 2,
      swatch: { SatScale: 0.3, HueRange: { LowerNone: 0, LowerFull: 0.2, UpperFull: 0.6, UpperNone: 1 } },
    })).toBeNull();
    expect(validateToolArgs('edit_mask_point_colors', { ...base, action: 'delete', index: 1 })).toBeNull();
    expect(validateToolArgs('edit_mask_point_colors', { ...base, action: 'clear' })).toBeNull();
    expect(validateToolArgs('edit_mask_point_colors', base)).toContain('action');
    expect(validateToolArgs('edit_mask_point_colors', { ...base, action: 'rename' })).toContain('action');
    expect(validateToolArgs('edit_mask_point_colors', { ...base, action: 'delete', index: 0 })).toContain('index');
    expect(validateToolArgs('edit_mask_point_colors', { ...base, action: 'delete', index: 9 })).toContain('index');
    expect(validateToolArgs('edit_mask_point_colors', { ...base, action: 'delete', index: 1.5 })).toContain('index');
    expect(validateToolArgs('edit_mask_point_colors', {
      ...base,
      action: 'add',
      swatch: { ...swatch, SrcHue: 7 },
    })).toContain('swatch.SrcHue');
    expect(validateToolArgs('edit_mask_point_colors', {
      ...base,
      action: 'add',
      swatch: { ...swatch, Brightness: 1 },
    })).toContain('unknown property "Brightness"');
    expect(validateToolArgs('edit_mask_point_colors', {
      ...base,
      action: 'update',
      index: 1,
      swatch: { HueRange: { LowerNone: 0 } },
    })).toContain('swatch.HueRange');
  });

  it('validates combine_mask operation and type', () => {
    const valid = { photo_id: 914, mask_id: 'abc', operation: 'subtract', type: 'sky' };
    expect(validateToolArgs('combine_mask', valid)).toBeNull();
    expect(validateToolArgs('combine_mask', { ...valid, photo_id: '/a.dng', operation: 'add', type: 'background' })).toBeNull();
    expect(validateToolArgs('combine_mask', { ...valid, operation: 'intersect', type: 'subject' })).toBeNull();
    expect(validateToolArgs('combine_mask', { ...valid, operation: 'invert' })).toContain('operation');
    expect(validateToolArgs('combine_mask', { ...valid, type: 'people' })).toContain('type');
    expect(validateToolArgs('combine_mask', { ...valid, mask_id: '' })).toContain('mask_id');
    expect(validateToolArgs('combine_mask', { photo_id: 914, operation: 'add', type: 'sky' })).toContain('mask_id');
    expect(validateToolArgs('combine_mask', { photo_id: 914, mask_id: 'abc', type: 'sky' })).toContain('operation');
    expect(validateToolArgs('combine_mask', { photo_id: 914, mask_id: 'abc', operation: 'add' })).toContain('type');
    expect(validateToolArgs('combine_mask', { ...valid, adjustments: {} })).toContain('unknown property "adjustments"');
  });

  it('rejects a photo id that is neither a string nor a number', () => {
    const msg = validateToolArgs('get_photo_metadata', { photo_id: { nested: true } });

    expect(msg).toContain('Invalid arguments for get_photo_metadata');
    expect(msg).toContain('photo_id');
  });

  it('names a misspelled property instead of silently ignoring it', () => {
    const msg = validateToolArgs('search_photos', { not_a_real_filter: 1 });

    expect(msg).toContain('unknown property "not_a_real_filter"');
  });

  it('enforces documented ranges and types', () => {
    expect(validateToolArgs('set_rating_and_flag', { photo_ids: [914], rating: 99 })).toContain('rating');
    expect(validateToolArgs('set_rating_and_flag', { photo_ids: [914], rating: '3' })).toContain('rating');
    expect(validateToolArgs('search_photos', { limit: 'many' })).toContain('limit');
    expect(validateToolArgs('export_photos', {
      photo_ids: [914],
      destination: '/tmp',
      on_existing: 'ask',
    })).toContain('on_existing');
  });

  it('rejects a non-finite altitude that JSON would turn into null', () => {
    const base = { photo_ids: [914], latitude: 1, longitude: 1 };

    expect(validateToolArgs('set_gps', { ...base, altitude: Infinity })).toContain('altitude');
    expect(validateToolArgs('set_gps', { ...base, altitude: -Infinity })).toContain('altitude');
    expect(validateToolArgs('set_gps', { ...base, altitude: 8848 })).toBeNull();
    expect(validateToolArgs('set_gps', { ...base, clear_altitude: true })).toBeNull();
  });

  it('rejects a control character that would cut the .json path short', () => {
    expect(validateToolArgs('export_photo_metadata', { destination: '/u/.zshrc\u0000.json' })).toContain('destination');
    expect(validateToolArgs('export_photo_metadata', { destination: '/u/a\nb.json' })).toContain('destination');
    expect(validateToolArgs('export_photo_metadata', { destination: '/u/zdjęcia 東京.json' })).toBeNull();
  });

  it('requires scoped favorites and an explicit, unique approved selection', () => {
    const target = { name: 'Proofs', catalog_id: 'a'.repeat(64) };
    const preview = { ...target, filenames: '"A, B.jpg",C.jpg' };
    const manifest = [{ status: 'exported', id: '1', uuid: 'photo-1', path: '/proofs/A, B.jpg', bytes: 42 }];
    expect(validateToolArgs('preview_favorites', preview)).toContain('folder_path');
    expect(validateToolArgs('preview_favorites', { ...preview, manifest })).toBeNull();
    expect(validateToolArgs('preview_favorites', { ...preview, folder_path: '/shoot' })).toBeNull();
    expect(validateToolArgs('preview_favorites', { ...preview, manifest, approved_photo_ids: [1] })).toBeTruthy();
    const create = { ...target, preview_id: 'selection' };
    expect(validateToolArgs('create_favorites_collection', { ...create, approved_photo_ids: [1] })).toBeNull();
    for (const approved_photo_ids of [undefined, [], [1, 1], ['/path'], [0], [1.5]]) {
      expect(validateToolArgs('create_favorites_collection', { ...create, approved_photo_ids })).toBeTruthy();
    }
    expect(validateToolArgs('create_favorites_collection', { ...target, approved_photo_ids: [1] })).toBeTruthy();
  });

  it('bounds resolve_photo_ids file names', () => {
    const names = (n: number) => Array.from({ length: n }, (_, i) => `IMG_${i}.JPG`);

    expect(validateToolArgs('resolve_photo_ids', { file_names: names(5000) })).toBeNull();
    expect(validateToolArgs('resolve_photo_ids', { file_names: names(5001) })).toContain('file_names');
    expect(validateToolArgs('resolve_photo_ids', { file_names: [] })).toContain('file_names');
    expect(validateToolArgs('resolve_photo_ids', { file_names: [''] })).toContain('file_names');
    expect(validateToolArgs('resolve_photo_ids', {})).toContain('file_names');
    expect(validateToolArgs('resolve_photo_ids', {
      file_names: ['a.jpg'], folder_path: '/Photos/2026', include_subfolders: true, include_virtual_copies: true,
    })).toBeNull();
    expect(validateToolArgs('resolve_photo_ids', { file_names: ['a.jpg'], folder_path: '' })).toContain('folder_path');
  });

  it('bounds export_develop_settings photos and keys', () => {
    const ids = (n: number) => Array.from({ length: n }, (_, i) => i + 1);
    const base = { destination: '/u/develop.json' };

    expect(validateToolArgs('export_develop_settings', { ...base, photo_ids: ids(3000) })).toBeNull();
    expect(validateToolArgs('export_develop_settings', { ...base, photo_ids: ids(3001) })).toContain('photo_ids');
    expect(validateToolArgs('export_develop_settings', { ...base, photo_ids: [] })).toContain('photo_ids');
    expect(validateToolArgs('export_develop_settings', base)).toContain('photo_ids');
    expect(validateToolArgs('export_develop_settings', { ...base, photo_ids: [1], keys: ['Exposure2012', 'Tint'] }))
      .toBeNull();
    expect(validateToolArgs('export_develop_settings', { ...base, photo_ids: [1], keys: [] })).toContain('keys');
    expect(validateToolArgs('export_develop_settings', { ...base, photo_ids: [1], keys: ['Tint', 'Tint'] }))
      .toContain('keys');
    expect(validateToolArgs('export_develop_settings', { ...base, photo_ids: [1], keys: [''] })).toContain('keys');
    expect(validateToolArgs('export_develop_settings', { photo_ids: [1], destination: '/u/a\nb.json' }))
      .toContain('destination');
    expect(validateToolArgs('export_develop_settings', { photo_ids: [1], destination: '/u/a.txt' }))
      .toContain('destination');
  });

  it('accepts only pick, reject or none as a flag', () => {
    const base = { photo_ids: [914] };

    expect(validateToolArgs('set_rating_and_flag', { ...base, flag: 'pick' })).toBeNull();
    expect(validateToolArgs('set_rating_and_flag', { ...base, flag: 'none' })).toBeNull();
    expect(validateToolArgs('set_rating_and_flag', { ...base, flag: 'rejected' })).toContain('flag');
    expect(validateToolArgs('set_rating_and_flag', { ...base, flag: -1 })).toContain('flag');
  });

  it('accepts IPTC location strings and rejects other types or unknown fields', () => {
    const base = { photo_ids: [914] };

    expect(validateToolArgs('set_location', { ...base, city: 'Kansas City', iso_country_code: 'US' })).toBeNull();
    expect(validateToolArgs('set_location', { ...base, sublocation: '' })).toBeNull();
    expect(validateToolArgs('set_location', { ...base, city: 42 })).toContain('city');
    expect(validateToolArgs('set_location', { ...base, state: 'Missouri' })).toContain('state');
  });

  it('bounds the preview size', () => {
    expect(validateToolArgs('get_photo_preview', { photo_id: 914 })).toBeNull();
    expect(validateToolArgs('get_photo_preview', { photo_id: 914, size: 2048 })).toBeNull();
    expect(validateToolArgs('get_photo_preview', { photo_id: 914, size: 4096 })).toContain('size');
    expect(validateToolArgs('get_photo_preview', { photo_id: 914, size: '1024' })).toContain('size');
  });

  it('requires explicit photo IDs and one metadata preset selector', () => {
    const apply = (args: Record<string, unknown>) => validateToolArgs('apply_metadata_preset', args);
    const photo_ids = [42, '/a.jpg'];
    expect(apply({ photo_ids, preset_name: 'Studio' })).toBeNull();
    expect(apply({ photo_ids, preset_id: '/Studio.lrtemplate' })).toBeNull();
    expect(apply({ photo_ids })).not.toBeNull();
    expect(apply({ photo_ids, preset_id: 'a', preset_name: 'Studio' })).not.toBeNull();
    expect(apply({ photo_ids, preset_name: ' ' })).not.toBeNull();
    expect(apply({ photo_ids: [], preset_name: 'Studio' })).not.toBeNull();
    expect(apply({ preset_id: 'a' })).not.toBeNull();
    expect(validateToolArgs('list_metadata_presets', { path: '/Studio.lrtemplate' })).not.toBeNull();
  });

  it('import_photos accepts only UUID selectors for import presets', () => {
    const validate = (args: Record<string, unknown>) =>
      validateToolArgs('import_photos', { source_path: '/shoot', ...args });
    const metadata_preset_uuid = '7636F391-6AAA-4010-91CB-E6A8DE564583';
    const develop_preset_uuid = '19eb7aa99044abcb7e4f1a8e1ba3ef97';
    expect(validate({})).toBeNull();
    expect(validate({ metadata_preset_uuid, develop_preset_uuid, separate_jpegs: true })).toBeNull();
    for (const key of ['metadata_preset_uuid', 'develop_preset_uuid']) {
      for (const value of [false, null, '', 'Studio', '/preset.lrtemplate', 'x'.repeat(32), 'a'.repeat(31)]) {
        expect(validate({ [key]: value })).not.toBeNull();
      }
    }
    expect(validate({ preset_name: 'Studio' })).not.toBeNull();
  });

  it('set_metadata accepts text and rejects other types or unknown fields', () => {
    const base = { photo_ids: [914] };

    expect(validateToolArgs('set_metadata', { ...base, title: 'Dunluce Castle', caption: '' })).toBeNull();
    expect(validateToolArgs('set_metadata', { ...base, copyright_info_url: 'https://example.com', creator_url: '' })).toBeNull();
    expect(validateToolArgs('set_metadata', { ...base, copyright_status: 'copyrighted' })).toContain('copyright_status');
    expect(validateToolArgs('set_metadata', { ...base, title: 7 })).toContain('title');
    expect(validateToolArgs('set_metadata', { ...base, alt_text: 'A red barn', extended_description: '' })).toBeNull();
    expect(validateToolArgs('set_metadata', { ...base, alt_text: 5 })).toContain('alt_text');
    expect(validateToolArgs('set_metadata', { ...base, extended_description: false })).toContain('extended_description');
    expect(validateToolArgs('set_metadata', { ...base, artist: 'Jane' })).toContain('artist');
  });

  it('requires a non-empty keyword and new name to rename', () => {
    expect(validateToolArgs('rename_keyword', { keyword: 'Places|KC', new_name: 'Kansas City' })).toBeNull();
    expect(validateToolArgs('rename_keyword', { keyword: 'person' })).toContain("required property 'new_name'");
    expect(validateToolArgs('rename_keyword', { keyword: '', new_name: 'x' })).toContain('keyword');
  });

  it('requires a collection name to delete and nothing else', () => {
    expect(validateToolArgs('delete_collection', { collection_name: 'Temp' })).toBeNull();
    expect(validateToolArgs('delete_collection', {})).toContain("required property 'collection_name'");
    expect(validateToolArgs('delete_collection', { collection_name: 'Temp', photo_ids: [914] })).toContain('photo_ids');
  });

  it('takes either a full synonym list or synonyms to add and remove', () => {
    const keyword = 'Animals|Birds|白头鹀';
    expect(validateToolArgs('set_keyword_synonyms', { keyword, synonyms: ['Emberiza leucocephalos', 'Pine Bunting'] })).toBeNull();
    expect(validateToolArgs('set_keyword_synonyms', { keyword, synonyms: [] })).toBeNull();
    expect(validateToolArgs('set_keyword_synonyms', { keyword, add_synonyms: ['Pine Bunting'] })).toBeNull();
    expect(validateToolArgs('set_keyword_synonyms', { keyword, add_synonyms: ['a'], remove_synonyms: ['b'] })).toBeNull();
    expect(validateToolArgs('set_keyword_synonyms', { keyword })).not.toBeNull();
    expect(validateToolArgs('set_keyword_synonyms', { keyword, synonyms: ['a'], add_synonyms: ['b'] })).not.toBeNull();
    expect(validateToolArgs('set_keyword_synonyms', { keyword, add_synonyms: [] })).not.toBeNull();
    expect(validateToolArgs('set_keyword_synonyms', { keyword, synonyms: ['Pine, Bunting'] })).toContain('synonyms');
    expect(validateToolArgs('set_keyword_synonyms', { keyword, synonyms: [''] })).toContain('synonyms');
    expect(validateToolArgs('set_keyword_synonyms', { synonyms: ['a'] })).toContain("required property 'keyword'");
  });

  it('requires a collection set path to delete one, with an optional boolean delete_contents', () => {
    expect(validateToolArgs('delete_collection_set', { collection_set: 'Culling' })).toBeNull();
    expect(validateToolArgs('delete_collection_set', { collection_set: 'A / B', delete_contents: true })).toBeNull();
    expect(validateToolArgs('delete_collection_set', {})).toContain("required property 'collection_set'");
    expect(validateToolArgs('delete_collection_set', { collection_set: 'A', delete_contents: 'yes' })).toContain('delete_contents');
    expect(validateToolArgs('delete_collection_set', { collection_name: 'A' })).not.toBeNull();
  });

  it('requires a collection name to list its photos and pages with limit/offset', () => {
    expect(validateToolArgs('get_collection_photos', { collection_name: 'Trip', limit: 10, offset: 20 })).toBeNull();
    expect(validateToolArgs('get_collection_photos', { collection_name: 'Trip', include_revision: true })).toBeNull();
    expect(validateToolArgs('get_collection_photos', { collection_name: 'Trip', include_revision: 1 })).toContain('include_revision');
    expect(validateToolArgs('get_collection_photos', {})).toContain("required property 'collection_name'");
    expect(validateToolArgs('get_collection_photos', { collection_name: 'Trip', offset: -1 })).toContain('offset');
  });

  it('reports a missing required field', () => {
    const msg = validateToolArgs('set_rating_and_flag', { photo_ids: [914] });

    expect(msg).toContain("rating");
    expect(msg).toContain("flag");
  });

  it('treats missing arguments as an empty object', () => {
    expect(validateToolArgs('search_photos', undefined)).toBeNull();
    expect(validateToolArgs('set_rating_and_flag', undefined)).toContain('required property');
  });

  it('reports a violation that has no field path', () => {
    const msg = validateToolArgs('search_photos', 'not-an-object');

    expect(msg).toContain('Invalid arguments for search_photos');
    expect(msg).toContain('object');
  });

  it('leaves unknown tool names to the dispatcher', () => {
    expect(validateToolArgs('no_such_tool', { anything: true })).toBeNull();
  });
});

describe('tool handler argument validation', () => {
  const selectorCases: { name: string; valid: Record<string, unknown>[]; invalid: Record<string, unknown>[] }[] = [
    { name: 'set_ai_metadata',
      valid: [{ photo_ids: [914], score: 42 }, { photo_ids: [914], reason: '' },
        { photo_ids: [914], score: '', reason: 'clear score' }],
      invalid: [{ photo_ids: [914] }, { photo_ids: [914], score: 101 }, { photo_ids: [914], reason: false }] },
    { name: 'get_smart_collection_rules',
      valid: [{ collection_name: 'Trips / City' }],
      invalid: [{}, { collection_name: ' ' }, { collection_name: 'City', rating: 1 }] },
    { name: 'set_smart_collection_rules',
      valid: [{ collection_name: 'City', filters: { rating: 0, edited: false } },
        { collection_name: 'Trips / City', filters: { keywords: ['Trip', 'City'], color_label: 'red' } }],
      invalid: [{ filters: { rating: 1 } }, { collection_name: 'City' },
        ...[{}, { rating: 1.5 }, { rating: 1, limit: 50 }, { flag: 'yes' }, { filename: ' ' },
          { keywords: [''] }, { iso: 0 }, { combine: 'union' }].map(filters => ({ collection_name: 'City', filters }))] },
    { name: 'rename_collection',
      valid: [{ collection_name: 'Trips / City', new_name: 'Old town' }],
      invalid: [{ collection_name: 'City' }, { new_name: 'City' }, { collection_name: ' ', new_name: 'X' },
        ...['', ' ', 'New / City', ' Name', 'City/'].map(new_name => ({ collection_name: 'City', new_name }))] },
    { name: 'move_collection',
      valid: [{ collection_name: 'City', parent: 'Trips / 2026' }, { collection_name: 'A / B', to_root: true }],
      invalid: [{ parent: 'Trips' }, { collection_name: 'City' }, { collection_name: 'City', parent: ' ' },
        { collection_name: 'City', to_root: false }, { collection_name: 'City', parent: 'Trips', to_root: true }] },
    { name: 'create_smart_collection',
      valid: [{ name: 'Rated', rating: 3 }, { name: 'Camera', camera: 'Camera', edited: false }],
      invalid: [{ name: 'Empty' }, { name: 'Bad', rating: 6 }, { name: 'Bad', edited: 'true' }] },
    ...['get_develop_preset', 'export_develop_preset', 'apply_develop_preset'].map(name => {
      const common = name === 'apply_develop_preset' ? { photo_ids: [914] }
        : name === 'export_develop_preset' ? { destination_dir: '/tmp/presets' } : {};
      return { name,
        valid: [{ ...common, preset_uuid: 'uuid' }, { ...common, preset_name: 'name' },
          { ...common, preset_uuid: 'uuid', preset_name: 'name', preset_scope: 'plugin' }],
        invalid: [common, { ...common, preset_uuid: 123 }, { ...common, preset_name: 'name', preset_scope: 'unknown' }] };
    }),
    { name: 'apply_auto_adjustments',
      valid: [{ photo_ids: [914], tone: true }, { photo_ids: [914], white_balance: true },
        { photo_ids: [914], tone: true, white_balance: true }],
      invalid: [{ photo_ids: [914] }, { photo_ids: [914], tone: false, white_balance: false },
        { photo_ids: [914], tone: 'true' }] },
    { name: 'delete_masks',
      valid: [{ photo_id: 914, mask_ids: ['mask'] }, { photo_id: 914, tool_ids: ['tool'] }, { photo_id: 914, all: true }],
      invalid: [{ photo_id: 914 }, { photo_id: 914, mask_ids: ['mask'], all: true },
        { photo_id: 914, mask_ids: ['mask'], tool_ids: ['tool'] }, { photo_id: 914, all: false },
        { photo_id: 914, mask_ids: [123] }] },
  ];

  it.each(selectorCases)('keeps private selector validation before dispatch for $name', async ({ name, valid, invalid }) => {
    const call = jest.fn((_action: string, _params: unknown) => Promise.resolve({ id: 'fake', result: { ok: true } }));
    const handler = createCallToolHandler({ dispatcher: { call }, isReady: () => true });
    for (const args of valid) {
      call.mockClear();
      const result = await handler(name, args);
      expect(result.isError).toBeUndefined();
      expect(call).toHaveBeenCalledTimes(1);
      expect(call).toHaveBeenCalledWith(name, args);
    }
    for (const args of [...invalid, ...valid.map(args => ({ ...args, unknown_field: true }))]) {
      call.mockClear();
      const result = await handler(name, args);
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toContain(`Invalid arguments for ${name}`);
      expect(call).not.toHaveBeenCalled();
    }
  });

  it('fails before touching Lightroom', async () => {
    const call = jest.fn((_action: string, _params: unknown) =>
      Promise.resolve({ id: 'req_1', result: {} }));
    const handler = createCallToolHandler({ dispatcher: { call }, isReady: () => true });

    const res = await handler('get_photo_metadata', { photo_id: { nested: true } });

    expect(res.isError).toBe(true);
    expect(res.content[0].text).toContain('Invalid arguments');
    expect(call).not.toHaveBeenCalled();
  });

  it('rejects unknown metadata sections before touching Lightroom', async () => {
    const call = jest.fn((_action: string, _params: unknown) =>
      Promise.resolve({ id: 'req_1', result: {} }));
    const handler = createCallToolHandler({ dispatcher: { call }, isReady: () => true });

    const res = await handler('get_photo_metadata', { photo_id: 914, sections: ['unknown'] });

    expect(res.isError).toBe(true);
    expect(res.content[0].text).toContain('Invalid arguments for get_photo_metadata');
    expect(res.content[0].text).toContain('sections');
    expect(call).not.toHaveBeenCalled();
  });

  it('lets a valid call through', async () => {
    const call = jest.fn((_action: string, _params: unknown) =>
      Promise.resolve({ id: 'req_1', result: { ok: true } }));
    const handler = createCallToolHandler({ dispatcher: { call }, isReady: () => true });

    const res = await handler('get_photo_metadata', { photo_id: 914 });

    expect(res.isError).toBeUndefined();
    expect(call).toHaveBeenCalledWith('get_photo_metadata', { photo_id: 914 });
  });
});

describe('validation error summary', () => {
  const strokeOf = (points: Array<{ x: number; y: number }>) => ({ photo_id: 1, strokes: [{ points }] });

  it('names one problem repeated across many items once, with its count and first fields', () => {
    const points = Array.from({ length: 1000 }, (_, i) => ({ x: 100 + i, y: 0.5 }));
    const message = validateToolArgs('create_brush_mask', strokeOf(points));
    expect(message).toBe('Invalid arguments for create_brush_mask: strokes.*.points.*.x must be <= 1 in 1000 items'
      + ' (first: strokes.0.points.0.x, strokes.0.points.1.x, strokes.0.points.2.x)');
  });

  it('still lists every distinct problem and up to three repeats by field', () => {
    const points = [{ x: 2, y: 0.5 }, { x: 0.5, y: -1 }, { x: 3, y: 0.5 }, { x: 0.5, y: 0.5 }, { x: 4, y: 0.5 }];
    const message = validateToolArgs('create_brush_mask', strokeOf(points));
    expect(message).toBe('Invalid arguments for create_brush_mask: strokes.0.points.0.x must be <= 1;'
      + ' strokes.0.points.2.x must be <= 1; strokes.0.points.4.x must be <= 1; strokes.0.points.1.y must be >= 0');
  });

  it('refuses NaN and Infinity in any number field without a published maximum', () => {
    expect(validateToolArgs('search_photos', { iso: Infinity })).toContain('iso');
    expect(validateToolArgs('create_brush_mask', strokeOf([{ x: Infinity, y: 0.5 }]))).toContain('strokes.0.points.0.x');
    expect(validateToolArgs('create_brush_mask', strokeOf([{ x: NaN, y: 0.5 }]))).toContain('strokes.0.points.0.x');
  });
});

describe('batch and filter arguments', () => {
  const guides = [{ start: { x: 0.1, y: 0.1 }, end: { x: 0.1, y: 0.9 } }, { start: { x: 0.9, y: 0.1 }, end: { x: 0.9, y: 0.9 } }];

  it('takes set_upright_guides as photo_id and guides, or as items, never both', () => {
    expect(validateToolArgs('set_upright_guides', { photo_id: 1, guides })).toBeNull();
    expect(validateToolArgs('set_upright_guides', { items: [{ photo_id: 1, guides }, { photo_id: '/a.arw', guides }] })).toBeNull();
    expect(validateToolArgs('set_upright_guides', { items: [{ photo_id: 1, guides }], photo_id: 1 }))
      .toContain('provide photo_id and guides, or items, not both');
    expect(validateToolArgs('set_upright_guides', { photo_id: 1 })).toContain('photo_id and guides are both required');
    expect(validateToolArgs('set_upright_guides', {})).toContain('not both');
    expect(validateToolArgs('set_upright_guides', { items: [] })).toContain('items');
    expect(validateToolArgs('set_upright_guides', { items: [{ photo_id: 1, guides: [guides[0]] }] })).toContain('items.0.guides');
    expect(validateToolArgs('set_upright_guides', { items: Array.from({ length: 51 }, () => ({ photo_id: 1, guides })) }))
      .toContain('items');
  });

  it('accepts named develop groups only', () => {
    expect(validateToolArgs('get_photo_metadata', { photo_ids: [1, 2], develop_groups: ['transform', 'crop', 'upright'] })).toBeNull();
    expect(validateToolArgs('get_photo_metadata', { photo_id: 1, develop_groups: ['curves'] })).toContain('develop_groups');
    expect(validateToolArgs('get_photo_metadata', { photo_id: 1, develop_groups: [] })).toContain('develop_groups');
  });
});

it('requires exactly one explicit, bounded set of local IDs to update AI settings', () => {
  expect(validateToolArgs('update_ai_settings', { photo_id: 42, dry_run: true })).toBeNull();
  expect(validateToolArgs('update_ai_settings', { photo_id: 42 })).toBeNull();
  expect(validateToolArgs('update_ai_settings', { photo_ids: [42, 42, 2147483647], dry_run: true })).toBeNull();
  expect(validateToolArgs('update_ai_settings', { photo_ids: Array(100).fill(1) })).toBeNull();
  for (const bad of [{}, { photo_ids: [] }, { photo_id: 1, photo_ids: [42] }, { photo_ids: Array(101).fill(1) },
    ...[0, 1.5, 2147483648, '42', '/photo.raw', null].map(id => ({ photo_ids: [42, id] })),
    { photo_id: '/photo.raw' }, { photo_id: '42' },
    { photo_id: -1 }, { photo_id: 1.5 }, { photo_id: 0 }, { photo_id: 42, dry_run: 'yes' },
    { photo_id: 42, all: true }]) {
    expect(validateToolArgs('update_ai_settings', bad)).not.toBeNull();
  }
});
