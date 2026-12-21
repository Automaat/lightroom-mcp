import assert from "node:assert/strict";

const FEATURES = [
  "list_masks", "mask_geometry", "depth_range", "mask_curves", "mask_point_color", "point_color",
  "delete_empty_masks", "apply_denoise", "set_process_version", "spots", "lens_blur",
  "remove_photos_from_catalog", "create_virtual_copies",
];

function version(value) {
  return Object.fromEntries(["major", "minor", "revision", "build"]
    .filter((key) => Number.isSafeInteger(value?.[key])).map((key) => [key, value[key]]));
}

// Only fixed names, numeric versions and booleans leave the live session.
// Even an SDK error or a failed assertion can contain a catalog path.
export function runtime(info) {
  const capabilities = {};
  const operations = info.capabilities?.mask_geometry?.verified_operations;
  for (const key of FEATURES) {
    const available = info.capabilities?.[key]?.available;
    if (typeof available === "boolean") capabilities[key] = available;
  }
  return {
    platform: ["macos", "windows"].includes(info.platform) ? info.platform : "unknown",
    lightroom_version: version(info.lightroom_version),
    plugin_version: version(info.plugin_version),
    ...(operations !== undefined && {
      verified_operations: ["gradient", "brush", "luminance", "color", "landscape_sky", "batch_sky", "people"]
        .filter((name) => Array.isArray(operations) && operations.includes(name)),
    }),
    capabilities,
  };
}

export function completeRuntime(summary) {
  return summary.platform !== "unknown" && summary.lightroom_version.build !== undefined &&
    [summary.lightroom_version, summary.plugin_version].every((v) =>
      v.major !== undefined && v.minor !== undefined && v.revision !== undefined) &&
    FEATURES.every((key) => key in summary.capabilities);
}

export function copyVisible(master, copy) {
  return master.isVirtualCopy === false && copy.isVirtualCopy === true &&
    String(copy.virtualCopy?.masterPhotoId) === String(master.id) &&
    master.virtualCopy?.copyIds?.some((id) => String(id) === String(copy.id)) === true;
}

export function refusal(answer, before, after) {
  const [, master, copy] = before;
  const ids = answer.text.match(/Candidate IDs \(master first\): (\d+(?:, \d+)*)/)?.[1].split(", ");
  if (after.length !== before.length || before.some((photo, i) =>
    photo.id !== after[i].id || (photo.rating ?? 0) !== (after[i].rating ?? 0))) {
    return "a rating changed or a photo went missing";
  }
  if (!answer.isError || !answer.text.includes("Ambiguous photo path") ||
      ids?.length !== 2 || ids[0] !== String(master.id) || ids[1] !== String(copy.id)) {
    return "missing ambiguity refusal or incorrect candidate IDs";
  }
  return null;
}

export async function probeCopies({ tool, files, checks, canSwitch, resolveFile }) {
  const record = (name, status, reason) => checks.push({ name, status, reason });
  async function importFixture(key) {
    const file = files[key];
    const imported = await tool("import_photos", { source_path: file });
    assert.equal(imported.data.imported, 1);
    // Lightroom can store /var for a file imported through /private/var.
    files[key] = await resolveFile(file);
    const { data } = await tool("get_photo_metadata", { photo_id: files[key] });
    assert.equal(data.path, files[key]);
    assert.equal(data.isVirtualCopy, false);
    assert.ok(Number.isSafeInteger(data.id));
    return data.id;
  }
  const masterId = await importFixture("master");
  const controlId = await importFixture("control");
  const switchId = canSwitch ? await importFixture("switch") : null;
  const created = await tool("create_virtual_copies", { photo_ids: [masterId] });
  const [createdCopy] = created.data.copies;
  assert.equal(created.data.created, 1);
  assert.equal(String(createdCopy.master_id), String(masterId));
  const copyId = Number(createdCopy.copy_id);
  assert.ok(Number.isSafeInteger(copyId) && copyId !== masterId);
  const photo_ids = [controlId, masterId, copyId];

  async function read() {
    const { data } = await tool("get_photo_metadata", { photo_ids });
    assert.deepEqual(data.photos.map((p) => p.id), photo_ids);
    assert.deepEqual(data.photos.map((p) => p.path), [files.control, files.master, files.master]);
    return data.photos;
  }

  async function probe(phase) {
    const before = await read();
    const visible = copyVisible(before[1], before[2]);
    record(phase + "_metadata", visible ? "pass" : "fail",
      visible ? "master and copy link both ways" : "stale or absent virtual copy metadata");
    const rating = [1, 2, 3, 4, 5].find((n) => before.every((p) => p.rating !== n));
    const answer = await tool("set_rating_and_flag", { photo_ids: [controlId, files.master], rating });
    const error = refusal(answer, before, await read());
    record(phase + "_mixed_batch", error ? "fail" : "pass",
      error ?? "master and copy candidates returned, all three ratings unchanged");
  }

  await probe("immediate");
  if (!canSwitch) {
    record("after_source_switch", "skip", "remove_photos_from_catalog unavailable for folder switch");
    return;
  }
  // The removal handler selects this new folder, then restores the original
  // source. Only discard the separate fixture created by this run.
  const target = await tool("get_photo_metadata", { photo_id: switchId });
  assert.equal(target.data.path, files.switch);
  assert.equal(target.data.isVirtualCopy, false);
  const removed = await tool("remove_photos_from_catalog", { photo_ids: [switchId], confirm: true });
  assert.equal(removed.data.removed, 1);
  await probe("after_source_switch");
}
