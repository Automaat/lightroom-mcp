#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";

const name = "LRMCP-583-au6de8";
const uuid = "7636F391-6AAA-4010-91CB-E6A8DE564583";
const { catalogPath, marker, session } = await openLiveSession();

async function call(tool, args = {}) {
  assert.equal(requireThrowawayCatalog(), catalogPath);
  return (await session.toolOrThrow(tool, args)).data;
}

try {
  const { presets } = await call("list_metadata_presets");
  const preset = presets.find((p) => p.name === name);
  assert.ok(preset, "Install the live test metadata preset before starting Lightroom");
  if (preset.id !== uuid) {
    assert.equal(path.basename(preset.id), name + ".lrtemplate");
    assert.deepEqual(fs.readFileSync(preset.id), fs.readFileSync(new URL("./" + name + ".lrtemplate", import.meta.url)));
  }

  const dir = fs.mkdtempSync(path.join(path.dirname(catalogPath), "metadata-presets-"));
  const file = path.join(dir, "test.jpg").replace(/^\/private\/var\//, "/var/");
  fs.copyFileSync(marker.fixtures.wide_plain.path, file, fs.constants.COPYFILE_EXCL);
  assert.equal((await call("import_photos", { source_path: file })).imported, 1);
  const read = () => call("get_photo_metadata", { photo_id: file });
  const photo_ids = [(await read()).id];
  const reset = { photo_ids, title: "Keep title", caption: "Keep caption", copyright: "Before" };
  for (const selector of [{ preset_name: name }, { preset_id: preset.id }]) {
    await call("set_metadata", reset);
    assert.equal(requireThrowawayCatalog(), catalogPath);
    const rejected = await session.tool("apply_metadata_preset", { photo_ids, preset_name: name + "-missing" });
    assert.equal(rejected.isError, true);
    assert.match(rejected.text, /preset not found/i);
    assert.equal((await read()).copyright.notice, "Before");
    const result = await call("apply_metadata_preset", { photo_ids, ...selector });
    assert.equal(result.applied, 1);
    const after = await read();
    assert.equal(after.copyright.notice, "LRMCP 583 test copyright");
    assert.equal(after.copyright.creator, "LRMCP 583 test author");
    assert.equal(after.title, reset.title);
    assert.equal(after.caption, reset.caption);
  }
  console.log("Metadata preset name, ID, missing preset and unaffected fields passed");
} finally {
  await session.stop();
}
