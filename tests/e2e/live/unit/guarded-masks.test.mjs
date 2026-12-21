import test from "node:test";
import assert from "node:assert/strict";
import { runtime } from "../lib/compatibility.mjs";
import { cachedPixels, checkRestoration, maskCases, matrixRequest, renderedChange, UnsettledPreview } from "../lib/guarded-masks.mjs";

const fixtures = Object.fromEntries([
  "wide_plain", "ramp256", "chart80", "arw_14bit", "arw_12bit",
  ...Array.from({ length: 8 }, (_, i) => "orient_" + (i + 1)),
].map((name) => [name, { path: "private/" + name }]));

test("unavailable geometry skips every guarded write, including AI and depth", () => {
  const all = { ...fixtures, people_photo: { path: "portrait" }, depth_heic: { path: "device" } };
  const cases = maskCases({ capabilities: { mask_geometry: false, depth_range: true } }, all);
  assert.ok(cases.every((row) => row.status === "skip" && row.reason === "geometry unavailable"));
  assert.ok(cases.some((row) => row.name === "people"));
  assert.ok(cases.some((row) => row.name === "depth_device"));
  assert.equal(cases.filter((row) => row.name === "linear").length, 8);
  assert.ok(cases.some((row) => row.name === "batch_sky"));
  assert.doesNotMatch(JSON.stringify(cases), /private/);
});

test("partial support filters unknown names and refuses unavailable operations even with fixtures", () => {
  const mask_geometry = { available: true, verified_operations: ["gradient", "landscape_sky", "/private/path"] };
  const summary = runtime({ capabilities: { mask_geometry } });
  assert.deepEqual(summary.verified_operations, ["gradient", "landscape_sky"]);
  const rows = maskCases(summary, { ...fixtures, people_photo: { path: "portrait" } });
  assert.equal(rows.find((row) => row.name === "people").reason, "operation unavailable");
  assert.deepEqual([...new Set(rows.filter((row) => !row.status).map((row) => row.name))],
    ["linear", "radial_update", "landscape", "depth_control"]);
});

test("depth needs its own capability and fixture, the negative control stays separate", () => {
  const capabilities = { mask_geometry: true, depth_range: false };
  const rows = maskCases({ capabilities }, fixtures);
  assert.deepEqual(rows.filter((row) => row.status === "skip").map((row) => row.name), ["people", "depth_device"]);
  assert.equal(rows.find((row) => row.name === "depth_device").reason, "missing fixture");
  const supplied = { ...fixtures, depth_heic: { path: "device" } };
  const device = () => maskCases({ capabilities }, supplied).find((row) => row.name === "depth_device");
  assert.equal(device().reason, "depth unavailable");
  capabilities.depth_range = true;
  assert.equal(device().status, undefined);
});

test("unchanged, inverted or uniformly brightened renders cannot pass a linear check", () => {
  const image = (top, bottom) => ({
    w: 100, h: 100, L: new Float32Array(10000).fill(top, 0, 5000).fill(bottom, 5000),
  });
  const before = image(0, 0);
  for (const after of [before, image(0, 1), image(1, 1)]) {
    assert.throws(() => renderedChange("linear", before, after));
  }
  assert.deepEqual(renderedChange("linear", before, image(1, 0)), { inside: 1, outside: 0 });
});

test("stable interim previews cannot replace a full baseline or a matching AI render", async () => {
  const interim = { w: 320, h: 213 };
  const frame = { w: 960, h: 640 };
  const frames = [interim, frame, interim, { w: 960, h: 639 }, frame];
  const read = () => frames.shift();
  const pause = async () => {};
  const before = await cachedPixels(read, undefined, pause);
  assert.equal(before, frame);
  assert.equal(await cachedPixels(read, before, pause), frame);
  assert.equal(frames.length, 0);
  let tries = 0;
  await assert.rejects(cachedPixels(() => { tries++; return interim; }, before, pause), UnsettledPreview);
  assert.equal(tries, 4);
  await assert.rejects(cachedPixels(() => { throw new Error("rpc timeout"); }, before, pause), /rpc timeout/);
});

test("sky masks darken the sky patch and preserve the tree on both raw fixtures", () => {
  const before = { w: 100, h: 100, L: new Float32Array(10000).fill(1) };
  const sky = { ...before, L: before.L.slice().fill(0, 0, 2000) };
  const spill = { ...before, L: sky.L.slice().fill(0, 4000, 7000) };
  for (const name of ["batch_sky", "landscape"]) {
    assert.deepEqual(renderedChange(name, before, sky), { fraction: 0.2, sky: -1, tree: 0 });
    assert.throws(() => renderedChange(name, before, spill));
    assert.throws(() => renderedChange(name, before, before));
  }
});

const empty = { count: 0, state: "none" };
const existing = { count: 1, state: "computed", masks: [{ id: "created" }] };
const selection = async () => ["original"];

test("a timeout before the first write stops cleanup without claiming restoration", async () => {
  for (const client of [true, false]) {
    let reads = 0;
    const row = {};
    const saved = async () => { reads++; return empty; };
    const session = {
      async tool(name, args, { timeoutMs }) {
        assert.ok(timeoutMs > 300_000);
        if (client) throw new Error("rpc timeout after 330000 ms: tools/call");
        return { isError: true, text: "Error: Plugin response timeout (300s)" };
      },
    };
    await assert.rejects(checkRestoration(row, [1], { saved, selection }, () =>
      matrixRequest(session, "create_mask_batch", { photo_ids: [1] })), /timeout/);
    assert.equal(reads, 1);
    assert.deepEqual(row, { reason: "request timed out, restoration unverified" });
  }
});

test("refuse a non-empty copy before exercise or removal", async () => {
  let touched = false;
  const touch = () => { touched = true; };
  await assert.rejects(checkRestoration({}, [1], { saved: async () => existing, remove: touch, selection }, touch));
  assert.equal(touched, false);
});

test("clean up both batch photos serially after a failed read-back and preserve the failure", async () => {
  const row = {};
  const records = new Map();
  const saved = async (id) => records.get(id) ?? empty;
  const removed = [];
  async function remove(id, maskIds) {
    assert.deepEqual(maskIds, ["created"]);
    removed.push(id);
    records.delete(id);
  }
  await assert.rejects(checkRestoration(row, [1, 2], { saved, remove, selection }, async () => {
    records.set(1, existing);
    records.set(2, existing);
    throw new Error("read-back");
  }), /read-back/);
  assert.deepEqual(removed, [1, 2]);
  assert.deepEqual(row, { masks_restored: true, selection_restored: true });
});

test("pending AI is never written to, failed cleanup and changed selection fail the row", async () => {
  let active = false;
  const saved = async (id) => !active ? empty : { ...existing, state: id === 1 ? "pending" : "computed" };
  const removed = [];
  const row = {};
  await assert.rejects(checkRestoration(row, [1, 2], {
    saved, remove: async (id) => removed.push(id), selection: async () => [active ? 1 : 2],
  }, async () => { active = true; }));
  assert.deepEqual(removed, [2]);
  assert.deepEqual(row, { masks_restored: false, selection_restored: false });
});
