#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { batchFileName } from "./lib/batch.mjs";
import { readFlushedSettings, storedMaskGroups } from "./lib/catalog-db.mjs";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { runtime } from "./lib/compatibility.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";
import { GENERATED_DIR } from "./lib/paths.mjs";
import { bandDeltas, decodeJpegBase64, maxLuminanceDifference } from "./lib/preview.mjs";

const preset_name = process.argv[2] ?? "";
assert.match(preset_name, /^LRMCP-589-[a-zA-Z0-9-]+$/);
const ports = [process.env.LIGHTROOM_MCP_REQUEST_PORT, process.env.LIGHTROOM_MCP_RESPONSE_PORT].map(Number);
assert.ok(ports.every(p => Number.isInteger(p) && p > 0 && p <= 65535 && ![58763, 58764].includes(p)));
assert.notEqual(...ports);
const { catalogPath, session } = await openLiveSession();

async function call(name, args, options) {
  assert.equal(requireThrowawayCatalog(), catalogPath);
  const info = (await session.toolOrThrow("get_catalog_info")).data;
  assert.equal(fs.realpathSync(info.path), fs.realpathSync(catalogPath));
  if (name === "get_catalog_info") return info;
  return (await session.toolOrThrow(name, args, options)).data;
}

function digest(groups) {
  const masks = groups.flatMap(group => group.CorrectionMasks).filter(mask => mask.What === "Mask/Image");
  assert.equal(masks.length, 1, "expected one Select Sky component");
  assert.equal(masks[0].ErrorReason ?? 0, 0);
  return masks[0].MaskDigest || null;
}

try {
  console.log(runtime(await call("get_catalog_info")));
  const preset = await call("get_develop_preset", { preset_name, preset_scope: "lightroom" });
  assert.equal(preset.name, preset_name);
  assert.ok(preset.uuid);
  const supplied = digest(preset.settings.MaskGroupBasedCorrections);
  const xmp = fs.readFileSync(preset.file, "utf8");
  console.log({ xmpHasDigestField: xmp.includes("MaskDigest"), sdkHasDigest: Boolean(supplied) });

  const dir = fs.mkdtempSync(path.join(path.dirname(catalogPath), "ai-589-")).replace(/^\/private\/var\//, "/var/");
  // Two identical cached previews can both be stale, even after switching photos.
  async function render(id, stage) {
    const destination = path.join(dir, stage + "-" + id);
    const result = await call("export_photos", { photo_ids: [id], destination, format: "jpeg", quality: 95 });
    assert.equal(result.exported, 1);
    const files = fs.readdirSync(destination).filter(file => /\.jpe?g$/i.test(file));
    assert.equal(files.length, 1);
    return decodeJpegBase64(fs.readFileSync(path.join(destination, files[0]), "base64"));
  }
  const sources = [0, 1].map(i => path.join(GENERATED_DIR, "batch", batchFileName(i)));
  assert.ok(!fs.readFileSync(sources[0]).equals(fs.readFileSync(sources[1])));
  const photo_ids = [];
  const before = [];
  for (const source of sources) {
    const file = path.join(dir, path.basename(source));
    fs.copyFileSync(source, file, fs.constants.COPYFILE_EXCL);
    assert.equal((await call("import_photos", { source_path: file })).imported, 1);
    const photo = await call("get_photo_metadata", { photo_id: file, include_path: true });
    assert.equal(fs.realpathSync(photo.path), fs.realpathSync(file));
    assert.ok(!photo.isVirtualCopy);
    photo_ids.push(Number(photo.id));
    before.push(await render(photo.id, "before"));
  }
  assert.equal(new Set(photo_ids).size, 2);
  const applied = await call("apply_develop_preset", { preset_uuid: preset.uuid, photo_ids });
  assert.deepEqual(applied.ai_updated_ids, photo_ids);
  const presetPixels = [];
  async function observe(stage) {
    const saved = [];
    for (const [i, id] of photo_ids.entries()) {
      const row = await readFlushedSettings(session, id, photo_ids[1 - i]);
      const value = digest(storedMaskGroups(row.text));
      assert.ok(value, "missing saved digest");
      saved.push(value);
      const after = await render(id, stage);
      if (stage === "preset") presetPixels.push(after);
      else console.log({ crop: i + 1, batchDelta: maxLuminanceDifference(presetPixels[i], after, 1) });
      const { rows, columns } = bandDeltas(before[i], after);
      console.log({ stage, crop: i + 1, matchesPreset: supplied ? supplied === value : null, rows, columns });
      assert.ok(Math.min(...rows) < -0.02, "no visible darkening, inspect the exported sky");
    }
    console.log({ stage, sameDigestAcrossCrops: saved[0] === saved[1] });
    return saved;
  }
  const first = await observe("preset");
  const preview = await call("update_ai_settings", { photo_ids, dry_run: true });
  assert.deepEqual(preview.results.map(item => item.ai_components), [1, 1]);
  const progress = [];
  const batch = await call("update_ai_settings", { photo_ids }, { onProgress: p => progress.push(p.progress) });
  assert.deepEqual(batch.ai_updated_ids, photo_ids);
  assert.deepEqual(progress, [1, 2]);
  const second = await observe("batch");
  console.log({ retainedDigest: first.map((value, i) => value === second[i]) });
} finally {
  await session.stop();
}
