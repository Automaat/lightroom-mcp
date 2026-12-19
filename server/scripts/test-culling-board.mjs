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
  const tool = (await client.listTools()).tools.find(tool => tool.name === "get_culling_board");
  const uri = tool._meta.ui.resourceUri;
  assert.ok((await client.listResources()).resources.some(resource => resource.uri === uri));
  const { contents: [{ text }] } = await client.readResource({ uri });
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

test("batch app discards stale input and approves exactly the displayed AI proposal", async t => {
  const proposal = {
    action: "update_ai_settings", catalog_id: "catalog", revision: "revision", pre_edit_snapshot: true,
    warnings: ["<script>unsafe</script>"], excluded: [{ photo_id: 91, reason: "missing" }],
    changes: [17, 18].map(photo_id => ({ photo_id, uuid: "id-" + photo_id, ai_components: 3 })),
  };
  const server = createMcpServer({
    isReady: () => true,
    dispatcher: { call: async () => ({ id: "1", result: proposal }) },
  }, { toolsets: ["develop"], readOnly: false, allowedCatalogs: null });
  const client = new Client({ name: "test", version: "1" }, {
    capabilities: { extensions: { "io.modelcontextprotocol/ui": { mimeTypes: ["text/html;profile=mcp-app"] } } },
  });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([client.connect(a), server.connect(b)]);
  t.after(() => Promise.all([server.close(), client.close()]));
  const { contents: [{ text }] } = await client.readResource({ uri: "ui://lightroom/batch-review-v1.html" });
  const result = await client.callTool({ name: "preview_batch", arguments: { ai_photo_ids: [17, 18, 91] } });
  const browser = await chromium.launch({ channel: process.env.CULLING_BROWSER_CHANNEL });
  t.after(() => browser.close());
  const page = await browser.newPage({ offline: true });
  page.setDefaultTimeout(5000);
  const host = "https://host.test/";
  await page.route(host, route => route.fulfill({
    contentType: "text/html", body: '<iframe sandbox="allow-scripts" width="460" height="800"></iframe>',
  }));
  await page.goto(host);
  await page.evaluate(html => {
    const frame = document.querySelector("iframe");
    window.calls = [];
    window.onmessage = ({ data, source }) => {
      if (source !== frame.contentWindow) return;
      if (data.method === "ui/initialize") source.postMessage({ jsonrpc: "2.0", id: data.id, result: {
        protocolVersion: data.params.protocolVersion, hostCapabilities: { serverTools: {} },
      } }, "*");
      if (data.method === "ui/notifications/initialized") window.ready = true;
      if (data.method === "tools/call") window.calls.push(data);
      if (data.method === "notifications/cancelled") window.stopped = data.params.requestId;
    };
    frame.srcdoc = html;
  }, text);
  await page.waitForFunction(() => window.ready);
  const send = msg => page.evaluate(data => document.querySelector("iframe").contentWindow.postMessage(data, "*"),
    { jsonrpc: "2.0", ...msg });
  const app = page.frameLocator("iframe");
  const approve = app.getByText("Approve 2 photos");
  const show = params => send({ method: "ui/notifications/tool-result", params });
  await show({ ...result, _meta: { canApprove: false } });
  await app.getByText(/Preview only/).waitFor();
  assert.equal(await approve.isVisible(), false);
  await show(result);
  await app.getByText("<script>unsafe</script>").waitFor();
  await app.getByText(/Excluded 91/).waitFor();
  await send({ method: "ui/notifications/tool-cancelled", params: {} });
  await approve.waitFor({ state: "hidden" });
  assert.deepEqual(await page.evaluate(() => window.calls), []);
  await show(result);
  await approve.click();
  await page.waitForFunction(() => window.calls.length === 1);
  const [call] = await page.evaluate(() => window.calls);
  assert.equal(call.params.name, "approve_batch");
  assert.deepEqual(call.params.arguments, { ...result.structuredContent, decision: "approve" });
  await send({ method: "notifications/progress", params: { progressToken: call.id, progress: 1, total: 2 } });
  await app.getByText(/1 of 2/).waitFor();
  await send({ method: "ui/notifications/tool-input", params: {} });
  const newer = { ...result.structuredContent, proposal_id: "c".repeat(32),
    proposal: { ...proposal, changes: [{ photo_id: 99, uuid: "id-99", ai_components: 1 }] } };
  await show({ structuredContent: newer, _meta: { canApprove: true } });
  const next = app.getByText("Review latest proposal");
  await next.waitFor();
  assert.equal(await next.isDisabled(), true);
  assert.equal(await app.getByText("Stop").isVisible(), true);
  assert.equal(await app.getByText("Photo 99").isVisible(), false);
  await send({ method: "notifications/progress", params: { progressToken: call.id, progress: 2, total: 2 } });
  await app.getByText("2 of 2 · Operation " + result.structuredContent.proposal_id).waitFor();
  await send({ id: call.id, result: { structuredContent: {
    success: false, applied: 1, ai_failed_ids: [18], recovery: "Check AI Edit Status",
    results: [{ photo_id: 17, state: "verified", snapshot_id: "123" }, { photo_id: 18, state: "failed" }],
  } } });
  await app.getByText(/Snapshot 123/).waitFor();
  await app.getByText(/ai_failed_ids.*18/).waitFor();
  await app.getByText("Check AI Edit Status").waitFor();
  assert.equal(await approve.isVisible(), false);
  await next.click();
  await app.getByText("Photo 99").waitFor();
  assert.equal(await app.getByText(/Snapshot 123/).isVisible(), false);
  assert.equal(await page.evaluate(() => window.calls.length), 1);
  await app.getByText("Approve 1 photo").click();
  await page.waitForFunction(() => window.calls.length === 2);
  assert.deepEqual(await page.evaluate(() => window.calls[1].params.arguments), { ...newer, decision: "approve" });
  await show(result);
  await next.waitFor();
  await app.getByText("Stop").click();
  await page.waitForFunction(() => window.stopped === window.calls[1].id);
  await app.getByText(new RegExp("Stop requested.*" + newer.proposal_id)).waitFor();
});
