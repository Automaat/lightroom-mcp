#!/usr/bin/env node
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";

const { session, marker } = await openLiveSession();
const call = async (tool, args) => (await session.toolOrThrow(tool, args)).data;
const name = `Rules-${randomUUID()}`;
const created = [];
const parents = [];
const read = "get_smart_collection_rules";
const write = "set_smart_collection_rules";
try {
  const first = requireFixtureId(marker, "wide_plain");
  const second = requireFixtureId(marker, "ramp256");
  const normal = await call("create_collection", { name: `${name}-regular` });
  created.push(normal.path);
  const original = { filename: "wide_plain" };
  for (const parent of [`${name}-A`, `${name}-B`]) {
    const result = await call("create_smart_collection", { name, parent, ...original });
    parents.push(parent);
    created.push(result.path);
  }
  for (const collection_name of [normal.path, name]) {
    for (const tool of [read, write]) {
      const args = tool === read ? { collection_name } : { collection_name, filters: { rating: 1 } };
      const result = await session.tool(tool, args);
      assert.ok(result.isError, result.text);
      assert.match(result.text, collection_name === name ? /collections are named/ : /Not a smart collection/);
    }
  }
  const target = { collection_name: created[1] };
  const members = async () => {
    const page = await call("get_collection_photos", target);
    assert.equal(page.has_more, false);
    return page.photos.map(photo => String(photo.id));
  };
  const before = await members();
  assert.ok(before.includes(String(first)) && !before.includes(String(second)));
  const filters = { rating: 0, flag: "none", edited: false, keywords: ["one", "two"],
    start_date: "2026-03-01", file_type: "JPG", color_label: "blue", focal_length: 35 };
  await call(write, { ...target, filters });
  const saved = await call(read, target);
  assert.equal(saved.editable, true);
  assert.deepEqual(saved.filters, filters);
  await call(write, { ...target, filters: saved.filters });
  assert.deepEqual(await call(read, target), saved);
  await call(write, { ...target, filters: { filename: "ramp256" } });
  const after = await members();
  assert.ok(!after.includes(String(first)) && after.includes(String(second)));
  assert.deepEqual((await call(read, { collection_name: created[2] })).filters, original);
  console.log("Verified smart collection rules, identity and changed fixture membership");
} finally {
  try {
    for (const collection_name of created.reverse()) await call("delete_collection", { collection_name });
    for (const collection_set of parents) await call("delete_collection_set", { collection_set });
  } finally {
    await session.stop();
  }
}
