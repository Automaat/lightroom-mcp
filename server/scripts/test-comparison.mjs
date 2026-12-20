import assert from "node:assert/strict";
import { test } from "node:test";
import { Client, InMemoryTransport } from "@modelcontextprotocol/client";
import jpeg from "jpeg-js";
import { chromium } from "playwright-core";
import { createMcpServer } from "../dist/create-server.js";

const source = { photo_id: 43, uuid: "source", catalog_id: "catalog" };
const revision = "a".repeat(64);
const variants = [
  { label: "<Bright>", settings: { Exposure2012: 1 } },
  { label: "Low key", settings: { Exposure2012: -1 } },
];
const args = { photo_id: source.photo_id, variants };
const previews = [{ label: "Baseline" }, ...variants].map((variant, i) => ({
  ...variant, requested_id: variant.label, photo_id: source.photo_id, revision,
  rendered_by: "export", freshness: "at_render", copy_id: String(90 + i), copy_uuid: "copy-" + i,
  image: { mime_type: "image/jpeg", data: jpeg.encode({
    width: 120, height: 80, data: Buffer.alloc(120 * 80 * 4, [120, 230, 25][i]),
  }).data.toString("base64") },
}));
const cleanup = previews.map(({ copy_id, copy_uuid }) => ({ copy_id, uuid: copy_uuid, removed: true }));

