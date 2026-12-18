import { randomUUID } from "node:crypto";
import jpeg from "jpeg-js";
import type { CallOptions, Dispatcher } from "./dispatcher.js";
import { measurePreview } from "./photo-stats.js";

type PhotoId = string | number;
export interface DuplicateGroupArgs {
  photo_ids: PhotoId[];
  time_window_seconds?: number;
  max_hamming_distance?: number;
  rank_keepers?: boolean;
  more_pages?: boolean;
  continuation?: string;
}

interface Sample {
  photo_id: PhotoId;
  capture_time: number;
  hash: boolean[];
  metrics?: { sharpness: number; clipped_fraction: number; width: number; height: number };
}
type Entry = Sample | { photo_id: PhotoId; reason: string } | { pending: PhotoId };
interface Snapshot {
  entries: Map<string, Entry>;
  window: number;
  distance: number;
  generation: number;
  expires: number;
}

function hashPreview({ width, height, data }: jpeg.RawImageData<Uint8Array>): boolean[] {
  const cells = new Float64Array(72);
  const dx = width / 9, dy = height / 8;
  for (let y = 0; y < 8; y++) {
    for (let x = 0; x < 9; x++) {
      let total = 0;
      for (let sy = Math.floor(y * dy); sy < Math.ceil((y + 1) * dy); sy++) {
        const wy = Math.min(sy + 1, (y + 1) * dy) - Math.max(sy, y * dy);
        for (let sx = Math.floor(x * dx); sx < Math.ceil((x + 1) * dx); sx++) {
          const wx = Math.min(sx + 1, (x + 1) * dx) - Math.max(sx, x * dx);
          const i = (Math.min(height - 1, sy) * width + Math.min(width - 1, sx)) * 3;
          total += (0.2126 * data[i] + 0.7152 * data[i + 1] + 0.0722 * data[i + 2]) * wx * wy;
        }
      }
      cells[y * 9 + x] = total / (dx * dy);
    }
  }
  return Array.from({ length: 64 }, (_, i) => {
    const offset = Math.floor(i / 8) * 9 + i % 8;
    return cells[offset] > cells[offset + 1];
  });
}

function samplePreview(response: unknown, id: PhotoId, rank: boolean): Sample {
  const result = response as { photo_id?: PhotoId; capture_time?: unknown; image?: { data?: unknown; mime_type?: unknown } } | undefined;
  if (typeof result?.capture_time !== "number" || !Number.isFinite(result.capture_time)) {
    throw new Error("No raw capture time");
  }
  if (result.image?.mime_type !== "image/jpeg" || typeof result.image.data !== "string") {
    throw new Error("Plugin returned no JPEG preview");
  }
  const image = jpeg.decode(Buffer.from(result.image.data, "base64"), {
    useTArray: true, formatAsRGBA: false, maxResolutionInMP: 16, maxMemoryUsageInMB: 128,
  });
  const sample: Sample = { photo_id: result.photo_id ?? id, capture_time: result.capture_time, hash: hashPreview(image) };
  if (rank) {
    // Match the duplicate preview request instead of enlarging tiny thumbnails to 512 px.
    const { sharpness, shadow_fraction, highlight_fraction, width, height } = measurePreview(image, undefined, 64);
    sample.metrics = { sharpness, clipped_fraction: Math.round((shadow_fraction + highlight_fraction) * 1e6) / 1e6, width, height };
  }
  return sample;
}

function chronological(a: Sample, b: Sample) {
  if (a.capture_time !== b.capture_time) return a.capture_time - b.capture_time;
  const left = String(a.photo_id), right = String(b.photo_id);
  return left.length - right.length || (left < right ? -1 : left > right ? 1 : 0);
}

function groupSamples(samples: Sample[], window: number, distance: number) {
  const groups: Sample[][] = [];
  for (const sample of samples) {
    const group = groups.find(group => group.every(member =>
      Math.abs(member.capture_time - sample.capture_time) <= window
      && member.hash.reduce((sum, bit, i) => sum + Number(bit !== sample.hash[i]), 0) <= distance));
    if (group) group.push(sample);
    else groups.push([sample]);
  }
  return groups;
}

