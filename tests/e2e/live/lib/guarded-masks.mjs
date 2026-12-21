import assert from "node:assert/strict";
import { setTimeout as sleep } from "node:timers/promises";
import { ORIENTATIONS } from "./patterns.mjs";
import { ellipseInside, intersectionOverUnion, regionDeltas } from "./preview.mjs";

export class UnsettledPreview extends Error {}

// Two consecutive fetches can agree on a temporary 320px preview. Never
// compare different sizes or resize them to make a pixel check pass.
export async function cachedPixels(fetchStable, before, pause = sleep) {
  for (let attempt = 0; attempt < 4; attempt++) {
    if (attempt) await pause(3500);
    try {
      const current = await fetchStable();
      if (before ? current.w === before.w && current.h === before.h : Math.max(current.w, current.h) >= 512) {
        return current;
      }
    } catch (error) {
      if (!/error loading thumb|byte limit|did not stabilise/i.test(error.message)) throw error;
    }
  }
  throw new UnsettledPreview();
}

export async function matrixRequest(session, name, args) {
  const timeoutMs = Math.max(300_000, Number(process.env.LIGHTROOM_MCP_TIMEOUT_MS) || 0) + 30_000;
  const answer = await session.tool(name, args, { timeoutMs });
  if (answer.isError && /Plugin response timeout/i.test(answer.text)) throw new Error("Plugin response timeout");
  return answer;
}

export function maskCases({ capabilities, verified_operations }, fixtures) {
  const operation = {
    linear: "gradient", radial_update: "gradient", brush_erase: "brush", luminance: "luminance",
    color_copy: "color", landscape: "landscape_sky", batch_sky: "batch_sky", people: "people",
  };
  const cases = [
    ...ORIENTATIONS.map((n) => ["linear", "orient_" + n]),
    ["radial_update", "orient_6"],
    ["brush_erase", "wide_plain"],
    ["luminance", "ramp256"],
    ["color_copy", "chart80"],
    ["landscape", "arw_14bit"],
    ["batch_sky", "arw_14bit", "arw_12bit"],
    ["people", "people_photo"],
    ["depth_control", "wide_plain"],
    ["depth_device", "depth_heic"],
  ];
  return cases.map(([name, ...keys]) => {
    const row = { name, fixtures: keys };
    if (keys.some((key) => !fixtures[key]?.path)) return { ...row, status: "skip", reason: "missing fixture" };
    if (!capabilities.mask_geometry) return { ...row, status: "skip", reason: "geometry unavailable" };
    if (verified_operations && operation[name] && !verified_operations.includes(operation[name])) {
      return { ...row, status: "skip", reason: "operation unavailable" };
    }
    if (name === "depth_device" && !capabilities.depth_range) {
      return { ...row, status: "skip", reason: "depth unavailable" };
    }
    return row;
  });
}

export const radial = { center: { x: 0.45, y: 0.55 }, width: 0.65, height: 0.2, rotation: 30, feather: 0 };

function patch(name, x, y) {
  return { name, x0: x - 0.015, y0: y - 0.015, x1: x + 0.015, y1: y + 0.015 };
}

export function renderedChange(name, before, after) {
  assert.equal(after.w, before.w);
  assert.equal(after.h, before.h);
  if (name === "radial_update") {
    const iou = intersectionOverUnion(before, after, ellipseInside({ ...radial, rotationDegrees: radial.rotation }));
    assert.ok(iou >= 0.8);
    return { iou };
  }
  const probes = {
    linear: [patch("inside", 0.5, 0.05), patch("outside", 0.5, 0.85)],
    brush_erase: [patch("inside", 0.3, 0.5), patch("outside", 0.5, 0.5)],
    luminance: [patch("inside", 0.03125, 0.53125), patch("outside", 0.03125, 0.15625)],
    color_copy: [patch("inside", 0.05, 0.0625), patch("outside", 0.45, 0.0625)],
  };
  if (probes[name]) {
    const deltas = regionDeltas(before, after, probes[name]);
    assert.ok(deltas.inside > 0.05 && Math.abs(deltas.outside) < 0.01);
    return deltas;
  }
  const sky = name === "landscape" || name === "batch_sky";
  let changed = 0;
  for (let i = 0; i < before.L.length; i++) {
    const delta = after.L[i] - before.L[i];
    if (sky ? delta < -0.04 : delta > 0.04) changed++;
  }
  const fraction = changed / before.L.length;
  assert.ok(fraction > 0.001 && fraction < 0.99);
  if (sky) {
    const deltas = regionDeltas(before, after, [
      { name: "sky", x0: 0.08, y0: 0.01, x1: 0.25, y1: 0.12 },
      { name: "tree", x0: 0.65, y0: 0.4, x1: 0.82, y1: 0.7 },
    ]);
    assert.ok(deltas.sky < -0.05 && Math.abs(deltas.tree) < 0.01);
    return { fraction, ...deltas };
  }
  return { fraction };
}

export async function checkRestoration(row, ids, { saved, remove, selection }, exercise) {
  const previous = await selection();
  const empty = { count: 0, state: "none" };
  for (const id of ids) assert.deepEqual(await saved(id), empty);
  let failure;
  try {
    await exercise();
  } catch (error) {
    if (/rpc timeout|Plugin response timeout/i.test(error.message)) {
      row.reason = "request timed out, restoration unverified";
      throw error;
    }
    failure = error;
  }
  row.masks_restored = true;
  for (const id of ids) {
    try {
      const { masks, state } = await saved(id);
      assert.ok(state === "none" || state === "computed");
      if (masks?.length) await remove(id, masks.map((mask) => mask.id));
      assert.deepEqual(await saved(id), empty);
    } catch (error) {
      row.masks_restored = false;
      if (/rpc timeout|Plugin response timeout/i.test(error.message)) throw error;
    }
  }
  row.selection_restored = (await selection()).join(",") === previous.join(",");
  assert.ok(row.masks_restored && row.selection_restored);
  if (failure) throw failure;
}
