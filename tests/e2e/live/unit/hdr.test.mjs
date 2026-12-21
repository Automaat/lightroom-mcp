import assert from "node:assert/strict";
import test from "node:test";
import { checkFixtureJpeg, checkIsolation, checkPair, replay } from "../lib/hdr.mjs";

test("fixture marker check skips thumbnails and rejects gain maps and appended images", () => {
  const segment = (marker, data) => Buffer.from([255, marker, 0, data.length + 2, ...Buffer.from(data, "latin1")]);
  const jpeg = (...extra) => Buffer.concat([
    Buffer.from([255, 216]), segment(0xe1, "Exif\0\0\xff\xd8\xff\xd9"), ...extra,
    segment(0xe2, "ICC_PROFILE\0\x01\x01sRGB IEC61966-2.1"), segment(0xc0, "\x08"), segment(0xda, ""),
    Buffer.from([12, 255, 0, 255, 208, 23, 255, 217]),
  ]);
  checkFixtureJpeg(jpeg());
  assert.throws(() => checkFixtureJpeg(jpeg(segment(0xe2, "MPF\0"))), /APP2/);
  assert.throws(() => checkFixtureJpeg(jpeg(segment(0xe1, "hdrgm:Version"))));
  assert.throws(() => checkFixtureJpeg(Buffer.concat([jpeg(), jpeg()])), /appended image/);
  assert.throws(() => checkFixtureJpeg(jpeg().subarray(0, -2)));
});

test("HDR probe refuses default or shared ports and broad catalog access", () => {
  const catalog = "/private/clone.lrcat";
  const env = {
    LIGHTROOM_MCP_ALLOWED_CATALOGS: catalog,
    LIGHTROOM_MCP_REQUEST_PORT: "61010", LIGHTROOM_MCP_RESPONSE_PORT: "61011",
  };
  checkIsolation(env, catalog);
  for (const port of [undefined, "58763", "58764", "61011", "061011", "65536"]) {
    assert.throws(() => checkIsolation({ ...env, LIGHTROOM_MCP_REQUEST_PORT: port }, catalog));
  }
  assert.throws(() => checkIsolation(env, "/private/another.lrcat"));
  for (const pattern of ["/private/*.lrcat", catalog + ";other"]) {
    assert.throws(() => checkIsolation({ ...env, LIGHTROOM_MCP_ALLOWED_CATALOGS: pattern }, pattern));
  }
});

test("requires both sides of the virtual-copy link on the exact marked fixture", () => {
  const file = "/private/ramp256.png";
  const master = { id: 1, path: file, fileFormat: "PNG", isVirtualCopy: false, virtualCopy: { copyIds: [2] } };
  const copy = { ...master, id: 2, isVirtualCopy: true, virtualCopy: { masterPhotoId: 1 } };
  const pair = { master, copy, masterId: 1, copyId: 2, file, format: "PNG" };
  checkPair(pair);
  for (const changed of [{ file: "/other.png" }, { format: "RAW" }, { masterId: 2 }, { copy: master },
    { copy: { ...copy, virtualCopy: {} } }, { master: { ...master, virtualCopy: {} } }]) {
    assert.throws(() => checkPair({ ...pair, ...changed }));
  }
});

function fixture() {
  const before = { ProcessVersion: "15.4", HDREditMode: 1, SDRBrightness: 0, Exposure2012: 0,
    Contrast2012: 0, ToneCurvePV2012: [0, 0, 255, 255] };
  const source = { ...structuredClone(before), SDRBrightness: 40 };
  const saved = { ...source };
  const steps = [];
  let copied = false;
  const probe = {
    control: "SDRBrightness", masterId: 1, copyId: 2,
    settings(id) {
      steps.push("read " + id);
      if (id === 1) return source;
      return !copied ? before : steps.at(-2) === "copy" ? source : saved;
    },
    ranges(id) { steps.push("range " + id); return []; },
    render(id) { return { w: 1, h: 1, L: [id === 1 || copied ? 0.8 : 0.5] }; },
    copySettings() {
      steps.push("copy");
      copied = true;
      return { complete: true, copied: 1, ai_update_failed: [] };
    },
    log() {},
  };
  return { probe, steps, source, before, saved };
}

test("checks settings again after switching away, then compares fresh renders", async () => {
  const { probe, steps } = fixture();
  const records = [];
  probe.log = record => records.push(record);
  await replay(probe);
  assert.deepEqual(steps.slice(-5), ["copy", "read 2", "range 2", "range 1", "read 2"]);
  assert.deepEqual(Object.keys(records.at(-1)), ["jpegMaxLumaChange", "jpegMaxLumaMismatch"]);
});

test("refuses other changes carried by whole-settings copy before rendering or writing", async () => {
  for (const change of [{ Contrast2012: 50 }, { ToneCurvePV2012: [0, 15, 255, 255] }, { CropLeft: 0.1 }]) {
    for (const side of ["source", "before"]) {
      const run = fixture();
      Object.assign(run[side], change);
      run.probe.render = () => assert.fail("rendered a confounded comparison");
      await assert.rejects(replay(run.probe), /another Develop setting differs/);
      assert.ok(!run.steps.includes("copy"));
    }
  }
  const { probe, saved } = fixture();
  saved.Contrast2012 = 50;
  await assert.rejects(replay(probe), /after switching/);
});

test("an absent SDK field, changed SDR edits or a different process version block copying", async () => {
  for (const change of [{ SDRBrightness: undefined }, { SDRBrightness: 0 }, { Exposure2012: 1 }, { ProcessVersion: "11.0" }]) {
    const { probe, steps, source } = fixture();
    Object.assign(source, change);
    await assert.rejects(replay(probe));
    assert.ok(!steps.includes("copy"));
  }
});

test("a successful copy alone cannot verify persistence or the rendered effect", async () => {
  const { probe, saved } = fixture();
  saved.SDRBrightness = 0;
  await assert.rejects(replay(probe), /after switching/);
  const unchanged = fixture().probe;
  unchanged.render = () => ({ w: 1, h: 1, L: [0.5] });
  await assert.rejects(replay(unchanged), /no measurable/);
  const wrong = fixture().probe;
  const pixels = [0.5, 0.8, 0.6];
  wrong.render = () => ({ w: 1, h: 1, L: [pixels.shift()] });
  await assert.rejects(replay(wrong), /render differs/);
});
