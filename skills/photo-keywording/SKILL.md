---
name: photo-keywording
description: Suggest and verify Lightroom Classic keyword assignments using the existing hierarchy and exact keyword paths.
---

# Photo keywording

1. Confirm the IDs and permission for this model to read metadata (including GPS), the keyword hierarchy and any necessary previews. Keep these private. For a selection, require `scope: "selection"` from `get_selected_photos` and stop on filmstrip fallback. Read `keywordPaths` through `get_photo_metadata` with `include_revision: true` and `include_path: false` for 1–100 IDs.
2. Page `list_keywords` to resolve parent-first paths such as `Places|Europe|Paris`. Check synonyms and export visibility. Preserve existing assignments and skip duplicates, ambiguous names and uncertain subjects. Never infer identities, sensitive traits or precise locations. Propose only existing terms. Do not rename, create or remove taxonomy nodes.
3. Before writing, read the [Library write checklist](../references/library-writes.md). Without it, stay read-only. Obtain explicit approval of each ID and path. Group identical additions in batches of at most 100 IDs and 100 paths. Use `set_keywords` with `add_keywords` and `create_missing: false`. Skip plain names unless unique throughout the tree.
4. Verify the complete `keywordPaths` set for every ID. Stop on missing IDs or unexpected changes. For recovery obtain separate approval and use `remove_keywords` only for confirmed additions. A plain name removes all matches, so recheck uniqueness and leave any ambiguity for manual review. Verify the original paths again.
