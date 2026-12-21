import jpeg from "jpeg-js";
import { measurePreview, type PhotoStatsArgs } from "./photo-stats.js";
import { compareReference, type Reference } from "./reference-match.js";
import { decodeComparison } from "./reference-jpeg.js";

type PhotoId = string | number;
interface Preview {
  requested_id: PhotoId;
  photo_id?: number;
  error?: string;
  image?: { mime_type: string; data: string };
}
interface Sheet { width: number; height: number; data: Buffer }

const EDGE = 256;
const CELL_WIDTH = EDGE + 16;
const CELL_HEIGHT = EDGE + 40;
const MAX_BYTES = 3.5 * 1024 * 1024;
const BATCH_BYTES = 8 * 1024 * 1024;

// Five rows of three bits per digit. No system font or native canvas required.
const DIGITS = [
  [7, 5, 5, 5, 7], [2, 6, 2, 2, 7], [7, 1, 7, 4, 7], [7, 1, 7, 1, 7], [5, 5, 7, 1, 1],
  [7, 4, 7, 1, 7], [7, 4, 7, 5, 7], [7, 1, 1, 1, 1], [7, 5, 7, 5, 7], [7, 5, 7, 1, 7],
];

function label(sheet: Sheet, x: number, y: number, number: number) {
  const digits = String(number);
  let left = x + EDGE / 2 - (digits.length * 16 - 4) / 2;
  for (const digit of digits) {
    DIGITS[Number(digit)].forEach((bits, row) => {
      for (let col = 0; col < 3; col++) {
        if (!(bits & (4 >> col))) continue;
        for (let dy = 0; dy < 4; dy++) {
          const offset = ((y + EDGE + 6 + row * 4 + dy) * sheet.width + left + col * 4) * 4;
          sheet.data.fill(255, offset, offset + 16);
        }
      }
    });
    left += 16;
  }
}

function draw(sheet: Sheet, x: number, y: number, source: jpeg.RawImageData<Uint8Array>) {
  const edge = Math.max(source.width, source.height);
  if (!source.width || !source.height || edge > 2000) throw new Error("Invalid preview dimensions (max edge 2000 px)");
  const width = Math.max(1, Math.round(EDGE * source.width / edge));
  const height = Math.max(1, Math.round(EDGE * source.height / edge));
  const left = x + Math.floor((EDGE - width) / 2);
  const top = y + Math.floor((EDGE - height) / 2);
  // Average each source rectangle so fine detail survives thumbnail reduction.
  for (let row = 0; row < height; row++) {
    const y0 = Math.floor(row * source.height / height);
    const y1 = Math.max(y0 + 1, Math.floor((row + 1) * source.height / height));
    for (let col = 0; col < width; col++) {
      const x0 = Math.floor(col * source.width / width);
      const x1 = Math.max(x0 + 1, Math.floor((col + 1) * source.width / width));
      let r = 0, g = 0, b = 0;
      for (let sy = y0; sy < y1; sy++) {
        for (let sx = x0; sx < x1; sx++) {
          const i = (sy * source.width + sx) * 3;
          r += source.data[i];
          g += source.data[i + 1];
          b += source.data[i + 2];
        }
      }
      const count = (x1 - x0) * (y1 - y0);
      const offset = ((top + row) * sheet.width + left + col) * 4;
      sheet.data[offset] = Math.round(r / count);
      sheet.data[offset + 1] = Math.round(g / count);
      sheet.data[offset + 2] = Math.round(b / count);
    }
  }
}

export function contactSheet(result: unknown, ids: PhotoId[], measure?: Pick<PhotoStatsArgs, "regions"> & { reference?: Reference }) {
  const batch = result as { previews?: Preview[]; complete?: boolean } | null;
  if (!Array.isArray(batch?.previews) || ids.length < 1 || ids.length > 20 || batch.previews.length > ids.length) {
    throw new Error("Expected an ordered batch of 1–20 previews");
  }
  const previews = batch.previews;
  const columns = Math.ceil(Math.sqrt(ids.length));
  const rows = Math.ceil(ids.length / columns);
  const width = columns * CELL_WIDTH, height = rows * CELL_HEIGHT;
  const sheet = { width, height, data: Buffer.alloc(width * height * 4, 32) };
  let budget = BATCH_BYTES;
  // Keep the original slots, including duplicate IDs and the unprocessed tail.
  const tiles = ids.map((requested_id, index) => {
    const tile = index + 1;
    const x = (index % columns) * CELL_WIDTH + 8;
    const y = Math.floor(index / columns) * CELL_HEIGHT + 8;
    label(sheet, x, y, tile);
    const preview = previews[index];
    if (!preview || preview.requested_id !== requested_id) {
      return { tile, requested_id, error: "No matching preview returned" };
    }
    const { image, ...metadata } = preview;
    if (preview.error) return { ...metadata, tile };
    try {
      if (image?.mime_type !== "image/jpeg" || typeof image.data !== "string") throw new Error("Missing JPEG preview");
      const limit = Math.min(MAX_BYTES, budget);
      if (image.data.length > 4 * Math.ceil(limit / 3)) throw new Error("Preview exceeds JPEG byte budget");
      const encoded = Buffer.from(image.data, "base64");
      if (encoded.length > limit) throw new Error("Preview exceeds JPEG byte budget");
      budget -= encoded.length;
      if (measure?.reference) {
        const source = decodeComparison(encoded);
        draw(sheet, x, y, source);
        return { ...metadata, tile, ...compareReference(source, measure.reference, measure.regions) };
      }
      const source = jpeg.decode(encoded, {
        useTArray: true, formatAsRGBA: false, maxResolutionInMP: 4, maxMemoryUsageInMB: 128,
      });
      draw(sheet, x, y, source);
      return { ...metadata, tile, ...(measure && { stats: measurePreview(source, measure.regions) }) };
    } catch (error) {
      return { ...metadata, tile, error: error instanceof Error ? error.message : String(error) };
    }
  });
  const encoded = jpeg.encode(sheet, 85).data;
  if (encoded.length > MAX_BYTES) throw new Error("Contact sheet exceeds the 3.5 MiB byte limit");
  return {
    width, height, columns, rows, tiles, bytes: encoded.length,
    complete: batch.complete, remaining_ids: ids.slice(previews.length),
    image: { mime_type: "image/jpeg", data: encoded.toString("base64") },
  };
}
