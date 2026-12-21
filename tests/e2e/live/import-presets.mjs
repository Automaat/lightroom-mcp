#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";

const { catalogPath, marker, session } = await openLiveSession();
async function call(tool, args = {}) {
  assert.equal(requireThrowawayCatalog(), catalogPath);
  return (await session.toolOrThrow(tool, args)).data;
}

try {
  const metadata_preset_uuid = "7636F391-6AAA-4010-91CB-E6A8DE564583";
  const metadata = (await call("list_metadata_presets")).presets.find((p) => p.name === "LRMCP-583-au6de8");
  assert.equal(metadata?.id, metadata_preset_uuid);
  const { presets } = await call("list_develop_presets", { query: "LRMCP-584" });
  assert.equal(presets.length, 1);
  const develop_preset_uuid = presets[0].uuid;
  const preset = await call("get_develop_preset", { preset_uuid: develop_preset_uuid });
  assert.deepEqual(fs.readFileSync(preset.file), fs.readFileSync(new URL("./LRMCP-584.xmp", import.meta.url)));

  // Lightroom stores /var even when lsof reports the catalog under /private/var.
  const dir = fs.mkdtempSync(path.join(path.dirname(catalogPath), "import-presets-")).replace(/^\/private\/var\//, "/var/");
  const copy = (key, name) => {
    const file = path.join(dir, name);
    fs.copyFileSync(marker.fixtures[key].path, file, fs.constants.COPYFILE_EXCL);
    return file;
  };
  const read = (photo_id) => call("get_photo_metadata", { photo_id, sections: ["developSettings"] });
  const existing = copy("wide_plain", "existing.jpg");
  assert.equal((await call("import_photos", { source_path: existing })).imported, 1);
  const before = await read(existing);
  const jpeg = copy("wide_plain", "new.jpg");
  const raw = copy("arw_12bit", "pair.ARW");
  copy("wide_plain", "pair.jpg");
  fs.writeFileSync(path.join(dir, "skip.txt"), "skip");
  const collection_name = path.basename(dir);
  await call("create_collection", { name: collection_name });
  try {
    const args = { source_path: dir, collection_name, metadata_preset_uuid, develop_preset_uuid };
    for (const key of ["metadata_preset_uuid", "develop_preset_uuid"]) {
      assert.equal(requireThrowawayCatalog(), catalogPath);
      const bad = await session.tool("import_photos", { ...args, [key]: "0".repeat(32) });
      assert.equal(bad.isError, true);
      assert.match(bad.text, /preset not found/i);
    }
    const result = await call("import_photos", args);
    assert.equal(result.imported, 2, JSON.stringify(result));
    assert.equal(result.already_in_catalog, 1);
    assert.equal(result.skipped_sidecar_jpegs, 1);
    assert.equal(result.skipped, 1);
    assert.equal((await call("get_collection_photos", { collection_name })).photos.length, 3);
    for (const file of [jpeg, raw]) {
      const photo = await read(file);
      console.log(path.basename(file), photo.copyright.notice, photo.developSettings.exposure);
      assert.equal(photo.copyright.notice, "LRMCP 583 test copyright", file);
      assert.equal(photo.developSettings.exposure, 1.25, file);
    }
    const after = await read(existing);
    assert.deepEqual(after.copyright, before.copyright);
    assert.deepEqual(after.developSettings, before.developSettings);
    const metadataOnly = copy("wide_plain", "metadata.jpg");
    const developOnly = copy("wide_plain", "develop.jpg");
    await call("import_photos", { source_path: metadataOnly, metadata_preset_uuid });
    await call("import_photos", { source_path: developOnly, develop_preset_uuid });
    const rights = await read(metadataOnly);
    const adjusted = await read(developOnly);
    assert.equal(rights.copyright.notice, "LRMCP 583 test copyright");
    assert.equal(rights.developSettings.exposure, before.developSettings.exposure);
    assert.deepEqual(adjusted.copyright, before.copyright);
    assert.equal(adjusted.developSettings.exposure, 1.25);
    console.log("Import presets passed separately and together, including sidecar, existing photo and collection");
  } finally {
    await call("delete_collection", { collection_name });
  }
} finally {
  await session.stop();
}
