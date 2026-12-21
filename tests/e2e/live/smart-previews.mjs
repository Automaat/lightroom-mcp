#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";

const { catalogPath, marker, session } = await openLiveSession();

async function call(name, args) {
  assert.equal(requireThrowawayCatalog(), catalogPath);
  return (await session.toolOrThrow(name, args)).data;
}

try {
  // Lightroom records /var, even when lsof reports its /private/var alias.
  const dir = fs.mkdtempSync(path.join(path.dirname(catalogPath), "smart-previews-"));
  const file = path.join(dir, "test.jpg").replace(/^\/private\/var\//, "/var/");
  const source = marker.fixtures.wide_plain.path;
  fs.copyFileSync(source, file, fs.constants.COPYFILE_EXCL);
  assert.equal((await call("import_photos", { source_path: file })).imported, 1);
  const target = { photo_ids: [file] };
  const availability = async () => (await call("get_photo_metadata", {
    photo_id: file, sections: ["availability"],
  })).availability;
  const build = async () => (await call("build_smart_previews", target)).results[0].status;
  const remove = async () => (await call("remove_smart_previews", { ...target, confirm: true })).results[0].status;

  const before = await availability();
  assert.equal(before.original, "online");
  assert.equal(before.smartPreview, "absent");
  assert.equal(await build(), "created");
  const preview = (await availability()).smartPreviewInfo;
  assert.equal(fs.statSync(preview.smartPreviewPath).size, preview.smartPreviewSize);
  assert.equal(requireThrowawayCatalog(), catalogPath);
  assert.equal((await session.tool("remove_smart_previews", target)).isError, true);
  fs.renameSync(file, file + ".offline");
  try {
    const offline = await availability();
    assert.equal(offline.original, "offline");
    assert.equal(offline.smartPreview, "present");
    assert.equal(await build(), "existed");
    assert.equal(await remove(), "deleted");
    assert.equal((await availability()).smartPreview, "absent");
    assert.equal(await build(), "offline");
    assert.equal(await remove(), "absent");
  } finally {
    fs.renameSync(file + ".offline", file);
  }
  assert.equal((await availability()).original, "online");
  assert.deepEqual(fs.readFileSync(file), fs.readFileSync(source));
  console.log("Smart Preview creation, offline access, confirmed removal and original restoration passed");
} finally {
  await session.stop();
}
