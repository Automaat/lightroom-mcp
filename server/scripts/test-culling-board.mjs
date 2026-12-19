import assert from "node:assert/strict";
import { test } from "node:test";
import { Client, InMemoryTransport } from "@modelcontextprotocol/client";
import jpeg from "jpeg-js";
import { chromium } from "playwright-core";
import { createMcpServer } from "../dist/create-server.js";

function preview(id, photo_id, pickStatus, channel) {
  const data = Buffer.alloc(32 * 32 * 4);
  for (let i = channel; i < data.length; i += 4) data[i] = 255;
  const encoded = jpeg.encode({ data, width: 32, height: 32 }).data;
  return {
    requested_id: id, photo_id, flag_revision: "revision-" + photo_id, pickStatus,
    suggested_keeper: photo_id === 91, image: { mime_type: "image/jpeg", data: encoded.toString("base64") },
  };
}

test("sandboxed host uses only checked, visible changes from the current board", async t => {
  const server = createMcpServer({
    isReady: () => true,
    dispatcher: { call: async name => {
      assert.equal(name, "get_culling_board");
      return { id: "1", result: { previews: [
        preview("/bird.nef", 91, -1, 0), { requested_id: 2, error: "missing" },
        preview(33, 33, 0, 1), preview(44, 44, 1, 2),
      ], complete: false, remaining_ids: [55] } };
    } },
  }, { readOnly: false, allowedCatalogs: null });
  const client = new Client({ name: "test", version: "1" }, {
    capabilities: { extensions: { "io.modelcontextprotocol/ui": { mimeTypes: ["text/html;profile=mcp-app"] } } },
  });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([client.connect(a), server.connect(b)]);
  t.after(() => Promise.all([server.close(), client.close()]));
  const { resources: [resource] } = await client.listResources();
  const { contents: [{ text }] } = await client.readResource({ uri: resource.uri });
  const result = await client.callTool({ name: "get_culling_board", arguments: {
    photo_ids: ["/bird.nef", 2, 33, 44, 55], suggested_keeper_ids: [91],
  } });
  const browser = await chromium.launch({ channel: process.env.CULLING_BROWSER_CHANNEL });
  t.after(() => browser.close());
  const page = await browser.newPage({ offline: true, viewport: { width: 520, height: 800 } });
  page.setDefaultTimeout(5000);
  const errors = [];
  page.on("pageerror", e => errors.push(e.message));
  // Full Chrome needs a site for the sandboxed srcdoc. Fulfill the host offline.
  const host = "https://host.test/";
  await page.route(host, route => route.fulfill({
    contentType: "text/html",
    body: '<iframe sandbox="allow-scripts" width="490" height="730"></iframe>',
  }));
  page.on("request", r => {
    if (r.url() !== host || r.frame() !== page.mainFrame()) errors.push(r.url());
  });
  const app = page.frameLocator("iframe");
  const boxes = app.getByRole("checkbox");
  const approve = app.locator("#approve");
  const send = (method, params) => page.evaluate(message =>
    document.querySelector("iframe").contentWindow.postMessage(message, "*"),
  { jsonrpc: "2.0", method, params });
  const show = async value => {
    await send("ui/notifications/tool-result", value);
    await boxes.nth(2).waitFor();
    assert.equal(await boxes.count(), 3);
  };
  for (const canCall of [false, true]) {
    await page.goto(host);
    await page.evaluate(({ text, canCall }) => {
      const frame = document.querySelector("iframe");
      window.calls = [];
      window.onmessage = ({ data, source }) => {
        if (source !== frame.contentWindow) return;
        if (data.method === "ui/initialize") {
          source.postMessage({ jsonrpc: "2.0", id: data.id, result: {
            protocolVersion: data.params.protocolVersion, hostCapabilities: canCall ? { serverTools: {} } : {},
          } }, "*");
        }
        if (data.method === "ui/notifications/initialized") window.ready = true;
        if (data.method === "tools/call") window.calls.push(data);
      };
      window.ready = false;
      frame.srcdoc = text;
    }, { text, canCall });
    await page.waitForFunction(() => window.ready);
    await show(canCall ? { ...result, _meta: { canFlag: false } } : result);
    assert.equal(await approve.isVisible(), false);
    await boxes.first().check();
    await boxes.nth(1).check();
    await app.getByText("Compare two").click();
    assert.equal(await boxes.count(), 2);
    assert.equal(await page.evaluate(() => window.calls.length), 0);
  }
  await show(result);
  assert.equal(await approve.isDisabled(), true);
  assert.equal(await app.getByText("Suggested keeper", { exact: false }).count(), 1);
  assert.match(await app.locator("#info").innerText(), /3 of 5.*1 pending/);
  const colors = await app.locator("canvas").evaluateAll(nodes => nodes.map(canvas => {
    const [r, g, b] = canvas.getContext("2d").getImageData(120, 120, 1, 1).data;
    return [r, g, b].indexOf(Math.max(r, g, b));
  }));
  assert.deepEqual(colors, [0, 1, 2]);
  await boxes.first().check();
  await send("ui/notifications/tool-input", { arguments: {} });
  await boxes.first().waitFor({ state: "detached" });
  await show(result);
  assert.equal(await boxes.first().isChecked(), false);
  await boxes.nth(2).check();
  assert.equal(await approve.isDisabled(), true);
  await boxes.nth(2).uncheck();
  await boxes.first().check();
  await boxes.nth(1).check();
  await app.getByText("Compare two").click();
  await boxes.nth(1).uncheck();
  assert.equal(await page.evaluate(() => window.calls.length), 0);
  await approve.click();
  assert.equal(await approve.isDisabled(), true);
  await page.waitForFunction(() => window.calls.length);
  assert.deepEqual(await page.evaluate(() => window.calls.map(c => c.params)), [{
    name: "set_rating_and_flag", arguments: { photo_ids: [91], flag: "pick", flag_revisions: ["revision-91"] },
  }]);
  await page.evaluate(() => document.querySelector("iframe").contentWindow.postMessage({
    jsonrpc: "2.0", id: window.calls[0].id, result: { isError: true, content: [] },
  }, "*"));
  await app.getByText(/Flags unconfirmed/).waitFor();
  assert.equal(await approve.isVisible(), false);
  assert.deepEqual(errors, []);
});
