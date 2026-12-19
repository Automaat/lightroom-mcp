---
name: catalog-cleanup
description: Audit Lightroom Classic for offline originals, duplicate names and delivery gaps, then stage a review collection on request.
---

# Catalog cleanup

1. Confirm scope and permission to share findings with this model. Keep paths, names and GPS private. For explicit IDs or a selection, use only `get_photo_metadata` with `sections: ["availability", "masks"]`, `include_revision: true` and `include_path: false` (1–100 IDs, metadata can include GPS). Require `scope: "selection"` from `get_selected_photos` for selections. Never expand a filmstrip fallback into a scan.
2. Only with explicit approval for a whole-catalog scan, use `audit_catalog` (analysis toolset, limit 1–100). Record the catalog ID via `get_selected_photos` with `limit: 0` and `include_revision: true` and check it across pages. While `has_more`, pass `scan_id` and use `next_offset` as `offset`, even after empty findings. Restart on expiry or catalog changes. Report partial `coverage` and `unsupported` reads.
3. Group findings by cause and deduplicate affected IDs. Matching filenames do not prove duplicate content. Offline originals can be on disconnected drives. Preserve edits and existing decisions. Never delete, move, relink or publish anything.
4. Only on request, read the [Library write checklist](../references/library-writes.md). Without it, stay read-only. Confirm permission for the metadata checks. Get explicit approval for a unique new collection and exact IDs. Use `create_collection`, then `add_to_collection` with its returned path and at most 100 verified IDs per batch. Leave existing collections alone.
5. Verify membership by paging `get_collection_photos`. Stop on discrepancies. For recovery, separately approve removing only confirmed additions with `remove_from_collection`. Leave the collection for manual review.
