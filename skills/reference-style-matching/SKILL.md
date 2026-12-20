---
name: reference-style-matching
description: Compare a catalog look or an authorized local JPEG against representative photos and apply only reviewed Develop changes.
---

# Reference style matching

1. Ask which traits to match and which to preserve. Confirm permission to read the reference and show images and metadata to the model. Keep the reference out of all targets. Select one representative per lighting and camera group, plus a difficult frame. Use `get_photo_metadata` with `include_revision: true`, `include_path: false` and `sections: ["developSettings", "availability", "masks"]`. Record the catalog ID, UUIDs, numeric IDs and starting edits.
2. Check the tools and `get_catalog_info`. Require the develop toolset, write access, Lightroom Classic 14.3+, available `create_virtual_copies` and `remove_photos_from_catalog` capabilities, online originals and no AI masks for `compare_edits`. Obtain consent for temporary copies and exports with History. On older versions, missing support or refusal, stop at a proposal. Compare permitted previews manually and describe the differences. Never fall back to a source write.
3. For a catalog reference compare its preview and settings with the target. Build one to four small independent patches such as lifting shadows while holding blacks. Pass them as labeled `variants` with the target `photo_id`. Avoid `match_photo_style` for trials because it writes immediately. Keep framing, lens corrections, white balance and local masks specific to the target.
4. For an external reference use an authorized absolute local path to a baseline sRGB JPEG up to 4 MiB, 4 million pixels and 4096 px per edge. Do not import it. Call `compare_edits` without variants first. Use regions only if the same subject occupies the same displayed rectangle in both images.

```json
{"photo_id":42,"reference_path":"/approved/look.jpg","regions":[{"name":"Wall","x":0.1,"y":0.2,"width":0.2,"height":0.3}]}
```

5. Require `complete`, `view_restored` and confirmed `cleanup` on every comparison. Stop and inspect retained copies or folders on failure. Review the baseline and `minus_reference` for lightness, chroma and cast. A positive lightness difference means the target is brighter. Compare clipping, skin and neutrals visually. Matching averages can hide different subjects. The external `proposal` adjusts only exposure and saturation. If null, report that and stop. Otherwise repeat with the same arguments and the proposal as one item in `variants`. Never apply an unrendered suggestion.
6. Use the Apps divider or the numbered sheet and JSON. Tile 1 is the baseline. Check highlights and shadow separation against it and the reference. Ask for explicit approval of one rendered variant on this target. Apply once via the Apps button or `set_develop_settings` with the tile's saved `settings`, target `photo_id`, latest comparison `revision` as `expected_revision`, `pre_edit_snapshot: true` and `verify: true`. A conflict requires another comparison.
7. Record results and each `snapshot_id`. Confirm visually on a current render. A cached `get_photo_preview` can lag. With permission `render: "export"` adds History and refuses AI masks. Otherwise verify in Develop or leave pending. Compare the difficult frame before extending the look.
8. For a batch, recheck identities and edits, exclude already edited representatives and preview individual `items` with `preview_batch`. Show the exact IDs, per-photo settings, warnings, exclusions and snapshot policy. Wait for separate explicit approval before batch edits. Pass the unchanged `proposal` and `proposal_id` once to `approve_batch` with `decision: "approve"`. Without an ID, stop. On changes preview again. Check each result and snapshot ID, then verify the look visually in each group. Stop on uncertainty and inspect History and `list_develop_snapshots`. Use `apply_develop_snapshot` only with separate approval after checking later edits. It replaces all Develop edits.