test("offline comparison approves only a reviewed, aligned export against its source revision", async t => {
  let failed = false, conflict = false;
  const writes = [];
  const server = createMcpServer({
    isReady: () => true,
    dispatcher: { call: async (name, params) => {
      if (name === "compare_edits") return { id: "1", result: {
        ...source, revision, requested_photo_id: args.photo_id, baseline_settings: { Exposure2012: 0 },
        view_restored: true, complete: !failed, cleanup, previews: failed ? previews.slice(0, 2) : previews,
      } };
      assert.equal(name, "set_develop_settings");
      writes.push(params.checked);
      const row = { photo_id: source.photo_id, uuid: source.uuid };
      return { id: "2", result: {
        catalog_id: source.catalog_id, dry_run: false, applied: conflict ? 0 : 1, success: !conflict,
        results: [conflict ? { ...(conflict === "busy" ? { photo_id: row.photo_id } : row), state: "conflict" } : {
          ...row, applied: true, state: "verified", snapshot_id: "snap1", settings: { Exposure2012: { requested: -1 } },
        }],
      } };
    } },
  }, { toolsets: ["develop"], readOnly: false, allowedCatalogs: null });
  const client = new Client({ name: "test", version: "1" }, {
    capabilities: { extensions: { "io.modelcontextprotocol/ui": { mimeTypes: ["text/html;profile=mcp-app"] } } },
  });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([client.connect(a), server.connect(b)]);
  t.after(() => Promise.all([server.close(), client.close()]));
  const { _meta } = (await client.listTools()).tools.find(tool => tool.name === "compare_edits");
  const { contents: [{ text }] } = await client.readResource({ uri: _meta.ui.resourceUri });
  const compare = () => client.callTool({ name: "compare_edits", arguments: args });
  const result = await compare();
  failed = true;
  const partial = await compare();
  const browser = await chromium.launch({ channel: process.env.CULLING_BROWSER_CHANNEL });
  t.after(() => browser.close());
  const page = await browser.newPage({ offline: true, viewport: { width: 370, height: 950 } });
  page.setDefaultTimeout(5000);
  const errors = [];
  page.on("pageerror", e => errors.push(e.message));
  const host = "https://comparison.test/";
  await page.route(host, route => route.fulfill({
    contentType: "text/html", body: '<iframe width="328" height="900" sandbox="allow-scripts"></iframe>',
  }));
  page.on("request", r => {
    if (r.url() !== host || r.frame() !== page.mainFrame()) errors.push(r.url());
  });
  const app = page.frameLocator("iframe");
  const status = app.getByRole("status").last();
  const button = app.getByRole("button");
  const slider = app.getByRole("slider");
  const post = message => page.evaluate(msg =>
    document.querySelector("iframe").contentWindow.postMessage({ jsonrpc: "2.0", ...msg }, "*"), message);
  const show = params => post({ method: "ui/notifications/tool-result", params });
  const calls = () => page.evaluate(() => window.calls);
  for (const canCall of [false, true]) {
    await page.goto(host);
    await page.evaluate(({ text, canCall }) => {
      const frame = document.querySelector("iframe");
      window.calls = [];
      window.onmessage = ({ data, source }) => {
        if (source !== frame.contentWindow) return;
        if (data.method === "ui/initialize") source.postMessage({ jsonrpc: "2.0", id: data.id, result: {
          protocolVersion: data.params.protocolVersion, hostCapabilities: canCall ? { serverTools: {} } : {},
        } }, "*");
        if (data.method === "ui/notifications/initialized") window.ready = true;
        if (data.method === "tools/call") window.calls.push(data);
      };
      frame.srcdoc = text;
    }, { text, canCall });
    await page.waitForFunction(() => window.ready);
    await post({ method: "ui/notifications/tool-input", params: { arguments: args } });
    await show(canCall ? { ...result, _meta: { ...result._meta, canApprove: false } } : result);
    await app.getByText(/Preview only/).waitFor();
    assert.ok(await button.isDisabled());
    assert.deepEqual(await calls(), []);
  }
  await show({ isError: true, content: [{ type: "text", text: "Cannot compare photos with AI masks" }] });
  await app.getByText("Cannot compare photos with AI masks").waitFor();
  assert.ok(await button.isHidden());
  await show(partial);
  await app.getByText(/Incomplete comparison/).waitFor();
  assert.ok(await app.locator("option").last().isDisabled());
  assert.ok(await button.isDisabled());
  const wrong = structuredClone(result);
  wrong.structuredContent.tiles[1].revision = "f".repeat(64);
  await show(wrong);
  await app.getByText(/Comparison mismatch/).waitFor();
  assert.ok(await button.isHidden());
  await show(result);
  await app.getByText(/Creates a snapshot/).waitFor();
  assert.equal(await app.locator("article").evaluate(el => el.scrollWidth <= el.clientWidth), true);
  assert.equal(await app.getByRole("img", { name: /luma histogram/ }).count(), 2);
  assert.match(await button.innerText(), /<Bright>/);
  await slider.press("End");
  assert.equal(await slider.inputValue(), "100");
  await slider.press("ArrowLeft");
  assert.equal(await slider.inputValue(), "99");
  await slider.click({ position: { x: 65, y: 30 } });
  assert.ok(Number(await slider.inputValue()) < 30);
  await app.getByRole("combobox").selectOption("2");
  assert.deepEqual(await app.locator("td").allTextContents(), ["0", "-1"]);
  const mean = result.structuredContent.tiles[2].stats.mean_luminance.toFixed(1);
  assert.ok((await app.locator("figure").last().innerText()).includes("Mean luma " + mean));
  assert.match(await button.innerText(), /Low key/);
  assert.deepEqual(await calls(), []);
  await post({ method: "ui/notifications/tool-cancelled", params: {} });
  await slider.waitFor({ state: "hidden" });
  for (conflict of ["busy", "stale", false]) {
    await show(result);
    await app.getByText(/Creates a snapshot/).waitFor();
    await app.getByRole("combobox").selectOption("2");
    await button.click();
    assert.ok(await button.isDisabled());
    await page.waitForFunction(n => window.calls.length === n, writes.length + 1);
    const { id, params } = (await calls()).at(-1);
    assert.deepEqual(params, { name: "set_develop_settings", arguments: {
      photo_id: 43, settings: variants[1].settings, expected_revision: revision, pre_edit_snapshot: true, verify: true,
    } });
    await show(partial);
    await post({ id: "wrong", result: {} });
    assert.match(await status.innerText(), /Checking the source/);
    await post({ id, result: await client.callTool(params) });
    await app.getByText(conflict ? /Source changed/ : /Applied and verified.*snap1/).waitFor();
    assert.deepEqual(writes.at(-1), params.arguments);
  }
  assert.equal((await calls()).length, 3);
  assert.deepEqual(errors, []);
});
