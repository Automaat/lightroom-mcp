#!/usr/bin/env node
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";

const { session, marker } = await openLiveSession();
const call = async (tool, args) => (await session.toolOrThrow(tool, args)).data;
const prefix = `Changes-${randomUUID()}`;
const parents = [`${prefix}-A`, `${prefix}-B`];
const created = new Set();
const members = async collection_name => {
  const page = await call("get_collection_photos", { collection_name });
  assert.equal(page.has_more, false);
  return page.photos.map(photo => String(photo.id)).sort();
};
async function change(collection_name, args, expected) {
  const tool = args.new_name ? "rename_collection" : "move_collection";
  const result = await call(tool, { collection_name, ...args });
  created.delete(collection_name);
  created.add(expected);
  assert.deepEqual(result, { success: true, original_path: collection_name, path: expected });
  return expected;
}

try {
  const ids = ["wide_plain", "ramp256"].map(key => requireFixtureId(marker, key));
  const a = (await call("create_collection", { name: prefix, parent: parents[0] })).path;
  created.add(a);
  const b = (await call("create_smart_collection", { name: prefix, parent: parents[1], filename: "wide_plain" })).path;
  created.add(b);
  await call("add_to_collection", { collection_name: a, photo_ids: ids });
  const smart = await members(b);
  assert.ok(smart.includes(String(ids[0])) && !smart.includes(String(ids[1])));
  const rules = await call("get_smart_collection_rules", { collection_name: b });
  for (const [collection_name, parent, error] of [
    [prefix, parents[0], /collections are named/],
    [a, parents[1], /already exists/],
    [a, `${prefix}-absent`, /set not found/],
  ]) {
    const result = await session.tool("move_collection", { collection_name, parent });
    assert.ok(result.isError, result.text);
    assert.match(result.text, error);
  }
  const regular = `${prefix}-regular`;
  const renamed = await change(a, { new_name: regular }, `${parents[0]} / ${regular}`);
  const moved = await change(renamed, { parent: parents[1].toLowerCase() }, `${parents[1]} / ${regular}`);
  assert.deepEqual(await members(moved), ids.map(String).sort());
  const root = await change(b, { to_root: true }, prefix);
  const final = await change(root, { new_name: `${prefix}-smart` }, `${prefix}-smart`);
  assert.deepEqual(await members(final), smart);
  assert.deepEqual(await call("get_smart_collection_rules", { collection_name: final }), rules);
  for (const collection_name of created) await call("delete_collection", { collection_name });
  created.clear();
  for (const photo_id of ids) await call("get_photo_metadata", { photo_id });
  console.log("Verified paths, collisions, preserved membership, rules and fixture photos");
} finally {
  try {
    for (const collection_name of created) await call("delete_collection", { collection_name });
    for (const collection_set of parents) await call("delete_collection_set", { collection_set });
  } finally {
    await session.stop();
  }
}
