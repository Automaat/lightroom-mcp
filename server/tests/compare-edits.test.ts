import { describe, expect, it, jest } from "@jest/globals";
import jpeg from "jpeg-js";
import { createCallToolHandler } from "../src/tool-handler.js";
import type { Dispatcher } from "../src/dispatcher.js";

const variant = { label: "Bright", settings: { Exposure2012: 1 } };
const region = { name: "Left", x: 0, y: 0, width: 0.5, height: 1 };
const args = { photo_id: 8, variants: [variant], regions: [region] };
const call = (dispatch: Dispatcher["call"]) => createCallToolHandler({
  isReady: () => true, dispatcher: { call: dispatch },
});

function preview(label: string, value: number) {
  const data = jpeg.encode({ data: Buffer.alloc(32 * 16 * 4, value), width: 32, height: 16 }).data;
  return { requested_id: label, label, freshness: "at_render", rendered_by: "export",
    image: { mime_type: "image/jpeg", data: data.toString("base64") } };
}

describe("compare_edits", () => {
  it.each([
    { variants: [] },
    { variants: Array.from({ length: 5 }, (_, i) => ({ ...variant, label: String(i) })) },
    { variants: [variant, { ...variant, label: " bright " }] },
    { variants: [{ ...variant, label: "Baseline" }] },
    { variants: [{ ...variant, settings: { Exposure2012: [0, 0, 255, 255] } }] },
    { variants: [{ ...variant, settings: { ToneCurvePV2012: [0, 0, 255] } }] },
    { variants: [{ ...variant, settings: { MaskGroupBasedCorrections: [] } }] },
    { regions: [region, region] },
    { regions: [{ ...region, x: 0.7 }] },
    { render: "cache" },
  ])("rejects malformed or unsafe variants and regions before dispatch (%#)", async patch => {
    const dispatch = jest.fn<Dispatcher["call"]>();
    const result = await call(dispatch)("compare_edits", { ...args, ...patch });
    expect(result.isError).toBe(true);
    expect(dispatch).not.toHaveBeenCalled();
  });

  it("numbers a single sheet and measures the exported JPEGs before tiling", async () => {
    const dispatch = jest.fn<Dispatcher["call"]>().mockResolvedValue({ id: "1", result: {
      complete: true, revision: "source", cleanup: [{ removed: true }, { removed: true }],
      previews: [preview("Baseline", 40), { ...preview("Bright", 180), settings: variant.settings }],
    } });
    const options = { signal: new AbortController().signal };
    const result = await call(dispatch)("compare_edits", args, options);
    expect(dispatch).toHaveBeenCalledWith("compare_edits", { photo_id: 8, variants: [variant] }, undefined, options);
    expect(result.content).toHaveLength(2);
    expect(result.content[1]).toMatchObject({ type: "image", mimeType: "image/jpeg" });
    expect(result.content[0].text).not.toContain("base64");
    const report = JSON.parse(result.content[0].text) as {
      tiles: { stats: { regions: { lightness: number }[] } }[];
    };
    expect(report).toMatchObject({ complete: true, revision: "source", columns: 2, rows: 1, tiles: [
      { tile: 1, label: "Baseline", stats: { regions: [{ name: "Left", width: 16, height: 16 }] } },
      { tile: 2, label: "Bright", settings: variant.settings, rendered_by: "export" },
    ] });
    expect(report.tiles[1].stats.regions[0].lightness).toBeGreaterThan(report.tiles[0].stats.regions[0].lightness);
  });

  it("keeps cleanup failures and never treats broken tiles as complete", async () => {
    const cleanup = [{ copy_id: "15", removed: false, error: "blocked" }];
    for (const previews of [[], [preview("Baseline", 40)], [preview("wrong", 10), preview("Bright", 20)]]) {
      const result = await call(async () => ({ id: "2", result: {
        complete: false, previews, cleanup, view_restored: false,
      } }))("compare_edits", args);
      expect(JSON.parse(result.content[0].text)).toMatchObject({ complete: false, cleanup, view_restored: false });
      expect(result.content).toHaveLength(previews.length ? 2 : 1);
    }
  });
});
