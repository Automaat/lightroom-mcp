import jpeg from "jpeg-js";
import type { CallOptions, Dispatcher } from "./dispatcher.js";
import { pixelBounds, type PreviewRegion } from "./preview-region.js";

type NamedRegion = PreviewRegion & { name: string };
export interface PhotoStatsArgs {
  photo_ids: (string | number)[];
  regions?: NamedRegion[];
}

const BINS = 64;
const LONG_EDGE = 512;
const rounded = (value: number) => Math.round(value * 1e6) / 1e6;

const linear = Array.from({ length: 256 }, (_, i) => {
  const c = i / 255;
  return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
});

function labCurve(t: number) {
  return t > (6 / 29) ** 3 ? Math.cbrt(t) : t / (3 * (6 / 29) ** 2) + 4 / 29;
}

function laplacianVariance(
  luma: Float64Array, stride: number, { left, top, width, height }: ReturnType<typeof pixelBounds>,
) {
  let sum = 0, squares = 0, count = 0;
  for (let y = top + 1; y < top + height - 1; y++) {
    for (let x = left + 1; x < left + width - 1; x++) {
      const i = y * stride + x;
      const value = luma[i - 1] + luma[i + 1] + luma[i - stride] + luma[i + stride] - 4 * luma[i];
      sum += value;
      squares += value * value;
      count++;
    }
  }
  return count < 2 ? null : rounded(Math.max(0, squares / count - (sum / count) ** 2));
}

