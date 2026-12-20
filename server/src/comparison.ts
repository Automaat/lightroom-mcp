import { isDeepStrictEqual } from "node:util";
import { validateToolArgs } from "./validate-args.js";
import type { contactSheet } from "./contact-sheet.js";

type Settings = Record<string, unknown>;
export interface ComparisonRequest {
  photo_id: string | number;
  variants?: { label: string; settings: Settings }[];
}
export interface ComparisonResult {
  requested_photo_id?: string | number;
  photo_id: number;
  catalog_id: string;
  uuid: string;
  revision: string;
  previews: {
    photo_id: number; revision: string; copy_id: string; copy_uuid: string;
    label: string; settings?: Settings; rendered_by: string; freshness: string;
    image?: { data: string };
  }[];
  baseline_settings?: Record<string, number>;
  cleanup: { copy_id: string; uuid: string; removed: boolean; render_folder?: string; error?: string }[];
  complete: boolean;
  view_restored: boolean;
  cancelled?: boolean;
  error?: string;
}

// CheckedDevelop accepts slider roundoff and adds Custom for incremental WB.
function matchesPatch(request: Settings, saved: Settings) {
  const expected = { ...request };
  if ((expected.IncrementalTemperature || expected.IncrementalTint) && expected.WhiteBalance === undefined) {
    expected.WhiteBalance = "Custom";
  }
  return Object.keys(expected).length === Object.keys(saved).length && Object.entries(expected).every(([key, value]) => {
    const actual = saved[key];
    return typeof value === "number" && typeof actual === "number"
      ? Math.abs(value - actual) <= (key === "Exposure2012" ? 0.005 : 1e-6)
      : isDeepStrictEqual(value, actual);
  });
}

// Keep the original JPEG with its verified copy and saved patch. The sheet
// uses downsampled, numbered cells and cannot be used for aligned overlays.
export function comparisonFrames(request: ComparisonRequest, result: ComparisonResult,
  tiles: ReturnType<typeof contactSheet>["tiles"]) {
  const { photo_id, catalog_id, uuid, revision, previews, cleanup } = result;
  const { variants } = request;
  if (!variants || result.requested_photo_id !== request.photo_id
    || !Number.isSafeInteger(photo_id) || photo_id <= 0
    || (Number.isFinite(Number(request.photo_id)) && Number(request.photo_id) !== photo_id)
    || !uuid || !catalog_id || !/^[a-f0-9]{64}$/i.test(revision) || !Array.isArray(cleanup)) return;

  const copies = new Set([String(photo_id)]);
  const identities = new Set([uuid]);
  const frames = tiles.map((tile, index) => {
    const variant = variants[index - 1];
    const label = variant?.label ?? "Baseline";
    const preview = previews[index], record = cleanup[index];
    if (tile.error || !("stats" in tile) || !tile.stats || !preview?.image
      || preview.image.data.length > 4 * Math.ceil(1024 * 1024 / 3)
      || preview.photo_id !== photo_id || preview.revision !== revision || preview.label !== label
      || preview.rendered_by !== "export" || preview.freshness !== "at_render"
      || !record?.copy_id || record.copy_id !== preview.copy_id || copies.has(record.copy_id)
      || !record.uuid || record.uuid !== preview.copy_uuid || identities.has(record.uuid)
      || record.removed !== true || record.render_folder != null || record.error != null) {
      return { label, error: tile.error || "Export or copy identity could not be verified" };
    }
    copies.add(record.copy_id);
    identities.add(record.uuid);
    const { width, height } = tile.stats;
    if (Math.max(width, height) > 512 || width !== tiles[0].stats?.width || height !== tiles[0].stats?.height) {
      return { label, error: "Dimensions differ from the baseline or exceed 512 px" };
    }
    const settings = preview.settings;
    if (variant ? !settings || validateToolArgs("set_develop_settings", { photo_id, settings, expected_revision: revision })
      || !matchesPatch(variant.settings, settings) : settings !== undefined) {
      return { label, error: "Saved settings could not be verified" };
    }
    return { label, copy_id: record.copy_id, settings, data: preview.image.data };
  });
  const verified = result.complete === true && result.view_restored === true && !result.cancelled
    && !result.error && cleanup.length === tiles.length && frames.every(frame => !frame.error);
  return { photo_id, catalog_id, uuid, revision, frames, verified, requested: { photo_id: request.photo_id, variants } };
}
