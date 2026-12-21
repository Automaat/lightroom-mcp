import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import jpeg from "jpeg-js";
import { Client, InMemoryTransport } from "@modelcontextprotocol/client";
import { createMcpServer } from "../src/create-server.js";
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
      { tile: 2, label: "Bright", settings: variant.settings, rendered_by: "export",
        stats: { measurement_basis: expect.stringMatching(/8-bit JPEG.*HDR.*not measured/) } },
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

describe("comparison resource", () => {
  const uri = "ui://lightroom/comparison-v1.html";
  const name = "compare_edits";
  const revision = "a".repeat(64);
  const original = preview("Baseline", 40), bright = preview("Bright", 180);
  function exported() {
    const cleanup = ["11", "12"].map(copy_id => ({ copy_id, uuid: "copy-" + copy_id, removed: true }));
    return {
      requested_photo_id: 8, photo_id: 8, uuid: "source", catalog_id: "catalog", revision, cleanup,
      complete: true, view_restored: true, baseline_settings: { Exposure2012: 0 },
      previews: [original, { ...bright, settings: variant.settings }].map((p, i) => ({
        ...p, photo_id: 8, revision, copy_id: cleanup[i].copy_id, copy_uuid: cleanup[i].uuid,
      })),
    };
  }
  it.each([[false, false], [true, false], [true, true]])("negotiates exports (apps=%p, readOnly=%p)", async (apps, readOnly) => {
    const dispatch = jest.fn<Dispatcher["call"]>().mockResolvedValue({ id: "1", result: exported() });
    const server = createMcpServer({ isReady: () => true, dispatcher: { call: dispatch } },
      { toolsets: ["develop"], readOnly, allowedCatalogs: null });
    const client = new Client({ name: "test", version: "1" }, {
      capabilities: apps ? { extensions: { "io.modelcontextprotocol/ui": { mimeTypes: ["text/html;profile=mcp-app"] } } } : {},
    });
    const [a, b] = InMemoryTransport.createLinkedPair();
    try {
      await Promise.all([client.connect(a), server.connect(b)]);
      const tool = (await client.listTools()).tools.find(t => t.name === name);
      expect(!!tool).toBe(!readOnly);
      const visible = apps && !readOnly;
      expect(tool?._meta).toEqual(visible ? { ui: { resourceUri: uri } } : undefined);
      expect((await client.listResources()).resources.some(r => r.uri === uri)).toBe(visible);
      if (!visible) await expect(client.readResource({ uri })).rejects.toThrow();
      const result = await client.callTool({ name, arguments: args });
      expect(result).not.toHaveProperty("comparison");
      if (readOnly) {
        expect(result.isError).toBe(true);
        expect((await client.callTool({ name: "set_develop_settings", arguments: {
          photo_id: 8, settings: variant.settings, expected_revision: revision,
        } })).isError).toBe(true);
        expect(dispatch).not.toHaveBeenCalled();
        return;
      }
      expect(result.content).toMatchObject([{ type: "text" }, { type: "image", mimeType: "image/jpeg" }]);
      expect(result.structuredContent).toMatchObject({ complete: true, revision });
      expect(JSON.stringify(result.structuredContent)).not.toContain(bright.image.data);
      if (apps) expect(result._meta).toMatchObject({ canApprove: true, comparison: {
        verified: true, frames: [{ data: original.image.data }, { data: bright.image.data, settings: variant.settings }],
      } });
      else expect(result._meta).toBeUndefined();
    } finally { await Promise.all([server.close(), client.close()]); }
  });

  it("fails closed on inconsistent identity, saved settings, provenance, dimensions or cleanup", async () => {
    const valid = exported();
    const apps = { includeComparison: true };
    const handler = call(async () => ({ id: "1", result: valid }));
    expect(await handler(name, args)).not.toHaveProperty("comparison");
    expect((await handler(name, args, apps)).comparison).toMatchObject({ verified: true });
    const smaller = jpeg.encode({ data: Buffer.alloc(16 * 16 * 4), width: 16, height: 16 }).data;
    for (const patch of [
      { photo_id: 7 }, { revision: "b".repeat(64) }, { requested_id: "wrong" }, { label: "wrong" },
      { copy_id: "11" }, { copy_uuid: "other" }, { rendered_by: "cache" }, { freshness: "unknown" },
      { settings: { Exposure2012: 4 } }, { settings: { ...variant.settings, Saturation: 42 } },
      { image: { ...bright.image, data: smaller.toString("base64") } },
      { image: { ...bright.image, data: "broken" } },
    ]) {
      const result = { ...valid, previews: [valid.previews[0], { ...valid.previews[1], ...patch }] };
      const reply = await call(async () => ({ id: "1", result }))(name, args, apps);
      expect(reply.comparison).toMatchObject({ verified: false });
      expect(JSON.stringify(reply.comparison)).not.toContain(bright.image.data);
    }
    for (const patch of [{ requested_photo_id: 7 }, { photo_id: 7 }, { revision: "" }, { uuid: "" }]) {
      const reply = await call(async () => ({ id: "1", result: { ...valid, ...patch } }))(name, args, apps);
      expect(reply.comparison).toBeUndefined();
    }
    valid.cleanup[1].removed = false;
    const reply = await handler(name, args, apps);
    expect(reply.comparison).toMatchObject({ verified: false });
    expect(reply.content[0].text).toContain('"removed":false');
  });
});

