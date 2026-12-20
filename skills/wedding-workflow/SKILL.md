---
name: wedding-workflow
description: Cull a wedding by moment and lighting, test a representative look and review each group before batch editing.
---

# Wedding workflow

1. Agree on the events, must-have people and delivery style. Ask before showing photos or metadata to the model. Page `get_selected_photos` with `include_revision: true` and `include_path: false`. Require `scope: "selection"` on every page. Stop on filmstrip scope or changes in catalog or selection. Keep the catalog ID, numeric IDs and UUIDs in order.
2. Use `get_photo_preview` to build a shortlist by moment. For each burst check eyes, hands, focus and expressions across the group. Keep reactions and a safe alternate for vows, rings and the first kiss. Flag uncertain frames for human review. Leave Lightroom flags, ratings and originals alone.
3. Split keepers by lighting, even within a moment. Separate window light, backlit sun, tungsten, flash and moving DJ lights. Check each camera separately. Show a table of IDs, lighting, representative and exceptions. Choose one typical face with dress detail plus a difficult frame per group. Keep mixed light and outliers out of the batch.
4. Check the listed tools and `get_catalog_info`. For `compare_edits`, require write access, the develop toolset, Lightroom Classic 14.3+, available `create_virtual_copies` and `remove_photos_from_catalog` capabilities, online originals and no AI masks. Ask before exporting temporary copies with History. On older versions, missing support or refusal, stop at a proposal with side-by-side previews for manual review. Never test a look on the originals.
5. Inspect current values with `get_photo_metadata` and `sections: ["developSettings", "availability", "masks"]`. Compare independent patches on the representative and check the same look on the difficult frame. These example values are absolute. Adjust them per photo.

```json
{"photo_id":42,"variants":[{"label":"Protect lace","settings":{"Highlights2012":-25}},{"label":"Lift faces","settings":{"Highlights2012":-25,"Shadows2012":15}}]}
```

6. Require `complete`, `view_restored` and confirmed `cleanup`. Compare the numbered tiles against the baseline. Check skin across cameras, white fabric texture, black suits and colored lights. Ask which look to keep. Skip any group that needs another trial. Choosing a tile grants no batch permission.
7. Recheck identities and starting settings. Translate the chosen look into individual patches. Avoid copying exposure, white balance, framing or masks across the group. Call `preview_batch` with `items` of `photo_id` and `settings` for up to 100 distinct IDs in one lighting group. Show exact targets, changes, exclusions, warnings and snapshot policy. Wait for explicit approval of this batch. Only then call `approve_batch` once with `decision: "approve"`, unchanged `proposal` and `proposal_id`. Without an approval ID or after any change, stop and preview again. Never bypass a refused batch.
8. Keep each result and `snapshot_id` by photo. Stop on conflicts or unverified writes. After interruption check `get_operation_status` with the proposal ID and reconcile History and `list_develop_snapshots` before proposing remaining work. Restore with `apply_develop_snapshot` only after separate approval and a check for later edits, since it replaces all Develop edits.
9. Verify the representative, hardest edited frame and group boundaries visually before continuing. A cached preview can lag after edits. With permission use `get_photo_preview` with `render: "export"` for a current render. It adds History and refuses AI masks. Otherwise confirm in Develop or leave verification pending.
