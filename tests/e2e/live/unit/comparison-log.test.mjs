import assert from "node:assert/strict";
import { appendFile, mkdtemp, rename, rm, truncate, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { verifyComparisonCancellation } from "../lib/comparison-log.mjs";

const event = "compare_edits cancelled after 1 of 3 copies\n";

async function fixture(t) {
  const dir = await mkdtemp(path.join(os.tmpdir(), "comparison-log-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const file = path.join(dir, "test.log");
  await writeFile(file, event);
  return file;
}

test("only a newly appended plug-in cancellation before completion counts", async t => {
  const file = await fixture(t);
  for (const text of ["", "Request cancelled\n", "compare_edits cancelled after 3 of 3 copies\n"]) {
    await assert.rejects(verifyComparisonCancellation(file, () => appendFile(file, text)),
      /Missing plug-in cancellation event/);
  }
  await verifyComparisonCancellation(file, () => appendFile(file, event));
  await verifyComparisonCancellation(file, () => appendFile(file, "compare_edits cancelled after 2 of 3 copies\n"));
});

test("a replacement log cannot supply evidence for the original descriptor", async t => {
  const file = await fixture(t);
  await assert.rejects(verifyComparisonCancellation(file, async () => {
    await rename(file, file + ".1");
    await writeFile(file, event + event);
  }), /Missing plug-in cancellation event/);
});

test("rejects truncation and excessive growth without scanning the full log", async t => {
  const file = await fixture(t);
  await assert.rejects(verifyComparisonCancellation(file, () => truncate(file)), /truncated/);
  await assert.rejects(verifyComparisonCancellation(file, () => appendFile(file, event + "x".repeat(65536))),
    /grew beyond/);
});
