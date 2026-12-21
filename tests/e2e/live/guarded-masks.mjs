#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { storedSettingsRow } from "./lib/catalog-db.mjs";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { completeRuntime, runtime } from "./lib/compatibility.mjs";
import { cachedPixels, checkRestoration, maskCases, matrixRequest, radial, renderedChange, UnsettledPreview } from "./lib/guarded-masks.mjs";
import { readCatalogMarker } from "./lib/live-catalog.mjs";
import { McpSession } from "./lib/mcp.mjs";
import { classifyOrientation, sampleCorners } from "./lib/patterns.mjs";
import { decodeJpegBase64, describeSizes, fetchStablePixels, regionDeltas } from "./lib/preview.mjs";

const session = new McpSession();
const report = { checks: [] };
let catalog;
let stage = "verify marked catalog";

async function request(name, args) {
  stage = "verify throwaway catalog";
  assert.equal(fs.realpathSync(requireThrowawayCatalog()), catalog);
  if (name !== "get_catalog_info") {
    const info = await session.toolOrThrow("get_catalog_info");
    assert.equal(fs.realpathSync(info.data.path), catalog);
  }
  stage = name;
  return matrixRequest(session, name, args);
}

async function tool(name, args) {
  const answer = await request(name, args);
  assert.equal(answer.isError, false);
  return answer.data;
}

async function disposable(directory, key, source) {
  const filename = path.basename(directory) + "-" + key + path.extname(source);
  const target = path.join(directory, filename);
  fs.copyFileSync(source, target, fs.constants.COPYFILE_EXCL);
  const result = await tool("import_photos", { source_path: target });
  assert.equal(result.imported, 1);
  const { photos } = await tool("search_photos", { filename, include_path: true });
  assert.equal(photos.length, 1);
  assert.equal(fs.realpathSync(photos[0].path), fs.realpathSync(target));
  return photos[0].id;
}

async function saved(photo_id) {
  return (await tool("get_photo_metadata", { photo_id, sections: ["masks"] })).masks;
}

async function selection() {
  const result = await tool("get_selected_photos", {});
  assert.equal(result.has_more, false);
  return result.photos.map((photo) => photo.id);
}

async function remove(photo_id, mask_ids) {
  await tool("delete_masks", { photo_id, mask_ids });
}

async function pixels(photo_id, ai, before) {
  if (ai) {
    stage = "settle cached preview";
    return cachedPixels(() => fetchStablePixels(session, photo_id), before);
  }
  const answer = await request("get_photo_preview", { photo_id, render: "export", size: 512 });
  assert.equal(answer.data.rendered_by, "export");
  return decodeJpegBase64(answer.image.data);
}

const adjustments = { exposure: 2 };
const depth = { min: 0, max: 0.5, falloff: 0 };
async function geometry(name, photo_id, before) {
  if (name === "linear") {
    return tool("create_gradient_mask", {
      photo_id, shape: "linear", start: { x: 0.5, y: 0.05 }, end: { x: 0.5, y: 0.45 }, adjustments,
    });
  }
  if (name === "radial_update") {
    const mask = await tool("create_gradient_mask", { photo_id, shape: "radial", ...radial, rotation: 0, adjustments });
    const updated = await tool("update_gradient_mask", { photo_id, tool_id: mask.tool_id, rotation: radial.rotation });
    assert.equal(updated.mask_id, mask.mask_id);
    assert.equal(updated.tool_id, mask.tool_id);
    return updated;
  }
  if (name === "brush_erase") {
    const mask = await tool("create_brush_mask", {
      photo_id, strokes: [{ radius: 0.07, points: [{ x: 0.25, y: 0.5 }, { x: 0.75, y: 0.5 }] }], adjustments,
    });
    const painted = await pixels(photo_id, false);
    const center = { name: "center", x0: 0.485, y0: 0.485, x1: 0.515, y1: 0.515 };
    assert.ok(regionDeltas(before, painted, [center]).center > 0.05);
    const updated = await tool("add_brush_strokes", {
      photo_id, tool_id: mask.tool_id, strokes: [{ radius: 0.12, feather: 0, points: [{ x: 0.5, y: 0.5 }], erase: true }],
    });
    assert.equal(updated.stroke_count, 2);
    assert.equal(updated.mask_id, mask.mask_id);
    assert.equal(updated.tool_id, mask.tool_id);
    return updated;
  }
  if (name === "color_copy") {
    const sample = { x: 0.05, y: 0.0625, l: 0.522527, a: 0.888059, b: 0.758296 };
    const source = await tool("create_range_mask", { photo_id, type: "color", color: { sample, amount: 0.5 } });
    assert.deepEqual(source.color.sample, sample);
    const baseline = (await saved(photo_id)).masks;
    assert.equal(baseline.length, 1);
    const copy = await tool("create_range_mask", {
      photo_id, type: "color", copy_sample_from: { mask_id: source.mask_id, tool_id: source.tool_id }, adjustments,
    });
    assert.deepEqual(copy.color, source.color);
    const masks = (await saved(photo_id)).masks;
    assert.equal(masks.length, 2);
    assert.deepEqual(masks.find((mask) => mask.id === source.mask_id), baseline[0]);
    return copy;
  }
  if (name === "luminance") {
    return tool("create_range_mask", { photo_id, type: "luminance", luminance: { min: 0.3, max: 0.7, falloff: 0 }, adjustments });
  }
  assert.equal(name, "depth_device");
  return tool("create_range_mask", { photo_id, type: "depth", depth, adjustments });
}

