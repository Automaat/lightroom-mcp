import assert from "node:assert/strict";
import { copyVisible } from "./compatibility.mjs";
import { maxLuminanceDifference, STABLE_PIXEL_TOLERANCE } from "./preview.mjs";

export const hdrKeys = [
  "HDREditMode", "HDRMaxValue", "SDRBrightness", "SDRContrast", "SDRClarity",
  "SDRHighlights", "SDRShadows", "SDRWhites", "SDRBlend",
];

// Only the single-scan sRGB export observed on 16.0.1. Embedded EXIF thumbnails
// have their own end marker, so skip metadata by length before checking the scan.
export function checkFixtureJpeg(bytes) {
  assert.equal(bytes.readUInt16BE(0), 0xffd8);
  let srgb = false, baseline = false;
  for (let offset = 2; offset + 4 <= bytes.length;) {
    assert.equal(bytes[offset], 0xff);
    const marker = bytes[offset + 1], size = bytes.readUInt16BE(offset + 2);
    assert.ok(size >= 2 && offset + 2 + size <= bytes.length);
    const segment = bytes.subarray(offset + 4, offset + 2 + size);
    offset += 2 + size;
    if (marker === 0xe2) {
      assert.ok(!srgb && segment.toString("latin1", 0, 14) === "ICC_PROFILE\0\x01\x01" &&
        segment.includes("sRGB IEC61966-2.1"), "unexpected APP2, MPF or profile");
      srgb = true;
    }
    if (marker === 0xe1) {
      assert.doesNotMatch(segment.toString("latin1"), /hdrgm|gainmap|hdr-gain-map|urn:iso:std:iso:ts:21496/i);
    }
    if (marker === 0xc0) baseline = segment[0] === 8;
    if (marker !== 0xda) continue;
    assert.ok(srgb && baseline && offset < bytes.length - 2, "expected an 8-bit sRGB fixture export");
    while (offset < bytes.length - 2) {
      if (bytes[offset++] !== 0xff) continue;
      const code = bytes[offset++];
      assert.ok(code === 0 || (code >= 0xd0 && code <= 0xd7), "extra JPEG scan or appended image");
    }
    assert.equal(bytes.readUInt16BE(offset), 0xffd9);
    return;
  }
  assert.fail("missing JPEG scan");
}

export function checkIsolation(env, catalog) {
  assert.equal(env.LIGHTROOM_MCP_ALLOWED_CATALOGS, catalog);
  assert.doesNotMatch(catalog, /[;*?\r\n]/);
  const ports = [env.LIGHTROOM_MCP_REQUEST_PORT, env.LIGHTROOM_MCP_RESPONSE_PORT];
  for (const port of ports) {
    assert.match(port, /^[1-9]\d{3,4}$/);
    assert.ok(Number(port) <= 65535 && !["58763", "58764"].includes(port));
  }
  assert.notEqual(ports[0], ports[1]);
}

export function checkPair({ master, copy, file, format, masterId, copyId }) {
  assert.equal(master.id, masterId);
  assert.equal(copy.id, copyId);
  assert.notEqual(masterId, copyId);
  assert.ok(copyVisible(master, copy), "expected a marked virtual copy of the fixture");
  for (const photo of [master, copy]) {
    assert.equal(photo.path, file);
    assert.equal(photo.fileFormat, format);
  }
}

// Replay a Lightroom-authored edit through the existing whole-settings copy.
// This cannot certify a partial write or the display's HDR response.
export async function replay({ control, masterId, copyId, settings, ranges, render, copySettings, log }) {
  assert.ok([...hdrKeys, "Exposure2012"].includes(control));
  const source = await settings(masterId);
  const before = await settings(copyId);
  log({ control, source: source[control], before: before[control], ranges: await ranges(masterId) });
  for (const row of [source, before]) {
    assert.equal(row.ProcessVersion, "15.4");
    assert.ok(Number.isFinite(row[control]), "missing or nonnumeric SDK value");
  }
  assert.notEqual(source[control], before[control], "no control change");
  // Whole-settings copy carries every field, including curves and coupled defaults.
  assert.deepEqual(source, { ...before, [control]: source[control] }, "another Develop setting differs");
  const baseline = await render(copyId);
  const expected = await render(masterId);
  const result = await copySettings();
  assert.ok(result.complete && result.copied === 1 && result.ai_update_failed.length === 0);
  const immediate = await settings(copyId);
  const targetRanges = await ranges(copyId);
  await ranges(masterId);
  const saved = await settings(copyId);
  log({ immediate: immediate[control], saved: saved[control], targetRanges });
  assert.deepEqual(immediate, source, "SDK read-back differs");
  assert.deepEqual(saved, source, "settings changed after switching photos");
  const actual = await render(copyId);
  for (const image of [baseline, expected]) {
    assert.deepEqual([image.w, image.h], [actual.w, actual.h]);
  }
  const change = maxLuminanceDifference(baseline, actual, 1);
  const mismatch = maxLuminanceDifference(expected, actual, 1);
  log({ jpegMaxLumaChange: change, jpegMaxLumaMismatch: mismatch });
  assert.ok(change > STABLE_PIXEL_TOLERANCE, "no measurable JPEG render change");
  assert.ok(mismatch <= STABLE_PIXEL_TOLERANCE, "render differs from Lightroom-authored source");
}