function regionStats(
  image: { width: number; height: number; data: Uint8Array }, luma: Float64Array, region: NamedRegion,
) {
  const bounds = pixelBounds(region, image);
  const { left, top, width, height } = bounds;
  const pixels = width * height;
  const shadows = [0, 0, 0], highlights = [0, 0, 0];
  let lightness = 0, aSum = 0, bSum = 0, chroma = 0;
  for (let y = top; y < top + height; y++) {
    for (let x = left; x < left + width; x++) {
      const i = (y * image.width + x) * 3;
      for (let c = 0; c < 3; c++) {
        if (image.data[i + c] <= 1) shadows[c]++;
        if (image.data[i + c] >= 254) highlights[c]++;
      }
      // Linear sRGB to XYZ relative to D65, then CIELAB.
      const r = linear[image.data[i]], g = linear[image.data[i + 1]], b = linear[image.data[i + 2]];
      const fx = labCurve((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047);
      const fy = labCurve(0.2126729 * r + 0.7151521 * g + 0.0721750 * b);
      const fz = labCurve((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883);
      const aStar = 500 * (fx - fy), bStar = 200 * (fy - fz);
      lightness += 116 * fy - 16;
      aSum += aStar;
      bSum += bStar;
      chroma += Math.sqrt(aStar * aStar + bStar * bStar);
    }
  }
  const sharpness = laplacianVariance(luma, image.width, bounds);
  const clipping = (c: number) => ({
    shadow_fraction: rounded(shadows[c] / pixels), highlight_fraction: rounded(highlights[c] / pixels),
  });
  return {
    name: region.name, ...bounds,
    clipping: { red: clipping(0), green: clipping(1), blue: clipping(2) },
    cast: { a: rounded(aSum / pixels), b: rounded(bSum / pixels) },
    lightness: rounded(lightness / pixels), colorfulness: rounded(chroma / pixels),
    sharpness,
    ...(sharpness === null && { unavailable: { sharpness: "Need at least two interior JPEG pixels" } }),
  };
}

export function photoStats(encoded: string, regions?: NamedRegion[]) {
  const image = jpeg.decode(Buffer.from(encoded, "base64"), {
    useTArray: true, formatAsRGBA: false, maxResolutionInMP: 16, maxMemoryUsageInMB: 128,
  });
  return measurePreview(image, regions);
}

export function measurePreview(image: jpeg.RawImageData<Uint8Array>, regions?: NamedRegion[], longEdge = LONG_EDGE) {
  const { width, height, data } = image;
  const luma = new Float64Array(width * height);
  const histogram = Array<number>(BINS).fill(0);
  let shadows = 0, highlights = 0, sum = 0;
  for (let i = 0; i < luma.length; i++) {
    const value = 0.2126 * data[i * 3] + 0.7152 * data[i * 3 + 1] + 0.0722 * data[i * 3 + 2];
    luma[i] = value;
    histogram[Math.min(BINS - 1, Math.floor(value / 4))]++;
    if (value <= 1) shadows++;
    if (value >= 254) highlights++;
    sum += value;
  }
  const scale = longEdge / Math.max(width, height);
  const targetWidth = Math.max(3, Math.round(width * scale));
  const targetHeight = Math.max(3, Math.round(height * scale));
  const resized = new Float64Array(targetWidth * targetHeight);
  const dx = width / targetWidth, dy = height / targetHeight;
  for (let y = 0; y < targetHeight; y++) {
    for (let x = 0; x < targetWidth; x++) {
      let total = 0;
      for (let sy = Math.floor(y * dy); sy < Math.ceil((y + 1) * dy); sy++) {
        const wy = Math.min(sy + 1, (y + 1) * dy) - Math.max(sy, y * dy);
        for (let sx = Math.floor(x * dx); sx < Math.ceil((x + 1) * dx); sx++) {
          const wx = Math.min(sx + 1, (x + 1) * dx) - Math.max(sx, x * dx);
          total += luma[Math.min(height - 1, sy) * width + Math.min(width - 1, sx)] * wx * wy;
        }
      }
      resized[y * targetWidth + x] = total / (dx * dy);
    }
  }
  return {
    width, height,
    measurement_basis: "8-bit JPEG pixels only. HDR gain maps and highlight headroom are not measured.",
    histogram: histogram.map((value) => rounded(value / luma.length)),
    mean_luminance: rounded(sum / luma.length),
    shadow_fraction: rounded(shadows / luma.length),
    highlight_fraction: rounded(highlights / luma.length),
    sharpness: laplacianVariance(resized, targetWidth, {
      left: 0, top: 0, width: targetWidth, height: targetHeight,
    }) ?? 0,
    ...(regions && {
      region_basis: "Rendered 8-bit JPEG pixels, assumed sRGB (ICC ignored), Lab D65. RAW clipping and full-resolution focus unknown.",
      regions: regions.map(region => regionStats(image, luma, region)),
    }),
  };
}

export async function getPhotoStats(
  dispatcher: Pick<Dispatcher, "call">,
  { photo_ids: photoIds, regions }: PhotoStatsArgs,
  options?: CallOptions,
) {
  const results = [];
  for (const photoId of photoIds) {
    if (options?.signal?.aborted) throw new Error("Request cancelled");
    try {
      const response = await dispatcher.call("get_photo_stats", { photo_ids: [photoId] }, undefined, options);
      if (response.error) throw new Error(response.error);
      const preview = response.result as {
        requested_size?: number;
        image?: { data?: unknown; mime_type?: unknown };
      } | undefined;
      if (preview?.image?.mime_type !== "image/jpeg" || typeof preview.image.data !== "string") {
        throw new Error("Plugin returned no JPEG preview");
      }
      const stats = photoStats(preview.image.data, regions);
      // Stats always use the cache. Compare the decoded JPEG before sharpness resampling.
      const requestedSize = preview.requested_size ?? 512;
      results.push({
        photo_id: photoId, rendered_by: "cache", freshness: "unknown",
        requested_size: requestedSize, undersized: Math.max(stats.width, stats.height) < requestedSize,
        ...stats,
      });
    } catch (error) {
      if (options?.signal?.aborted) throw new Error("Request cancelled");
      results.push({ photo_id: photoId, error: error instanceof Error ? error.message : String(error) });
    }
  }
  return { results };
}
