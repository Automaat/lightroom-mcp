#!/usr/bin/env node
import assert from "node:assert/strict";
import { realpathSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { ORIENTATIONS, classifyOrientation, sampleCorners } from "./lib/patterns.mjs";
import { fetchStablePixels, SETTLE_MS } from "./lib/preview.mjs";

const ports = [process.env.LIGHTROOM_MCP_REQUEST_PORT, process.env.LIGHTROOM_MCP_RESPONSE_PORT].map(Number);
assert.ok(ports.every(p => Number.isInteger(p) && p > 0 && p <= 65535 && ![58763, 58764].includes(p)));
assert.notEqual(...ports);
const { catalogPath, marker, session } = await openLiveSession();
const right = [6, 7, 8, 5, 2, 3, 4, 1];
const call = async (name, args) => (await session.toolOrThrow(name, args)).data;

async function rotate(photo_ids, direction) {
  assert.equal(requireThrowawayCatalog(), catalogPath);
  assert.equal(realpathSync((await call("get_catalog_info")).path), realpathSync(catalogPath));
  return call("rotate_photos", { photo_ids, direction });
}

async function selection() {
  const { count, photos } = await call("get_selected_photos");
  assert.equal(count, photos.length);
  return photos.map(photo => photo.id);
}

async function checkPreviews(ids, expected) {
  await sleep(SETTLE_MS);
  for (const [i, id] of ids.entries()) {
    const pixels = await fetchStablePixels(session, id);
    const shown = classifyOrientation(sampleCorners(pixels));
    assert.equal(shown.orientation, expected[i], `orient_${i + 1} displayed corners`);
    assert.equal(pixels.h > pixels.w, expected[i] >= 5);
  }
}

try {
  const ids = ORIENTATIONS.map(n => requireFixtureId(marker, `orient_${n}`));
  const metadata = async () => (await call("get_photo_metadata", {
    photo_ids: ids, sections: ["developSettings"],
  })).photos;
  const original = await metadata();
  assert.equal(original.length, ids.length);
  for (const [i, photo] of original.entries()) {
    assert.equal(photo.filename, `orient_${i + 1}.jpg`);
    assert.equal(realpathSync(photo.path), realpathSync(marker.fixtures[`orient_${i + 1}`].path));
    assert.equal(photo.isVirtualCopy, false);
  }
  const edits = original.map(photo => photo.developSettings);
  const selected = await selection();
  await checkPreviews(ids, ORIENTATIONS);
  // Each half serves as an unrequested control for the other half.
  for (const targets of [ids.slice(0, 4), ids.slice(4)]) {
    const turn = await rotate([...targets, targets[0]], "right");
    try {
      assert.equal(turn.success, true);
      assert.deepEqual(turn.results.map(row => row.status), [...targets.map(() => "rotated"), "duplicate"]);
      assert.deepEqual(await selection(), selected);
      assert.deepEqual((await metadata()).map(photo => photo.developSettings), edits);
      await checkPreviews(ids, ids.map((id, i) => targets.includes(id) ? right[i] : ORIENTATIONS[i]));
    } finally {
      const changed = targets.filter((_, i) => turn.results[i]?.status === "rotated");
      if (changed.length) assert.equal((await rotate(changed, "left")).success, true);
    }
    await checkPreviews(ids, ORIENTATIONS);
    assert.deepEqual(await selection(), selected);
    assert.deepEqual((await metadata()).map(photo => photo.developSettings), edits);
  }
  console.log("Verified both turns, displayed corners, edits and selection for all eight orientations.");
} finally {
  await session.stop();
}
