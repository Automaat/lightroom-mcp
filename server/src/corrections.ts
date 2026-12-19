import jpeg from "jpeg-js";
import { alignment, dustSpots, type Point, type Segment } from "./correction-features.js";

export type CorrectionRequest = { uuid: string; catalog_id: string; allow_processing: true };
type Crop = { left: number; top: number; right: number; bottom: number };
type Preview = {
  catalog_id: string; uuid: string; photo_id: number; orientation?: string; lastEditTime?: number;
  displayed_crop?: Crop; mapping_error?: string; rendered_by: string;
  cropped_width?: number; cropped_height?: number;
  image?: { data: string; mime_type: string };
};

function sample(encoded: string) {
  if (encoded.length > 4_900_000) throw new Error("Oversized correction preview");
  const source = jpeg.decode(Buffer.from(encoded, "base64"), {
    useTArray: true, maxResolutionInMP: 4, maxMemoryUsageInMB: 128,
  });
  const edge = Math.max(source.width, source.height);
  if (edge > 2000 || Math.min(source.width, source.height) < 64) throw new Error("Unsupported correction preview size");
  const scale = Math.min(1, 768 / edge);
  const width = Math.round(source.width * scale), height = Math.round(source.height * scale);
  const data = Buffer.alloc(width * height * 4);
  const luma = new Uint8Array(width * height);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = y * width + x;
      const sx = Math.floor((x + 0.5) * source.width / width);
      const sy = Math.floor((y + 0.5) * source.height / height);
      const j = (sy * source.width + sx) * 4;
      for (let c = 0; c < 4; c++) data[i * 4 + c] = source.data[j + c];
      luma[i] = 0.2126 * data[i * 4] + 0.7152 * data[i * 4 + 1] + 0.0722 * data[i * 4 + 2];
    }
  }
  return { width, height, data, luma, source_width: source.width, source_height: source.height };
}

function mappingError(preview: Preview, width: number, height: number) {
  if (preview.mapping_error) return preview.mapping_error;
  const { cropped_width: w, cropped_height: h } = preview;
  if (!w || !h || w <= 0 || h <= 0) return "Current cropped dimensions unavailable";
  // Compare decoded pixels, allowing for rounding in Lightroom's thumbnail.
  if (Math.abs(width * h / (height * w) - 1) > 0.02) return "Preview does not match current crop";
  return undefined;
}

function fullFrameGuides(lines: Segment[], crop?: Crop) {
  if (!crop || !(crop.left >= 0 && crop.left < crop.right && crop.right <= 1
    && crop.top >= 0 && crop.top < crop.bottom && crop.bottom <= 1)) return [];
  const point = (p: Point) => ({
    x: crop.left + p.x * (crop.right - crop.left),
    y: crop.top + p.y * (crop.bottom - crop.top),
  });
  const guides = lines.map(l => ({ start: point(l.start), end: point(l.end) }));
  return guides.every(g => Math.hypot(g.start.x - g.end.x, g.start.y - g.end.y) >= 0.02) ? guides : [];
}

function overlay(frame: ReturnType<typeof sample>, dust: ReturnType<typeof dustSpots>, edges: ReturnType<typeof alignment>) {
  const { width, height, data } = frame;
  function paint(x: number, y: number, color: number) {
    for (let row = Math.floor(y) - 1; row <= Math.floor(y) + 1; row++) {
      for (let col = Math.floor(x) - 1; col <= Math.floor(x) + 1; col++) {
        if (row >= 0 && row < height && col >= 0 && col < width) data.writeUInt32BE(color, (row * width + col) * 4);
      }
    }
  }
  function line({ start, end }: Segment, color: number) {
    const n = Math.max(width, height);
    for (let i = 0; i <= n; i++) {
      paint((start.x + (end.x - start.x) * i / n) * width, (start.y + (end.y - start.y) * i / n) * height, color);
    }
  }
  if (edges.horizon) line(edges.horizon.edge, 0xffc000ff);
  for (const edge of edges.verticals) line(edge, 0x00ffffff);
  for (const spot of dust) {
    const r = spot.radius_px + 4;
    for (let t = 0; t < 2 * Math.PI; t += 0.05) {
      paint(spot.x * width + r * Math.cos(t), spot.y * height + r * Math.sin(t), 0xff0080ff);
    }
  }
  return { mime_type: "image/jpeg", data: jpeg.encode({ data, width, height }, 90).data.toString("base64") };
}

export function suggestCorrections(result: unknown, request: CorrectionRequest) {
  const preview = result as Preview | undefined;
  if (request.allow_processing !== true || preview?.uuid !== request.uuid || preview?.catalog_id !== request.catalog_id
    || preview?.rendered_by !== "cache" || preview.image?.mime_type !== "image/jpeg" || typeof preview.image.data !== "string") {
    throw new Error("Expected an approved cached JPEG for the requested photo and catalog");
  }
  const frame = sample(preview.image.data);
  const { width, height, source_width, source_height } = frame;
  const dust = dustSpots(frame);
  const edges = alignment(frame);
  const unavailable = mappingError(preview, source_width, source_height);
  const guides = fullFrameGuides(edges.verticals, unavailable ? undefined : preview.displayed_crop);
  return {
    photo_id: preview.photo_id, uuid: preview.uuid, catalog_id: preview.catalog_id, lastEditTime: preview.lastEditTime,
    orientation: preview.orientation, rendered_by: "cache", freshness: "unknown",
    width, height, source_width, source_height,
    coordinates: "0–1 from displayed JPEG top left. Pink dust rings (radius in overlay pixels), gold horizon, cyan verticals.",
    confidence_basis: "0–1 heuristic. Spot contrast against a smooth surround or fraction of scans supporting a line. Scene detail can mimic either.",
    dust: { advisory_only: true, candidates: dust, confidence: dust[0]?.confidence ?? 0 },
    horizon: edges.horizon ?? { edge: null, confidence: 0 },
    upright: {
      edges: edges.verticals, confidence: edges.confidence, displayed_crop: preview.displayed_crop,
      full_frame_guides: guides,
      ...(guides.length === 0 && { unavailable: unavailable ?? (edges.verticals.length ? "No reliable crop mapping" : "No clear vertical pair") }),
    },
    approval_required: true,
    review: "No edits. Check the current photo, crop, lens and orientation against this possibly stale preview. A moved crop with the same aspect ratio is undetectable. Obtain separate explicit approval. Use only checked set_upright_guides with verified full_frame_guides. Horizon is a visual rotation, never a raw setting. Review numeric edits via preview_batch then approve_batch. Inspect dust manually.",
    image: overlay(frame, dust, edges),
  };
}
