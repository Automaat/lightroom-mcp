import { readFile } from "node:fs/promises";
import path from "node:path";
import jpeg from "jpeg-js";
import type { CallOptions, Dispatcher } from "./dispatcher.js";
import { decodeRaw, displayNoise, noiseModel } from "./raw-noise.js";
import { measureTilt } from "./tilt.js";

export const MEASURES = ["tones", "tilt", "noise"] as const;
export interface MeasureArgs { photo_ids: (string | number)[]; measure?: (typeof MEASURES)[number][] }

type Basic = Record<string, unknown>;
type Metadata = { path?: string; developSettings?: { basic?: Basic } };
const PREVIEW_EDGE = 1024;
const TIME_BUDGET_MS = 200_000;
const percent = (count: number, total: number) => Math.round(10_000 * count / total) / 100;
const message = (e: unknown) => e instanceof Error ? e.message : String(e);

export function measureJpeg(encoded: string, tones: boolean, tilt: boolean) {
  const { width, height, data } = jpeg.decode(Buffer.from(encoded, "base64"), {
    useTArray: true, formatAsRGBA: false, maxResolutionInMP: 16, maxMemoryUsageInMB: 128,
  });
  const luma = new Uint8Array(width * height), histogram = new Uint32Array(256);
  let white = 0, black = 0;
  for (let i = 0, p = 0; i < luma.length; i++, p += 3) {
    const r = data[p], g = data[p + 1], b = data[p + 2];
    histogram[luma[i] = Math.round(0.2126 * r + 0.7152 * g + 0.0722 * b)]++;
    if (Math.min(r, g, b) >= 254) white++;
    if (Math.max(r, g, b) <= 2) black++;
  }
  function level(q: number) {
    let sum = 0;
    return histogram.findIndex(count => (sum += count) > q * luma.length);
  }
  return {
    preview: `${width}x${height}`,
    ...(tones && { tones: {
      white_percent: percent(white, luma.length), black_percent: percent(black, luma.length),
      p1: level(0.01), p25: level(0.25), median: level(0.5), p75: level(0.75), p99: level(0.99),
    } }),
    ...(tilt && { tilt: measureTilt({ width, height, luma }) }),
  };
}

// Some network volumes find a name only in the Unicode form it was stored in.
async function readOriginal(file: string) {
  for (const name of new Set([file, file.normalize("NFC"), file.normalize("NFD")])) {
    try {
      return await readFile(name);
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code !== "ENOENT") throw e;
    }
  }
  throw new Error("Original file not found");
}

export async function measureNoise(file: string, basic: Basic = {}) {
  const model = noiseModel(decodeRaw(await readOriginal(file), path.extname(file).slice(1).toLowerCase()));
  const number = (value: unknown) => typeof value === "number" ? value : 0;
  return displayNoise(model, number(basic.exposure), number(basic.shadows));
}

export async function measurePhotos(
  dispatcher: Pick<Dispatcher, "call">, { photo_ids: ids, measure = [...MEASURES] }: MeasureArgs,
  options?: CallOptions, now: () => number = Date.now,
) {
  const started = now();
  const wants = new Set(measure);
  async function call(action: string, params: unknown) {
    const { error, result } = await dispatcher.call(action, params, undefined, options);
    if (error) throw new Error(error);
    return result;
  }
  const results: Record<string, unknown>[] = [];
  for (const photo_id of ids) {
    if (options?.signal?.aborted) throw new Error("Request cancelled");
    if (now() - started >= TIME_BUDGET_MS) break;
    const entry: Record<string, unknown> = { photo_id };
    if (wants.has("tones") || wants.has("tilt")) {
      try {
        const { image } = await call("get_photo_preview", { photo_id, size: PREVIEW_EDGE }) as { image?: { data: string } };
        if (!image) throw new Error("No preview returned");
        Object.assign(entry, measureJpeg(image.data, wants.has("tones"), wants.has("tilt")));
      } catch (e) { entry.preview_error = message(e); }
    }
    if (wants.has("noise")) {
      try {
        const { photos } = await call("get_photo_metadata",
          { photo_ids: [photo_id], sections: ["developSettings"], develop_groups: ["basic"], include_path: true },
        ) as { photos?: Metadata[] };
        const photo = photos?.[0];
        if (!photo?.path) throw new Error("Photo not found");
        entry.noise = await measureNoise(photo.path, photo.developSettings?.basic);
      } catch (e) { entry.noise_error = message(e); }
    }
    results.push(entry);
    options?.onProgress?.({ progress: results.length, total: ids.length });
  }
  const remaining = ids.slice(results.length);
  return { complete: remaining.length === 0, results, ...(remaining.length > 0 && { remaining_ids: remaining }) };
}
