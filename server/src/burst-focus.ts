import type jpeg from "jpeg-js";
import { inferFocus, localPath } from "./local-inference.js";
import { measurePreview } from "./photo-stats.js";
import type { PreviewRegion } from "./preview-region.js";

export interface FocusRequest {
  mode: "subject" | "eyes";
  catalog_id: string;
  allow_processing: true;
}

const kinds = ["subject", "face", "open_eye", "closed_eye"] as const;
interface Detection {
  kind: typeof kinds[number];
  confidence: number;
  region: PreviewRegion;
}

type Output = Awaited<ReturnType<typeof inferFocus>>;
export interface Focus {
  regions: (Detection & { sharpness: number | null })[];
  score: number | null;
  eyes?: "open" | "closed";
  reason?: string;
}

export function detector(env: NodeJS.ProcessEnv, infer = inferFocus) {
  const python = env.LIGHTROOM_MCP_INFERENCE_PYTHON;
  if (!python || !localPath(python)) throw new Error("Configure LIGHTROOM_MCP_INFERENCE_PYTHON.");
  try {
    const { model, sha256 } = JSON.parse(env.LIGHTROOM_MCP_FOCUS ?? "") as { model: string; sha256: string };
    if (localPath(model) && typeof sha256 === "string" && /^[a-f0-9]{64}$/.test(sha256)) {
      return {
        sha256,
        run: (image: string, signal: AbortSignal) => infer(python, model, sha256, image, signal),
      };
    }
  } catch { /* Do not echo local paths. */ }
  throw new Error("Configure LIGHTROOM_MCP_FOCUS with a local model and pinned SHA-256.");
}

function parse(output: Output) {
  if (!output.ok) throw new Error("Focus detector: " + output.error);
  const { shape, values } = output;
  if (shape.length !== 3 || shape[0] !== 1 || shape[1] > 64 || shape[2] !== 6) {
    throw new Error("Expected focus detector output [1,N,6], N up to 64.");
  }
  const detections: Detection[] = [];
  for (let i = 0; i < values.length; i += 6) {
    const [x, y, right, bottom, confidence, label] = values.slice(i, i + 6);
    if (!confidence) continue;
    if (x < 0 || y < 0 || right > 1 || bottom > 1 || right <= x || bottom <= y ||
        confidence < 0 || confidence > 1 || !kinds[label]) throw new Error("Invalid focus detection.");
    detections.push({ kind: kinds[label], confidence, region: { x, y, width: right - x, height: bottom - y } });
  }
  return detections;
}

function inside(eye: PreviewRegion, face: PreviewRegion) {
  return eye.x >= face.x && eye.y >= face.y &&
    eye.x + eye.width <= face.x + face.width && eye.y + eye.height <= face.y + face.height;
}

export function measureFocus(image: jpeg.RawImageData<Uint8Array>, mode: FocusRequest["mode"], output: Output) {
  const boxes = parse(output).filter(d => mode === "subject" ? d.kind === "subject" : d.kind !== "subject");
  // Avoid rescanning every candidate crop when a crowd already rules out a decision.
  const targets = boxes.filter(d => d.kind === "subject" || d.kind === "face");
  const crops = targets.length === 1 && boxes.length <= 3 ? boxes : [];
  const stats = measurePreview(image, crops.map(({ region }, i) => ({ ...region, name: String(i) })), 64);
  const regions = boxes.map((d, i) => {
    const width = d.region.width * image.width, height = d.region.height * image.height;
    const enough = d.kind === "subject" || d.kind === "face"
      ? width >= 96 && height >= 96 : width >= 24 && height >= 12;
    return { ...d, sharpness: enough ? stats.regions?.[i]?.sharpness ?? null : null };
  });
  const uncertain = (reason: string): Focus => ({ regions, score: null, reason });
  function assess(): Focus {
    if (!targets.length) return uncertain("no_detection");
    if (targets.length > 1) return uncertain("multiple_targets");
    if (mode === "eyes" && regions.length !== 3) return uncertain("ambiguous_eyes");
    if (regions.some(d => d.confidence < 0.8)) return uncertain("low_detection_confidence");
    if (regions.some(d => d.sharpness === null)) return uncertain("insufficient_resolution");
    if (regions.some(d => d.sharpness! < 1)) return uncertain("insufficient_detail");
    if (mode === "subject") return { regions, score: regions[0].sharpness };
    const eyes = regions.filter(d => d.kind === "open_eye" || d.kind === "closed_eye")
      .sort((a, b) => a.region.x - b.region.x);
    if (eyes.length !== 2 || !eyes.every(e => inside(e.region, targets[0].region)) ||
        eyes[0].region.x + eyes[0].region.width > eyes[1].region.x) return uncertain("ambiguous_eyes");
    if (eyes[0].kind !== eyes[1].kind) return uncertain("mixed_eye_state");
    return { regions, score: Math.min(eyes[0].sharpness!, eyes[1].sharpness!),
      eyes: eyes[0].kind === "open_eye" ? "open" : "closed" };
  }
  return { stats, focus: assess() };
}

export function rankFocus(candidates: { focus?: Focus; clipped_fraction: number }[], reasons: string[]) {
  for (const { focus } of candidates) {
    if (focus?.reason && !reasons.includes(focus.reason)) reasons.push(focus.reason);
  }
  if (reasons.length) return;
  const eligible = candidates.filter(c => c.focus!.eyes !== "closed");
  if (!eligible.length) {
    reasons.push("all_eyes_closed");
    return;
  }
  candidates.sort((a, b) => Number(a.focus!.eyes === "closed") - Number(b.focus!.eyes === "closed") ||
    b.focus!.score! - a.focus!.score!);
  const [best, next] = candidates;
  if (eligible.length > 1 && best.focus!.score! <= next.focus!.score! * 1.1) reasons.push("small_focus_gap");
  if (candidates.some(c => c.clipped_fraction < best.clipped_fraction)) reasons.push("more_clipping");
}
