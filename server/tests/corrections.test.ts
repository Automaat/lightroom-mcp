import { expect, it } from "@jest/globals";
import { readFileSync } from "node:fs";
import jpeg from "jpeg-js";
import { suggestCorrections } from "../src/corrections.js";
import { createCallToolHandler } from "../src/tool-handler.js";
import { validateToolArgs } from "../src/validate-args.js";

const request = { catalog_id: "a".repeat(64), uuid: "uuid-42", allow_processing: true } as const;
const preview = { ...request, rendered_by: "cache", photo_id: 42, orientation: "AB",
  cropped_width: 3200, cropped_height: 2400,
  displayed_crop: { left: 0.1, right: 0.9, top: 0.1, bottom: 0.9 } };
function scene(value: (x: number, y: number) => number, width = 400, height = 300) {
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      data.fill(value(x, y), i, i + 3);
      data[i + 3] = 255;
    }
  }
  return { data: jpeg.encode({ data, width, height }, 95).data.toString("base64"), mime_type: "image/jpeg" };
}

const sample = scene((x, y) => {
  if (Math.hypot(x - 160, y - 64) < 5 || Math.hypot(x - 336, y - 216) < 9) return 50;
  if (Math.abs(x - (60 + y / 12)) < 3 || Math.abs(x - (310 - y / 10)) < 3) return 15;
  return y < 120 + 0.05 * x ? 220 : 125;
});
const inspect = (image: typeof sample, extra = {}) => suggestCorrections({ ...preview, image, ...extra }, request);

it("proposes two spots, a signed visual turn and a checked-tool-compatible pair in the full displayed frame", () => {
  const result = inspect(sample);
  expect(result.dust.advisory_only).toBe(true);
  expect(result.dust.candidates).toHaveLength(2);
  const [a, b] = result.dust.candidates.sort((p, q) => p.x - q.x);
  expect(a.x).toBeCloseTo(0.4, 2);
  expect(a.y).toBeCloseTo(64 / 300, 2);
  expect(b.x).toBeCloseTo(0.84, 2);
  expect(b.y).toBeCloseTo(0.72, 2);
  expect(a.confidence).toBeGreaterThan(0.7);
  expect(result.horizon).toMatchObject({ counterclockwise_degrees: expect.closeTo(2.86, 1) });
  expect(result.upright.confidence).toBeGreaterThan(0.9);
  const guides = result.upright.full_frame_guides;
  expect(validateToolArgs("set_upright_guides", { photo_id: 42, guides })).toBeNull();
  expect(guides[0].start.x).toBeCloseTo(0.22, 1);
  expect(guides[1].end.x).toBeCloseTo(0.66, 1);
  expect(guides[0].start.y).toBeCloseTo(0.1, 2);
  expect(guides[1].end.y).toBeCloseTo(0.9, 1);
  const overlay = jpeg.decode(Buffer.from(result.image.data, "base64"));
  expect([overlay.width, overlay.height]).toEqual([400, 300]);
  const pixel = (x: number, y: number) => [...overlay.data.subarray(4 * (y * 400 + x), 4 * (y * 400 + x) + 3)];
  const [red, green] = pixel(Math.floor(a.x * 400) + a.radius_px + 4, Math.floor(a.y * 300));
  expect(red - green).toBeGreaterThan(130);
  const [gold, , blue] = pixel(200, 130);
  expect(gold - blue).toBeGreaterThan(100);
  const [r, g] = pixel(Math.floor(result.upright.edges[0].start.x * 400), 2);
  expect(g - r).toBeGreaterThan(100);
});

it("keeps the overlay in a mirrored portrait JPEG and withholds unsafe mappings", () => {
  const image = scene((x, y) => y < 150 - 0.1 * x ? 230 : 100, 240, 400);
  const mirror = inspect(image, { orientation: "AD", cropped_width: 2400, cropped_height: 4000 });
  expect(mirror.horizon).toMatchObject({ counterclockwise_degrees: expect.closeTo(-5.71, 1) });
  expect(mirror.horizon.edge?.start.y).toBeCloseTo(0.375, 2);
  for (const extra of [{ mapping_error: "Lens distortion cannot be inverted" }, { mapping_error: "Rotated crop" },
    { displayed_crop: undefined }, { displayed_crop: { ...preview.displayed_crop, right: 0.11, bottom: 0.11 } }]) {
    const { upright } = inspect(sample, extra);
    expect(upright.edges).toHaveLength(2);
    expect(upright.full_frame_guides).toEqual([]);
    expect(upright.unavailable).toBeTruthy();
  }
});

it("withholds full guides when the actual cached JPEG disagrees with the current crop", () => {
  const image = scene((x, y) => x < 90 + y / 12 || x > 465 - y / 10 ? 50 : 210, 600, 400);
  const current = { displayed_crop: { left: 0.25, top: 0, right: 0.75, bottom: 1 },
    cropped_width: 3000, cropped_height: 4000 };
  const { upright } = inspect(image, current);
  expect(upright.edges).toHaveLength(2);
  expect(upright.full_frame_guides).toEqual([]);
  expect(upright.unavailable).toMatch(/does not match current crop/);
  expect(inspect(image, { cropped_width: undefined }).upright.full_frame_guides).toEqual([]);
  expect(inspect(image, { cropped_width: 3599 }).upright.full_frame_guides).toHaveLength(2);
});

it("abstains on flat, ambiguous and real textured scenes", () => {
  // Unmodified 160x120 thumbnail, bytes [43242,53698) of arw_14bit, CC0-1.0.
  // Source URL and parent checksum in tests/e2e/live/manifest.json.
  const real = readFileSync("tests/fixtures/cc0-sony-thumbnail.jpg");
  for (const image of [scene(() => 114), scene((x, y) => y < 60 + x / 10 || y > 235 - x / 10 ? 60 : 220),
    { data: real.toString("base64"), mime_type: "image/jpeg" }]) {
    expect(inspect(image)).toMatchObject({
      dust: { candidates: [], confidence: 0 }, horizon: { edge: null, confidence: 0 },
      upright: { edges: [], confidence: 0, full_frame_guides: [] },
    });
  }
});

it("accepts only explicit processing consent and never sends an edit or the overlay to the plug-in", async () => {
  const calls: unknown[] = [];
  const run = createCallToolHandler({ isReady: () => true, dispatcher: {
    call: async (name, args) => {
      calls.push([name, args]);
      return { id: "1", result: { ...preview, image: sample } };
    },
  } });
  for (const extra of [{ allow_processing: false }, { allow_processing: undefined }, { apply: true },
    { catalog_id: "" }, { uuid: "" }, { render: "export" }]) {
    expect((await run("suggest_corrections", { ...request, ...extra })).isError).toBe(true);
  }
  expect(calls).toEqual([]);
  const reply = await run("suggest_corrections", request);
  expect(calls).toEqual([["suggest_corrections", request]]);
  expect(reply.content[1]).toMatchObject({ type: "image", mimeType: "image/jpeg" });
  expect(JSON.parse(reply.content[0].text)).toMatchObject({ approval_required: true, freshness: "unknown" });
  expect(reply.content[0].text).not.toContain("base64");
  for (const extra of [{ catalog_id: "b".repeat(64) }, { uuid: "uuid-43" }, { rendered_by: "export" }]) {
    expect(() => inspect(sample, extra)).toThrow(/approved cached/);
  }
});
