---
name: photo-culling
description: Review Lightroom Classic selections and bursts, compare keepers and propose reversible pick or reject flags.
---

# Photo culling

1. Confirm which IDs to review and that the user allows this model to see previews and metadata, including possible GPS. Keep them private. For a selection, require `get_selected_photos` to report `scope: "selection"`. Stop on filmstrip fallback. Read `get_photo_metadata` for up to 100 IDs with `include_revision: true` and `include_path: false`. Preserve existing flags, ratings, labels and reasons.
2. For bursts, use `find_duplicate_groups` on up to 100 scoped IDs as a suggestion. Compare up to 20 IDs per `get_culling_board`. Match numbered tiles to resolved IDs. Review `remaining_ids` separately. Leave missing, stale, small or ambiguous previews undecided. Explain each proposed pick or reject. Never delete photos or assign stars.
3. Before any write, including a board action, read the [Library write checklist](../references/library-writes.md). Without it, stay read-only. Require explicit approval of the IDs and flags. Use the board once or call `set_rating_and_flag` with one approved flag and matching `photo_ids` and `flag_revisions` from the tiles in the same order (1–20). Skip tiles without a revision.
4. Verify `pickStatus` with `get_photo_metadata` (pick 1, reject -1, none 0). Stop and refresh on conflicts. For recovery use fresh board revisions and separately approved previous flags.