describe("external style reference", () => {
  let dir: string, file: string;
  const bytes = Buffer.from(preview("Chart", 180).image.data, "base64");
  beforeEach(async () => {
    dir = await mkdtemp(path.join(tmpdir(), "reference-"));
    file = path.join(dir, "chart.jpg");
    await writeFile(file, bytes);
  });
  afterEach(async () => rm(dir, { recursive: true, force: true }));

  it("measures a proposal and compares selected variants without forwarding the path or applying", async () => {
    const baseline = {
      complete: true, revision: "source", view_restored: true, baseline_settings: {
        Exposure2012: -0.75, Saturation: 3, Temperature: 4600, CropLeft: 0.1, MaskGroupBasedCorrections: [],
      },
    };
    const proposal = { label: "Proposed match", settings: { Exposure2012: -0.25 } };
    const original = preview("Baseline", 40);
    const dispatch = jest.fn<Dispatcher["call"]>()
      .mockResolvedValueOnce({ id: "1", result: { ...baseline, previews: [original] } })
      .mockResolvedValueOnce({ id: "2", result: { ...baseline, previews: [
        original, { ...preview(proposal.label, 180), settings: proposal.settings },
        { ...preview(variant.label, 255), settings: variant.settings },
      ] } });
    const compare = call(dispatch);
    const params = { photo_id: 8, reference_path: file, regions: [region] };
    const first = await compare("compare_edits", params);
    expect(first.content[0].text).not.toContain(file);
    expect(JSON.parse(first.content[0].text)).toMatchObject({
      reference: { width: 32, height: 16, profile: expect.stringContaining("Assumed sRGB") },
      complete: true, proposal, tiles: [{ label: "Baseline" }],
    });
    const variants = [proposal, variant];
    const second = await compare("compare_edits", { ...params, variants });
    expect(JSON.parse(second.content[0].text)).toMatchObject({
      complete: true, revision: "source", tiles: [
        { minus_reference: { frame: { lightness: expect.any(Number) } } },
        { settings: proposal.settings, minus_reference: {
          frame: { lightness: 0 }, regions: [{ name: "Left", lightness: 0 }], highlight_fraction: 0,
        } },
        { minus_reference: { highlight_fraction: 1 } },
      ],
    });
    expect(dispatch.mock.calls.map(([name, request]) => [name, request])).toEqual([
      ["compare_edits", { photo_id: 8, reference: true }],
      ["compare_edits", { photo_id: 8, reference: true, variants }],
    ]);
    expect(await readFile(file)).toEqual(bytes);
  });

  it("never dispatches missing, implicit, corrupt, oversized or nonlocal references or an apply flag", async () => {
    const dispatch = jest.fn<Dispatcher["call"]>();
    for (const reference_path of [undefined, "", "chart.jpg", "https://example.com/chart.jpg", dir, file + ".jpg"]) {
      expect((await call(dispatch)("compare_edits", { photo_id: 8, reference_path })).isError).toBe(true);
    }
    expect((await call(dispatch)("compare_edits", { ...args, reference_path: file, apply: true })).isError).toBe(true);
    for (const data of [Buffer.from("broken"), Buffer.alloc(4 * 1024 * 1024 + 1)]) {
      await writeFile(file, data);
      expect((await call(dispatch)("compare_edits", { ...args, reference_path: file })).isError).toBe(true);
    }
    expect(dispatch).not.toHaveBeenCalled();
  });

  it("retains cleanup evidence and withholds a proposal on failed renders or restoration", async () => {
    const cleanup = [{ removed: true }, { removed: false }];
    const valid = preview("Bright", 180);
    const broken = { ...valid, image: { ...valid.image, data: "broken" } };
    for (const complete of [true, false]) {
      const result = await call(async () => ({ id: "1", result: {
        complete, baseline_settings: { Exposure2012: 0 }, cleanup,
        previews: [preview("Baseline", 40), complete ? broken : valid],
      } }))("compare_edits", { ...args, reference_path: file });
      expect(JSON.parse(result.content[0].text)).toMatchObject({ complete: false, cleanup, proposal: null });
    }
  });
});
