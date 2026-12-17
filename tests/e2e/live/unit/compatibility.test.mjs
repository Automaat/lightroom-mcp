import assert from "node:assert/strict";
import test from "node:test";
import { completeRuntime, probeCopies, refusal, runtime } from "../lib/compatibility.mjs";

test("the public report admits only runtime fields with known types", () => {
  const personal = "/Users/name/Pictures/Private.lrcat";
  const summary = runtime({
    path: personal, name: personal, platform: personal,
    lightroom_version: { major: 16, minor: 0, build: 12345, display: personal },
    plugin_version: { major: 1, revision: personal },
    capabilities: { depth_range: { available: false, reason: personal }, [personal]: { available: true } },
  });
  assert.equal(JSON.stringify(summary).includes(personal), false);
  assert.deepEqual(summary.capabilities, { depth_range: false });
  assert.equal(summary.lightroom_version.build, 12345);
  assert.equal(completeRuntime(summary), false);
});

const answer = { isError: true, text: "Ambiguous photo path secret. Candidate IDs (master first): 12, 34" };
const photos = [
  { id: 8, path: "control", isVirtualCopy: false, rating: 1 },
  { id: 12, path: "master", isVirtualCopy: false },
  { id: 34, path: "master", isVirtualCopy: true, virtualCopy: { masterPhotoId: 12 } },
];

test("a refusal must name both candidates in order and preserve every rating", () => {
  assert.equal(refusal(answer, photos, photos), null);
  for (const ids of ["34, 12", "12, 345", "12", "12, 34, 56"]) {
    assert.ok(refusal({ ...answer, text: answer.text.replace("12, 34", ids) }, photos, photos));
  }
  assert.ok(refusal({ ...answer, isError: false }, photos, photos));
  for (const changed of photos) {
    const after = photos.map((photo) => photo === changed ? { ...photo, rating: 2 } : photo);
    assert.match(refusal(answer, photos, after), /changed/);
  }
});

for (const canSwitch of [true, false]) {
  test("immediate stale metadata stays visible with source switch " + canSwitch, async () => {
    const checks = [];
    let switched = false;
    const switchPhoto = { id: 99, path: "switch", isVirtualCopy: false };
    async function tool(name, args) {
      switch (name) {
        case "import_photos": return { data: { imported: 1 } };
        case "create_virtual_copies": return { data: { created: 1, copies: [{ master_id: "12", copy_id: "34" }] } };
        case "get_photo_metadata": {
          if (args.photo_ids) {
            const batch = structuredClone(photos);
            if (switched) batch[1].virtualCopy = { copyIds: [34] };
            return { data: { photos: batch } };
          }
          return { data: [...photos, switchPhoto].find((p) => [p.id, p.path].includes(args.photo_id)) };
        }
        case "set_rating_and_flag":
          assert.deepEqual(args, { photo_ids: [8, "master"], rating: 2 });
          return answer;
        case "remove_photos_from_catalog":
          assert.ok(canSwitch);
          assert.deepEqual(args, { photo_ids: [99], confirm: true });
          switched = true;
          return { data: { removed: 1 } };
        default: assert.fail(name);
      }
    }
    await probeCopies({
      tool, files: { master: "master", control: "control", switch: "switch" },
      checks, canSwitch, resolveFile: (file) => file,
    });
    assert.match(checks[0].reason, /stale/);
    assert.deepEqual(checks.map((c) => c.status), canSwitch ?
      ["fail", "pass", "pass", "pass"] : ["fail", "pass", "skip"]);
    assert.ok(!JSON.stringify(checks).includes("secret"));
  });
}
