#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { randomUUID } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";

const { catalogPath, marker, session } = await openLiveSession();
const guard = () => assert.equal(requireThrowawayCatalog(), catalogPath);
const root = path.join(path.dirname(catalogPath), "compare-" + randomUUID());
const file = path.join(root, randomUUID() + ".png");
const hidden = file + ".offline";
const variants = [
  { label: "Dark", settings: { Exposure2012: -1 } },
  { label: "Light", settings: { Exposure2012: 1 } },
];
const regions = [{ name: "Center", x: 0.25, y: 0.25, width: 0.5, height: 0.5 }];
let id;
let safeToRemove = false;
const tool = async (name, args) => (await session.toolOrThrow(name, args)).data;
const metadata = () => tool("get_photo_metadata", { photo_id: id, sections: ["developSettings"] });
const selection = async () => (await tool("get_selected_photos", {})).photos.map(p => p.id);
const compare = options => {
  guard();
  return session.tool("compare_edits", { photo_id: id, variants, regions }, options);
};

async function successful() {
  const { data, image, isError, text } = await compare();
  assert.equal(isError, false, text);
  assert.equal(data.complete, true, text);
  assert.equal(data.view_restored, true);
  assert.equal(image?.mimeType, "image/jpeg");
  assert.deepEqual(data.tiles.map(t => [t.tile, t.label]), [[1, "Baseline"], [2, "Dark"], [3, "Light"]]);
  assert.deepEqual(data.tiles.slice(1).map(t => t.settings), variants.map(v => v.settings));
  assert.equal(data.cleanup.length, 3);
  assert.ok(data.cleanup.every(c => c.removed && !c.render_folder));
  assert.ok(data.tiles.every(t => t.rendered_by === "export" && t.freshness === "at_render"));
  const [base, dark, light] = data.tiles.map(t => t.stats.regions[0].lightness);
  assert.ok(dark < base && base < light, JSON.stringify({ dark, base, light }));
  return base;
}

try {
  guard();
  fs.mkdirSync(root);
  fs.copyFileSync(marker.fixtures.chart80.path, file, fs.constants.COPYFILE_EXCL);
  assert.equal((await tool("import_photos", { source_path: file })).imported, 1);
  const found = await tool("search_photos", { filename: path.basename(file), include_path: true });
  assert.equal(found.photos.length, 1);
  assert.equal(fs.realpathSync(found.photos[0].path), fs.realpathSync(file));
  id = found.photos[0].id;
  assert.equal((await metadata()).isVirtualCopy, false);
  const selected = await selection();
  const original = await successful();
  // Prime the cache, then compare immediately after a verified edit.
  await session.toolOrThrow("get_photo_preview", { photo_id: id, size: 512 });
  guard();
  const edit = await tool("set_develop_settings", { photo_id: id, settings: { Exposure2012: 0.5 }, verify: true });
  assert.equal(edit.success, true);
  const before = await metadata();
  const unchanged = async () => {
    const after = await metadata();
    assert.deepEqual(after.developSettings, before.developSettings);
    assert.deepEqual(after.virtualCopy?.copyIds ?? [], []);
    assert.deepEqual(await selection(), selected);
  };
  assert.ok(await successful() > original, "baseline still shows the primed edit");
  await unchanged();

  guard();
  fs.renameSync(file, hidden);
  try {
    const missing = await compare();
    assert.equal(missing.isError, true);
    assert.match(missing.text, /original file unavailable/i);
  } finally {
    fs.renameSync(hidden, file);
  }
  await unchanged();

  // Move only this run's PNG after the first export, past the online preflight.
  let moved = false;
  try {
    const failed = await compare({ onProgress({ progress }) {
      if (progress === 1 && !moved) {
        fs.renameSync(file, hidden);
        moved = true;
      }
    } });
    assert.ok(moved);
    assert.equal(failed.data.complete, false, failed.text);
    assert.match(failed.data.error, /render|export/i);
    assert.ok(failed.data.cleanup.every(c => c.removed && !c.render_folder));
  } finally {
    if (moved) fs.renameSync(hidden, file);
  }
  await unchanged();
  await successful();

  const log = path.join(os.homedir(), "Documents", "LrClassicLogs", "LightroomMCP.log");
  const offset = fs.statSync(log).size;
  const controller = new AbortController();
  await assert.rejects(compare({ signal: controller.signal, onProgress({ progress }) {
    if (progress === 1) controller.abort();
  } }), /Request cancelled/);
  // Client cancellation returns before Lightroom's cleanup. A later successful
  // comparison must first acquire the same exclusive Develop session.
  const deadline = Date.now() + 60_000;
  for (;;) {
    const retry = await compare();
    if (!retry.isError) {
      assert.equal(retry.data.complete, true, retry.text);
      break;
    }
    assert.match(retry.text, /compare_edits is already running/);
    assert.ok(Date.now() < deadline, "comparison did not release its session");
    await sleep(500);
  }
  await unchanged();
  const events = fs.readFileSync(log).subarray(offset).toString();
  assert.match(events, /compare_edits cancelled after [12] of 3 copies/);
  safeToRemove = true;
  console.log("Passed comparison, stale-cache, missing-original, failed-render and cancellation checks");
} finally {
  try {
    if (safeToRemove) {
      guard();
      const last = await metadata();
      assert.equal(fs.realpathSync(last.path), fs.realpathSync(file));
      assert.deepEqual(last.virtualCopy?.copyIds ?? [], []);
      const removed = await tool("remove_photos_from_catalog", { photo_ids: [id], confirm: true });
      assert.equal(removed.removed, 1);
      fs.unlinkSync(file);
      fs.rmdirSync(root);
    } else {
      console.error("Inspect the disposable comparison source before cleanup:", id, file);
    }
  } finally {
    await session.stop();
  }
}
