#!/usr/bin/env node
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { lightroomPid, requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { checkFixtureJpeg, checkIsolation, checkPair, hdrKeys, replay } from "./lib/hdr.mjs";
import { readCatalogMarker, requireFixtureId } from "./lib/live-catalog.mjs";
import { loadManifest, sha256File } from "./lib/manifest.mjs";
import { McpSession } from "./lib/mcp.mjs";
import { MANIFEST_PATH } from "./lib/paths.mjs";
import { buildRamp256 } from "./lib/patterns.mjs";
import { encodePng } from "./lib/png.mjs";
import { decodeJpegBase64 } from "./lib/preview.mjs";

const catalog = process.env.LIGHTROOM_MCP_ALLOWED_CATALOGS;
checkIsolation(process.env, catalog);
assert.match(path.basename(catalog), /^lrmcp-hdr-[a-zA-Z0-9-]+\.lrcat$/);
assert.equal(fs.realpathSync(catalog), catalog);
const root = path.dirname(catalog);
const token = path.join(root, "token");
assert.equal(process.env.LIGHTROOM_MCP_TOKEN_PATH, token);
assert.equal(fs.realpathSync(token), token);
assert.equal(fs.statSync(root).mode & 0o077, 0, "use a private directory");
assert.ok(fs.statSync(token).isFile() && fs.statSync(token).size > 0);
const marker = readCatalogMarker(catalog);
assert.equal(marker.catalogPath, catalog);
const { fixture, copyId, control } = marker.hdrProbe;
const masterId = Number(requireFixtureId(marker, fixture));
assert.ok([masterId, copyId].every(id => Number.isSafeInteger(id) && id > 0));
assert.ok(["arw_14bit", "ramp256"].includes(fixture));
const raw = fixture === "arw_14bit";
const sample = loadManifest(MANIFEST_PATH).samples.find(s => s.key === "arw_14bit");
const file = path.join(root, raw ? sample.file : "ramp256.png");
const digest = raw ? sample.sha256 : createHash("sha256").update(encodePng(buildRamp256())).digest("hex");
assert.equal(marker.fixtures[fixture].path, file);
assert.equal(fs.realpathSync(file), file);
assert.equal(await sha256File(file), digest);
const pid = Number(process.argv[2]);
assert.ok(Number.isSafeInteger(pid) && pid > 0, "supply the owned Lightroom PID");
function checkHost() {
  const state = execFileSync("ioreg", ["-n", "Root", "-d1"], { encoding: "utf8" });
  assert.match(state, /"kCGSSessionOnConsoleKey"=Yes/);
  assert.doesNotMatch(state, /"CGSSessionScreenIsLocked"=Yes/);
  assert.equal(lightroomPid(), pid);
  assert.equal(requireThrowawayCatalog(), catalog);
  assert.deepEqual(readCatalogMarker(catalog), marker);
}

checkHost();
const session = new McpSession();
const call = (name, args) => session.toolOrThrow(name, args);
async function guard() {
  checkHost();
  const { data: info } = await call("get_catalog_info");
  assert.equal(info.path, catalog);
  const { major, minor, revision } = info.lightroom_version;
  assert.deepEqual([major, minor, revision], [16, 0, 1]);
  const { data } = await call("get_photo_metadata", { photo_ids: [masterId, copyId] });
  const [master, copy] = data.photos;
  checkPair({ master, copy, file, format: raw ? "RAW" : "PNG", masterId, copyId });
  return info.lightroom_version;
}

try {
  await session.start();
  const version = await guard();
  console.log(JSON.stringify({ version, fixture, control }));
  await replay({
    control, masterId, copyId,
    log: record => console.log(JSON.stringify(record)),
    async settings(id) {
      await guard();
      const destination = path.join(root, `hdr-${randomUUID()}.json`);
      const { data } = await call("export_develop_settings", { photo_ids: [id], destination });
      assert.equal(data.exported, 1);
      const { photos } = JSON.parse(fs.readFileSync(destination, "utf8"));
      assert.equal(photos[0].id, id);
      return photos[0].settings;
    },
    async ranges(photo_id) {
      await guard();
      const { data } = await call("get_develop_range", { photo_id, names: ["Exposure2012", ...hdrKeys] });
      assert.equal(String(data.photo_id), String(photo_id));
      assert.ok(data.ranges.some(row => row.name === "Exposure2012" && Number.isFinite(row.value)));
      return data.ranges;
    },
    async render(photo_id) {
      await guard();
      const { data, image } = await call("get_photo_preview", { photo_id, render: "export", size: 512 });
      assert.equal(data.photo_id, photo_id);
      assert.equal(data.rendered_by, "export");
      assert.equal(data.freshness, "at_render");
      assert.equal(image.mimeType, "image/jpeg");
      checkFixtureJpeg(Buffer.from(image.data, "base64"));
      console.log(JSON.stringify({ bytes: data.bytes, profile: "sRGB", gainMapMarkers: false }));
      return decodeJpegBase64(image.data);
    },
    async copySettings() {
      await guard();
      return (await call("copy_develop_settings", { source_id: masterId, target_ids: [copyId] })).data;
    },
  });
} finally {
  await session.stop();
}