function rankGroup(group: Sample[], complete: boolean) {
  const candidates = group.map(({ photo_id, metrics }) => ({ photo_id, ...metrics! }));
  // Stable sort leaves exact ties in capture time and ID order.
  candidates.sort((a, b) => b.sharpness - a.sharpness || a.clipped_fraction - b.clipped_fraction);
  const [best, next] = candidates;
  const reasons = [];
  if (!complete) reasons.push("incomplete");
  if (best.sharpness === next.sharpness && best.clipped_fraction === next.clipped_fraction) reasons.push("tie");
  else if (best.sharpness <= next.sharpness * 1.1) reasons.push("small_sharpness_gap");
  if (candidates.some(c => c.clipped_fraction < best.clipped_fraction)) reasons.push("more_clipping");
  if (candidates.some(c => c.width !== best.width || c.height !== best.height)) reasons.push("different_preview_sizes");
  const photo_ids = candidates.map(c => c.photo_id);
  return {
    photo_ids, candidates, complete,
    suggested_keeper: complete && !reasons.includes("tie") ? best.photo_id : null,
    confidence: reasons.length ? "low" : "medium",
    needs_review: reasons.length > 0, review_reasons: reasons,
    contact_sheets: Array.from({ length: Math.ceil(photo_ids.length / 20) }, (_, i) =>
      ({ photo_ids: photo_ids.slice(i * 20, i * 20 + 20), contact_sheet: true })),
  };
}

export function createDuplicateFinder(dispatcher: Pick<Dispatcher, "call">, connectionGeneration = () => 0) {
  const snapshots = new Map<string, Snapshot>();
  return async (args: DuplicateGroupArgs, options?: CallOptions) => {
    const generation = connectionGeneration();
    const now = performance.now();
    const deadline = now + 25_000;
    for (const [token, snapshot] of snapshots) {
      if (snapshot.expires <= now || snapshot.generation !== generation) snapshots.delete(token);
    }
    const previous = args.continuation ? snapshots.get(args.continuation) : undefined;
    if (args.continuation && !previous) {
      throw new Error("Unknown or expired continuation. Restart the ranked read.");
    }
    const rank = args.rank_keepers ?? !!previous;
    if (!rank && (previous || args.more_pages)) throw new Error("Paging requires rank_keepers");
    const window = args.time_window_seconds ?? previous?.window ?? 5;
    const distance = args.max_hamming_distance ?? previous?.distance ?? 10;
    if (previous && (window !== previous.window || distance !== previous.distance)) {
      throw new Error("Cannot change thresholds during a ranked read");
    }

    // Copy on write so cancellation and concurrent retries leave the input token intact.
    const entries = new Map(previous?.entries);
    const ids = [...new Map(args.photo_ids.map(id => [String(id), id])).values()];
    for (const id of ids) {
      if (rank && String(id).length > 4096) throw new Error("Ranked IDs or paths must fit in 4096 characters");
      if (!entries.has(String(id))) entries.set(String(id), { pending: id });
    }
    if (entries.size > 500) throw new Error("Ranked reads support up to 500 distinct IDs or paths");
    const checkRead = () => {
      if (options?.signal?.aborted) throw new Error("Request cancelled");
      if (rank && connectionGeneration() !== generation) throw new Error("Connection changed. Restart the ranked read.");
    };
    for (const id of ids) {
      checkRead();
      const key = String(id);
      const entry = entries.get(key)!;
      if ("hash" in entry) continue;
      const remaining = deadline - performance.now();
      if (remaining <= 0) break;
      try {
        const response = await dispatcher.call("find_duplicate_groups", { photo_ids: [id] }, remaining, options);
        if (performance.now() >= deadline) break;
        if (response.error) throw new Error(response.error);
        entries.set(key, samplePreview(response.result, id, rank));
      } catch (error) {
        if (performance.now() >= deadline) break;
        const reason = error instanceof Error ? error.message : String(error);
        entries.set(key, { photo_id: id, reason: rank ? reason.slice(0, 512) : reason });
      }
    }
    checkRead();

    const unique = new Map<string, Sample>();
    const unprocessed = [], remaining_ids = [];
    for (const entry of entries.values()) {
      if ("pending" in entry) remaining_ids.push(entry.pending);
      else if ("reason" in entry) unprocessed.push(entry);
      else if (!unique.has(String(entry.photo_id))) unique.set(String(entry.photo_id), entry);
    }
    const complete = !remaining_ids.length && !args.more_pages && (!rank || !unprocessed.length);
    const samples = [...unique.values()];
    // Regroup all samples, including prior singletons, because a new page can split a chain.
    if (rank) samples.sort(chronological);
    const groups = groupSamples(samples, window, distance);
    let continuation;
    if (rank && !complete) {
      if (snapshots.size >= 16) snapshots.delete(snapshots.keys().next().value!);
      continuation = randomUUID();
      snapshots.set(continuation, { entries, window, distance, generation, expires: performance.now() + 300_000 });
    }
    return {
      groups: groups.filter(group => group.length >= 2).map(group => rank
        ? rankGroup(group, complete) : { photo_ids: group.map(sample => sample.photo_id) }),
      photos: groups.flat().map(({ photo_id, capture_time }) => ({ photo_id, capture_time })),
      unprocessed, complete, remaining_ids, continuation,
      ...(rank && { approval_required: true, ranking_basis: "Cached JPEG sharpness descending, then clipped luma fraction ascending. Review with get_photo_previews before requesting approval." }),
      time_window_seconds: window, max_hamming_distance: distance,
    };
  };
}
