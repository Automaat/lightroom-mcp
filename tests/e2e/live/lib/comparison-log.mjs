import assert from "node:assert/strict";
import { open } from "node:fs/promises";

const MAX_APPENDED_BYTES = 64 * 1024;

export async function verifyComparisonCancellation(path, run) {
  const log = await open(path, "r");
  try {
    const { size: offset } = await log.stat();
    await run();
    // Rotation must never let a different file supply the cancellation event.
    const length = (await log.stat()).size - offset;
    assert.ok(length >= 0 && length <= MAX_APPENDED_BYTES, "Comparison log truncated or grew beyond 64 KiB");
    const buffer = Buffer.alloc(length);
    let read = 0;
    while (read < length) {
      const { bytesRead } = await log.read(buffer, read, length - read, offset + read);
      assert.ok(bytesRead, "Comparison log truncated during read");
      read += bytesRead;
    }
    assert.ok(/compare_edits cancelled after [12] of 3 copies/.test(buffer.toString()),
      "Missing plug-in cancellation event before the last copy");
  } finally {
    await log.close();
  }
}
