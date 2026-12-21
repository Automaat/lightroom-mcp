import { measurePreview, type PhotoStatsArgs } from "./photo-stats.js";
import type { decodeComparison } from "./reference-jpeg.js";

type Image = ReturnType<typeof decodeComparison>;
type Regions = PhotoStatsArgs["regions"];
const frame = { name: "Frame", x: 0, y: 0, width: 1, height: 1 };

export function measureReference(image: Image, regions: Regions) {
  const stats = measurePreview(image, [frame, ...(regions ?? [])]);
  const [whole, ...named] = stats.regions!;
  return {
    ...stats, profile: image.profile, orientation: image.orientation,
    region_basis: "Oriented 8-bit JPEG, sRGB, Lab D65. Clipping refers to rendered pixels.",
    frame: whole, regions: named,
  };
}

export type Reference = ReturnType<typeof measureReference>;
const rounded = (n: number) => Math.round(n * 1e6) / 1e6;

function difference(target: Reference["frame"], reference: Reference["frame"]) {
  return {
    lightness: rounded(target.lightness - reference.lightness),
    colorfulness: rounded(target.colorfulness - reference.colorfulness),
    a: rounded(target.cast.a - reference.cast.a), b: rounded(target.cast.b - reference.cast.b),
  };
}

export function compareReference(image: Image, reference: Reference, regions: Regions) {
  const stats = measureReference(image, regions);
  return {
    stats,
    minus_reference: {
      frame: difference(stats.frame, reference.frame),
      shadow_fraction: rounded(stats.shadow_fraction - reference.shadow_fraction),
      highlight_fraction: rounded(stats.highlight_fraction - reference.highlight_fraction),
      regions: stats.regions.map((region, i) => ({ name: region.name, ...difference(region, reference.regions[i]) })),
    },
  };
}

function bounded(value: number, limit: number) {
  return Math.min(limit, Math.max(-limit, value));
}

export function proposeEdit(delta: ReturnType<typeof difference>, baseline: Record<string, number>) {
  const settings: Record<string, number> = {};
  const { Exposure2012, Saturation } = baseline;
  // Conservative starting points for another render. Lightroom's response depends on the photo.
  if (Number.isFinite(Exposure2012) && Math.abs(Exposure2012) <= 5 && Math.abs(delta.lightness) >= 1) {
    const next = Math.round(bounded(Exposure2012 - bounded(delta.lightness / 40, 0.5), 5) * 100) / 100;
    if (next !== Exposure2012) settings.Exposure2012 = next;
  }
  if (Number.isInteger(Saturation) && Math.abs(Saturation) <= 100 && Math.abs(delta.colorfulness) >= 1) {
    const next = bounded(Saturation - bounded(Math.round(delta.colorfulness), 10), 100);
    if (next !== Saturation) settings.Saturation = next;
  }
  return Object.keys(settings).length
    ? { label: "Proposed match", settings }
    : null;
}
