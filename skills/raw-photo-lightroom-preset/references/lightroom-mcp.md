# Lightroom MCP Integration

## Server capabilities

Upstream repository: `https://github.com/Automaat/lightroom-mcp`

Detect available tools at runtime because main can differ from the installed release. Enable `LIGHTROOM_MCP_TOOLSETS=develop` in the MCP server environment for this workflow, or `develop,masks` for local masks. The `all` option enables every group, including future additions. In the desktop bundle, set **Enabled toolsets**. Restart the server after changing the setting. The default exposes only core catalog and metadata tools.

## Why it helps

The integration adds the missing feedback loop:

- `get_selected_photos`: identify representatives selected in Lightroom.
- `get_photo_metadata`: read EXIF for one `photo_id` or up to 100 `photo_ids`. Batch results contain `photos` in request order and `missing` identifiers; repeated identifiers return repeated entries. Pass `sections: ["developSettings"]` to read every Develop key supported by `set_develop_settings` for each photo. Single-photo results keep their existing shape.
- `get_photo_preview`, `get_photo_previews` and `get_photo_stats`: inspect cached JPEGs and measurements for culling.
- `set_develop_settings`: apply bounded global/HSL/detail settings.
- `create_develop_snapshot`, `list_develop_snapshots`, `apply_develop_snapshot`, and `delete_develop_snapshot`: save and restore a photo's Develop state and manage its snapshots.
- `export_photos`: render the actual Lightroom result for visual comparison. When available, request `include_manifest: true` for up to 100 inputs. Keep the returned `catalog_id` and `manifest` together for local proofing. Pair only `exported` rows by UUID and final path. Leave uncertain mappings unverified.
- `copy_develop_settings`: apply an approved subset to a cluster.
- `get_develop_preset`: read exact historical preset settings.
- `compare_develop_presets`: diff an approved look and a versioned candidate.
- `create_develop_preset`: capture explicit settings from a representative as a plugin-managed checkpoint, or pass `values` to build one from computed settings without a source photo.
- `get_develop_range`: read a slider's real minimum and maximum on a photo before choosing values; ranges differ between raw and non-raw files.
- `export_develop_settings`: write many photos' settings to one JSON file instead of reading them into context.
- `export_develop_preset`: copy an exportable backing file without overwriting.
- `apply_denoise`: apply AI Denoise on Lightroom Classic 15+.
- `list_masks`, `create_mask`, `create_mask_batch`, `combine_mask`, `invert_mask`, and `delete_masks`: inspect and manage local masks. Call `delete_masks` with only `photo_ids` to remove empty masks in bulk without opening Develop; use `photo_id` and exactly one of `mask_ids`, `tool_ids` or `all` for targeted deletion.
- `create_gradient_mask`, `update_gradient_mask`, `create_brush_mask`, `add_brush_strokes`, `create_range_mask`, `create_mask` with `type: "people"` or `type: "landscape"`: create or edit mask geometry and AI parts on supported Lightroom versions.
- `get_mask`, `set_mask_adjustments`, `set_mask_curves`, and `edit_mask_point_colors`: read and adjust a mask's local sliders, curves, and Point Color. `get_mask` reads all three in one session; pass `kinds: ["adjustments"]`, `["curves"]` or `["point_colors"]` to read only selected kinds.

This improves setting selection. It does not by itself create a canonical preset XMP.

## Adjustment examples

Use the approved photo ID and a mask ID from `list_masks`. Check the tool list first. Apply only the requested change and verify each pass.

- For `set_develop_settings`, a `settings` example is `{"Exposure2012": 0.5, "SaturationAdjustmentOrange": -10}`. A separate curve pass can use `{"ToneCurvePV2012": [0, 0, 64, 48, 192, 210, 255, 255]}`.
- For `set_mask_adjustments`, an `adjustments` example is `{"local_Exposure": 0.5, "local_Shadows": -20}`.
- For `set_mask_curves`, a `curves` example is `{"main": [0, 0, 128, 140, 255, 255]}`. Read the flat array as alternating input and output values.

## Current gaps

- For older versions without an export manifest, export one representative per unique folder and inspect the new file.
- No virtual-copy, undo, or reset tool.
- Adobe's SDK creates plugin-managed presets that are hidden from the Develop panel. Use versioned names and export/import the accepted file, or create a visible canonical preset through Lightroom's UI.
- A preset can be exported only when Lightroom exposes a backing file. Built-in presets can lack one, and the backing format is determined by Lightroom.
- Global develop-setting allowlists do not expose Profile, Color Grading, Calibration, or global Point Color. Local Point Color is available through the mask tools above.
- Global develop-setting schemas do not enforce Lightroom-specific numeric ranges. Apply the bounds in the v2 workflow or fallback generator.
- `copy_develop_settings` without an explicit field list copies the full source settings. Always provide the intended field list for cluster work.

## Safe closed-loop sequence

After an edit, treat `rendered_by: "cache"` as `freshness: "unknown"`, even after waiting or reading the settings back. Compare `requested_size` with the actual long edge (`width` and `height`, or `source_width` and `source_height` for a region). An `undersized` JPEG can hide detail. A full-sized one can still show the previous edit.

For a single comparison, explicitly request `get_photo_preview` with `render: "export"` only when a History entry is acceptable. This records `freshness: "at_render"` and requires write access to the active catalog. For photos with AI masks this option is refused. If no fresh render is available, mark the comparison unverified and pause adjustments.

1. Require Lightroom Classic to be open and the Lightroom MCP plugin server to report connected sockets.
2. Use a user-selected representative or an explicitly approved test photo.
3. Capture metadata/develop settings and export baseline.
4. Read the approved historical preset when one exists.
5. Change only the current pass's keys with bounded values.
6. Re-read settings and export to a new empty folder.
7. Inspect before/after. Create a uniquely versioned plugin checkpoint only for explicit intended fields.
8. Compare the candidate checkpoint against the approved historical preset and record the diff.
9. Continue, revert by applying recorded values when possible, or stop for manual Lightroom work.
10. Export the accepted checkpoint to a new filename, import/round-trip it in Lightroom, then copy an approved subset only after user approval.

Do not use this route on a master edit when the baseline cannot be restored with the available tool subset.

## Preset creation decision

- Best with Lightroom MCP: create a versioned plugin checkpoint from explicit intended fields, compare it to the approved look, export it, then import/round-trip it in Lightroom.
- Best for a visible Develop-panel preset: use Lightroom's Create Preset UI from the accepted representative and select only intended fields.
- Acceptable fallback: use `generate_xmp_preset.py` for supported global settings, then import and visually validate it in Lightroom.
- Not acceptable: wrap the old one-shot XMP generator in MCP and call that a closed loop.

## Installation boundary

This is an optional local dependency. Do not install packages, edit Codex MCP configuration, or install a Lightroom plugin unless the user requests that setup. A newly configured MCP server normally requires restarting the local Codex client before its tools become available in a new task.
