#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { completeRuntime, probeCopies, runtime } from "./lib/compatibility.mjs";
import { readCatalogMarker } from "./lib/live-catalog.mjs";
import { McpSession } from "./lib/mcp.mjs";
import { buildChart80, buildRamp256, buildWidePlain } from "./lib/patterns.mjs";
import { encodePng } from "./lib/png.mjs";

const report = { fixtures: [], checks: [] };
let session;
let stage = "open marked throwaway catalog";

async function run() {
  const catalog = fs.realpathSync(requireThrowawayCatalog());
  assert.equal(fs.realpathSync(readCatalogMarker(catalog).catalogPath), catalog);
  stage = "connect to Lightroom";
  session = new McpSession();
  await session.start();
  stage = "verify the MCP catalog matches the marked catalog";
  const info = (await session.toolOrThrow("get_catalog_info")).data;
  assert.equal(fs.realpathSync(info.path), catalog);
  Object.assign(report, runtime(info));
  stage = "check runtime version and capabilities";
  assert.ok(completeRuntime(report));
  report.checks.push({ name: "runtime", status: "pass", reason: "build, platform, plugin and feature flags present" });

  if (!report.capabilities.create_virtual_copies) {
    report.checks.push({ name: "virtual_copy", status: "skip", reason: "create_virtual_copies unavailable" });
    return;
  }

  async function tool(name, args) {
    stage = "verify the throwaway catalog before " + name;
    assert.equal(fs.realpathSync(requireThrowawayCatalog()), catalog);
    stage = name;
    const answer = await session.tool(name, args);
    if (name !== "set_rating_and_flag") assert.equal(answer.isError, false);
    return answer;
  }

  stage = "generate disposable fixtures";
  const directory = fs.mkdtempSync(path.join(path.dirname(catalog), "compatibility-"));
  function fixture(name, image) {
    const folder = path.join(directory, name);
    fs.mkdirSync(folder);
    const file = path.join(folder, path.basename(directory) + "-" + name + ".png");
    fs.writeFileSync(file, encodePng(image));
    report.fixtures.push(name);
    return file;
  }
  const canSwitch = report.capabilities.remove_photos_from_catalog;
  const files = {
    master: fixture("chart80", buildChart80()),
    control: fixture("ramp256", buildRamp256()),
    switch: canSwitch ? fixture("wide_plain", buildWidePlain()) : null,
  };
  async function resolveFile(file) {
    const { data } = await tool("search_photos", { filename: path.basename(file), include_path: true });
    assert.equal(data.photos.length, 1);
    const stored = data.photos[0].path;
    assert.equal(fs.realpathSync(stored), fs.realpathSync(file));
    return stored;
  }
  await probeCopies({ tool, files, checks: report.checks, canSwitch, resolveFile });
}

try {
  await run();
} catch {
  report.checks.push({ name: "compatibility", status: "fail", reason: "failed to complete " + stage });
} finally {
  await session?.stop();
}
console.log(JSON.stringify(report, null, 2));
if (report.checks.some((check) => check.status === "fail")) process.exitCode = 1;