async function create(name, ids, before) {
  const [photo_id] = ids;
  if (name === "batch_sky") {
    const batch = await tool("create_mask_batch", { photo_ids: ids, type: "sky" });
    assert.ok(batch.complete && batch.success && batch.created === ids.length);
    return batch.results;
  }
  if (name === "people" || name === "landscape") {
    const parts = name === "people" ? { parts: ["entire_person"] } : { categories: ["sky"] };
    return [await tool("create_mask", { photo_id, type: name, ...parts })];
  }
  return [await geometry(name, photo_id, before)];
}

async function exercise(row, ids) {
  const { name } = row;
  if (name === "depth_control") {
    const answer = await request("create_range_mask", { photo_id: ids[0], type: "depth", depth });
    assert.ok(answer.isError);
    assert.match(answer.text, report.capabilities.depth_range ? /no depth map/ : /writing depth range masks/);
    assert.deepEqual(await saved(ids[0]), { count: 0, state: "none" });
    row.refusal = report.capabilities.depth_range ? "no depth map" : "version guard";
    return;
  }
  const ai = ["batch_sky", "landscape", "people"].includes(name);
  row.render = ai ? "cached" : "export";
  const before = [];
  for (const id of ids) before.push(await pixels(id, ai));
  if (name === "linear") {
    assert.equal(classifyOrientation(sampleCorners(before[0])).orientation, Number(row.fixtures[0].at(-1)));
  }
  const created = await create(name, ids, before[0]);
  row.measurements = [];
  for (const [index, photo_id] of ids.entries()) {
    const { mask_id, tool_id } = created[index];
    const metadata = await saved(photo_id);
    assert.equal(metadata.count, name === "color_copy" ? 2 : 1);
    const components = metadata.masks.find((mask) => mask.id === mask_id).components;
    if (ai) {
      assert.equal(metadata.state, "computed");
      assert.equal(components[0].state, "computed");
      assert.equal(components[0].kind, name === "batch_sky" ? "sky" : name);
      if (name === "landscape") assert.equal(components[0].part, "sky");
      if (name === "people") assert.equal(components[0].part, "entire_person");
      const local_Exposure = name === "people" ? 2 : -2;
      await tool("set_mask_adjustments", { photo_id, mask_id, adjustments: { local_Exposure } });
    }
    const listed = await tool("list_masks", { photo_id });
    const tools = listed.masks.find((mask) => mask.id === mask_id).tools;
    if (ai) {
      assert.ok(tools.length > 0);
      await sleep(3500);
    } else {
      const component = tools.find((item) => item.id === tool_id);
      assert.ok(component);
      if (created[index].type) assert.deepEqual(component.range, created[index][created[index].type]);
      assert.ok(components.some((item) => item.id === tool_id));
    }
    const after = await pixels(photo_id, ai, before[index]);
    stage = "verify rendered pixels";
    const measurement = renderedChange(name, before[index], after);
    if (ai) measurement.sizes = describeSizes(before[index], after);
    row.measurements.push(measurement);
  }
}

async function run() {
  const args = process.argv.slice(2);
  if (args.length) assert.deepEqual(args, ["--batch-sky"]);
  catalog = fs.realpathSync(requireThrowawayCatalog());
  const marker = readCatalogMarker(catalog);
  assert.equal(fs.realpathSync(marker.catalogPath), catalog);
  await session.start();
  const info = await tool("get_catalog_info", {});
  assert.equal(fs.realpathSync(info.path), catalog);
  Object.assign(report, runtime(info));
  assert.ok(completeRuntime(report));
  report.checks = maskCases(report, marker.fixtures);
  if (args.length) report.checks = report.checks.filter((row) => row.name === "batch_sky");
  for (const row of report.checks) {
    if (row.status) continue;
    if (row.name === "depth_device" && !report.checks.some((check) =>
      check.name === "depth_control" && check.status === "pass" && check.refusal === "no depth map")) {
      row.status = "skip";
      row.reason = "negative control unverified";
      continue;
    }
    console.error(row.name, ...row.fixtures);
    try {
      const directory = fs.mkdtempSync(path.join(path.dirname(catalog), "mask-"));
      const ids = [];
      for (const key of row.fixtures) ids.push(await disposable(directory, key, marker.fixtures[key].path));
      stage = "verify stored process version";
      row.process_versions = ids.map((id) => {
        const version = storedSettingsRow(catalog, id)?.text.match(/\bProcessVersion = "(\d+\.\d+)"/)?.[1];
        assert.ok(info.capabilities.mask_geometry.photo_requirements.process_versions.includes(version));
        return version;
      });
      await checkRestoration(row, ids, { saved, remove, selection }, async () => {
        try {
          await exercise(row, ids);
        } catch (error) {
          row.reason = "failed during " + stage;
          throw error;
        }
      });
      row.status = "pass";
    } catch (error) {
      row.status = error instanceof UnsettledPreview ? "inconclusive" : "fail";
      if (row.status === "inconclusive") row.reason = "cached preview unavailable";
      row.reason ??= "failed during " + stage;
      console.error(row.reason);
      if (row.masks_restored !== true || row.selection_restored !== true) throw new Error();
    }
  }
}

try {
  await run();
} catch {
  report.failure = "stopped during " + stage;
  for (const row of report.checks) row.status ??= "not run";
} finally {
  await session.stop();
}
console.log(JSON.stringify(report, null, 2));
if (report.failure || report.checks.some((row) => !["pass", "skip"].includes(row.status))) process.exitCode = 1;
