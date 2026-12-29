import assert from "node:assert/strict";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";

const { session, marker } = await openLiveSession();
async function call(name, args) {
  const reply = await session.tool(name, args);
  assert.ok(!reply.isError, `${name}: ${reply.text}`);
  return JSON.parse(reply.text);
}

let cleanUp;
try {
  const keys = ["chart80", "ramp256", "arw_14bit", "arw_12bit"];
  const ids = Object.fromEntries(keys.map(key => [key, requireFixtureId(marker, key)]));
  const { catalog_id, photos } = await call("get_photo_metadata", {
    photo_ids: Object.values(ids), include_revision: true,
  });
  const uuidOf = key => photos.find(photo => Number(photo.id) === ids[key]).uuid;
  const uuids = keys.map(uuidOf);
  const common = { catalog_id, allow_processing: true };
  const update = async (action, extra) => (await call("update_visual_index", { ...common, action, uuids, ...extra })).rows;

  cleanUp = () => update("delete");
  let rows = await update("refresh", { force: true });
  for (let i = 0; i < 10 && rows.some(row => row.status === "preview_unavailable"); i++) {
    await new Promise(resolve => setTimeout(resolve, 3000));
    rows = await update("refresh");
  }
  assert.ok(rows.every(row => ["indexed", "unchanged"].includes(row.status)), JSON.stringify(rows));
  assert.ok((await update("refresh")).every(row => row.status === "unchanged"));

  const search = async query => {
    const { results } = await call("search_visual_index", { ...common, ...query, filters: { folder: "images" }, top_k: 4 });
    const ranked = results.map(({ id, score }) => [keys.find(key => ids[key] === id), Number(score.toFixed(3))]);
    console.log(JSON.stringify(query), JSON.stringify(ranked));
    return ranked[0][0];
  };
  assert.ok((await search({ text: "a landscape with trees and sky" })).startsWith("arw_"));
  assert.equal(await search({ text: "a grid of colorful squares" }), "chart80");
  assert.equal(await search({ text: "a black and white gradient" }), "ramp256");
  assert.equal(await search({ reference_uuid: uuidOf("arw_14bit") }), "arw_12bit");

  console.log("Live visual index checks passed");
} finally {
  try {
    const rows = await cleanUp?.();
    assert.ok(!rows || rows.every(row => ["deleted", "absent"].includes(row.status)), JSON.stringify(rows));
  } finally {
    await session.stop();
  }
}
