# Lightroom Classic MCP Server

Lets Claude (and other AI assistants) talk to your **Adobe Lightroom Classic** photo catalog. Search photos, set ratings, edit develop settings, manage collections, import/export — all by chatting.

[![npm](https://img.shields.io/npm/v/@mskalski/lightroom-mcp.svg)](https://www.npmjs.com/package/@mskalski/lightroom-mcp)
[![release](https://img.shields.io/github/v/release/Automaat/lightroom-mcp.svg)](https://github.com/Automaat/lightroom-mcp/releases/latest)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-mskalski-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/mskalski)

> **Works with:** Claude Desktop, Claude Code, Codex CLI, Cursor, Windsurf, VS Code.
> **Needs:** Lightroom Classic on macOS or Windows. Nothing else — no programming required.
> **Other languages:** [繁體中文](README.zh-TW.md)

---

## Install (Claude Desktop — easiest, 3 steps)

This is the recommended path. Takes ~2 minutes, no terminal needed.

### 1. Download the installer

Go to the [latest release page](https://github.com/Automaat/lightroom-mcp/releases/latest) and download the file ending in **`.mcpb`** (it's near the top, called `lightroom-mcp-<version>.mcpb`).

### 2. Double-click the downloaded file

Claude Desktop opens automatically and asks: *"Install Lightroom Classic extension?"*. Click **Install**.

> Don't have Claude Desktop yet? Get it free from [claude.com/download](https://claude.com/download). It runs on Mac and Windows.

### 3. Turn on the plugin in Lightroom

1. **Quit and reopen Lightroom Classic.** (The plugin needs a restart to show up.)
2. In Lightroom, click **File** in the menu bar → **Plug-in Manager**.
3. In the left list, click **Lightroom MCP**.
4. On the right, click the **Start Server** button.
5. You should see "Server running" appear. Done!

### Try it

Open Claude Desktop and type:

> *List all my Lightroom collections.*

Claude will list every collection in your catalog.

Some other things to try:
- *"Find all my 5-star photos from last summer."*
- *"Add the keyword 'portfolio' to the photos I have selected in Lightroom."*
- *"Apply the 'Vivid' develop preset to these photos."*
- *"Compare my approved 'John Warm v3' preset with the current candidate."*
- *"Create a versioned preset checkpoint from this representative photo and export it."*
- *"Export the selected photos to my Desktop as JPEGs at 2000px wide."*

---

## Install (other AI tools)

Already using Claude Code, Codex, Cursor, Windsurf, or VS Code? Pick your tool below. **All paths still end with the Lightroom step from the section above** — restart Lightroom and click **Start Server** in Plug-in Manager.

The npm server requires Node.js 20 or later.

<details>
<summary><b>Claude Code</b></summary>

Load the Claude plugin from a checkout to get the MCP server and the bundled skills together:

```bash
git clone https://github.com/Automaat/lightroom-mcp.git
claude --plugin-dir ./lightroom-mcp
```

Use `/plugin` to check that `lightroom` is loaded. Use `/lightroom:photo-culling`,
`/lightroom:catalog-cleanup`, `/lightroom:photo-keywording`,
`/lightroom:client-proofing`, `/lightroom:export-quality-control`,
`/lightroom:wedding-workflow`, `/lightroom:real-estate-editing`,
`/lightroom:reference-style-matching` or
`/lightroom:raw-photo-lightroom-preset`. Node.js 20 or later is required. The
plugin starts the published npm server with `npx`. That package includes the Lua bundle and
installs it on first start when no Lightroom MCP plug-in is already installed.
Restart Lightroom and click **Start Server** in Plug-in Manager.

The same `.mcpb` file as Claude Desktop also works. To install only the MCP server:

```bash
claude mcp add lightroom -- npx -y @mskalski/lightroom-mcp
```

</details>

<details>
<summary><b>Codex CLI</b></summary>

```bash
codex mcp add lightroom -- npx -y @mskalski/lightroom-mcp
```

The Lightroom plugin installs itself the first time Codex talks to the server.

To add Develop and mask tools, pass `--toolsets` in `~/.codex/config.toml`:

```toml
[mcp_servers.lightroom]
command = "npx"
args = ["-y", "@mskalski/lightroom-mcp", "--toolsets", "core,develop,masks"]
```

Some clients, Codex Desktop among them, do not pass the `env` block to the server, so `LIGHTROOM_MCP_TOOLSETS` set there has no effect. Flags work in every client. At startup the server logs one stderr line, such as `Effective config: toolsets core,develop,masks (flag --toolsets); read-only false (default); writes in any catalog (default); ...`, showing what it enabled, whether `LIGHTROOM_MCP_ALLOWED_CATALOGS` limits writes, and where each value came from.

</details>

<details>
<summary><b>Cursor / Windsurf / VS Code (Continue, Cline, Roo, ...)</b></summary>

Open your client's MCP settings and add:

```json
{
  "mcpServers": {
    "lightroom": {
      "command": "npx",
      "args": ["-y", "@mskalski/lightroom-mcp"]
    }
  }
}
```

The plugin installs itself the first time your client starts the server. If your client only starts the server on first tool call, you can install the plugin upfront:

```bash
npx -y @mskalski/lightroom-mcp install-plugin
```

</details>

<details>
<summary><b>No Node.js installed? Use the standalone binary</b></summary>

1. Download the right file from the [latest release](https://github.com/Automaat/lightroom-mcp/releases/latest):
   - **Mac (Apple Silicon, M1/M2/M3/M4):** `lightroom-mcp-darwin-arm64`
   - **Mac (Intel):** `lightroom-mcp-darwin-x64`
   - **Windows:** `lightroom-mcp-windows-x64.exe`

2. **macOS only** — make it runnable and bypass Gatekeeper (the binary isn't signed):
   ```bash
   chmod +x ~/Downloads/lightroom-mcp-darwin-arm64
   xattr -d com.apple.quarantine ~/Downloads/lightroom-mcp-darwin-arm64
   ```

3. Download `LightroomMCP-macos.lrplugin.zip` (or `LightroomMCP-windows.lrplugin.zip`) from the same release and extract it next to the binary, so the `LightroomMCP.lrplugin` folder sits beside it. Then install the Lightroom plugin:
   ```bash
   ~/Downloads/lightroom-mcp-darwin-arm64 install-plugin
   ```

4. Point your AI tool at the binary's full path. Example for Codex:
   ```bash
   codex mcp add lightroom -- /Users/you/Downloads/lightroom-mcp-darwin-arm64
   ```

</details>

<details>
<summary><b>Install the Lightroom plugin manually (any client)</b></summary>

If you'd rather drop the plugin in by hand:

1. Download the matching zip from the [latest release](https://github.com/Automaat/lightroom-mcp/releases/latest):
   - Mac: `LightroomMCP-macos.lrplugin.zip`
   - Windows: `LightroomMCP-windows.lrplugin.zip`
2. Unzip it. You get a folder called `LightroomMCP.lrplugin`.
3. Move that folder into Lightroom's Modules folder:
   - **Mac:** `~/Library/Application Support/Adobe/Lightroom/Modules/`
   - **Windows:** `%APPDATA%\Adobe\Lightroom\Modules\`
   - (If the `Modules` folder doesn't exist, create it.)
4. Restart Lightroom → **Plug-in Manager** → **Start Server**.

</details>

---

## Bundled workflows

Choose a prompt in your MCP client. The npm server, desktop bundle and standalone
binary expose the same prompts through `prompts/list` and `prompts/get`.

- `photo-culling` compares a selection and proposes picks or rejects.
- `catalog-cleanup` reports issues and can stage a new review collection. A
  whole-catalog audit requires the `analysis` toolset and explicit permission.
- `photo-keywording` proposes existing keyword paths for specific photos.
- [`client-proofing`](skills/client-proofing/SKILL.md) exports local proofs and
  previews [client favorites](#matching-client-favorites) with the `delivery`
  toolset. Review unmatched names before approving a new collection.
- [`export-quality-control`](skills/export-quality-control/SKILL.md) walks through
  [offline verification](#verify-a-delivery-offline) with the CLI and ExifTool.
  Hold delivery on GPS warnings or incomplete checks. Neither workflow uploads,
  shares or overwrites files.
- `raw-photo-lightroom-preset` includes the full RAW editing and preset workflow.
- [`wedding-workflow`](skills/wedding-workflow/SKILL.md) shortlists moments,
  groups keepers by light and tests a look on representative frames.
- [`real-estate-editing`](skills/real-estate-editing/SKILL.md) checks room
  perspectives. Measure guides before lens corrections, crop and Transform.
- [`reference-style-matching`](skills/reference-style-matching/SKILL.md) compares
  a catalog look or [local JPEG](#matching-an-external-reference) against a target.

The three editing workflows use `develop`. [Comparing edits](#comparing-edits)
requires Lightroom Classic 14.3+, write access and online originals without AI
masks. Otherwise review the proposed look manually. Approve each batch separately,
keep the per-photo snapshot IDs and verify the result in Develop or a fresh render.
Cached previews can show an earlier edit. Export renders add History.

The three Library prompts load the [write checklist](skills/references/library-writes.md)
only when needed, through the MCP resource `lightroom://skills/library-writes`.
If the client cannot read it, stop at a proposal. When using the skills directly
from a checkout, keep `skills/references/` beside the skill directories.
The prompts work without a running plug-in. Reading or changing photos needs
a connection to Lightroom Classic.

## Something not working?

1. Open Lightroom → **File → Plug-in Manager → Lightroom MCP → Show Status**. Both sockets should say `connected: true`. If not, click **Start Server**.
2. Make sure you **fully quit and reopened Lightroom** after install (Cmd+Q on Mac, Alt+F4 on Windows). "Reload Plug-in" alone is not enough.
3. See [Troubleshooting](#troubleshooting) below for specific errors.

## Tools

By default, the server exposes only core catalog and metadata tools. Set `LIGHTROOM_MCP_TOOLSETS` in your MCP client’s server environment, or pass `--toolsets` in the server's arguments, to a comma-separated list such as `develop,masks` or `analysis,workflow,delivery`. Use `all` to opt in to every group, including future additions. The `workflow` group resolves saved photo UUIDs and manages Smart Previews, metadata presets, collection names and locations, and saved smart collection rules. The `delivery` group reads local publish status and matches client favorites. The `analysis` group checks catalog issues and offers optional local visual search. Existing tools stay in their original groups. Unknown names stop startup. Use the flag when your client does not pass `env` to the server. Core stays enabled. Restart the server after changing the setting; its tool list stays fixed for the session, and disabled tools cannot be called. In the desktop bundle, use **Enabled toolsets**.

Set `LIGHTROOM_MCP_READ_ONLY` to `true` or `1`, or pass `--read-only`, to hide write tools and refuse calls to them before they reach Lightroom, including when this server forwards through another bridge. The switch applies within the enabled toolsets. Exports (`export_photos`, `export_photo_metadata`, `export_develop_preset`, `export_develop_settings`) write files and are blocked. Read tools for masks and other Develop settings can briefly switch the module, photo or selected mask, then restore the previous view; they do not change photo data. Previews return image data in memory using Lightroom's preview cache. In the desktop bundle, enable **Read-only mode**. Restart the server after changing this setting.

Set `LIGHTROOM_MCP_ALLOWED_CATALOGS` to allow writes only in known catalogs. List catalog files, folders or patterns with `*` and `?`, separated by `;` or new lines; a folder allows every catalog anywhere inside it, and `*` and `?` never match a path separator. Before each write, the server asks Lightroom which catalog is open and refuses the call when the catalog matches no entry or cannot be read, including when this server forwards through another bridge. Operation status lookups also check the allowlist. Other reads are exempt, but `save_to` and `render: "export"` on the preview tools count as writes. Matching ignores letter case on macOS and Windows and Unicode normalization (NFC or NFD), and `~/` expands to your home folder. Unset or empty allows writes in any catalog. In the desktop bundle, use **Allowed catalogs for writes**. Restart the server after changing this setting.

A master and its virtual copies share a file path. For catalog writes, use their numeric photo IDs. A shared path rejects the whole batch before any photo changes. The error lists the master ID first, followed by the copy IDs. Reads and dry runs still use the last match in catalog order.

Before acting on a selection, call `get_selected_photos` with `{"include_view":true,"limit":0}`. This reads the Library without changing the view or fetching photo rows.

- `scope` is `selection` when a photo is active and `filmstrip` when nothing is selected. `count` covers the entire target set, even on an empty page. `active_photo_id` is present only for a selection.
- `include_view` adds `active_sources` with source types, names and collection IDs. Built-in sources use Lightroom's catalog identifiers. Folder paths require `include_path: true`.
- `view_filter` reports the preset name when available and supported SDK fields. Check `filtersActive` for attributes (stars, flags, labels, edits and copy types), `searchStringActive` for text and `columnBrowserActive` for metadata columns. The response can include search text. Unsupported fields are omitted. `available: false` means Lightroom could not report the filter.

Without `photo_ids`, `export_photo_metadata` uses the selection at export time or the entire filtered filmstrip if nothing is selected. To keep the target fixed, pass explicit IDs from the reviewed pages. The tool reports `scope` as `photo_ids`, `selection` or `filmstrip` in its reply. The JSON file format stays the same.

To save a selection, pass `include_revision: true` to `get_selected_photos`, `search_photos`, `get_collection_photos` or `get_photo_metadata`. Save the top-level `catalog_id` and each photo’s exact `uuid` in order. With `workflow` enabled, send them to `resolve_photo_uuids` as `catalog_id` and `uuids` (1–100 per call). Each entry in `photos` keeps its position, including repeats. A match gives the current local `id`, `isVirtualCopy` and revision fields. An unknown UUID returns `{ "uuid": "...", "missing": true }`. A master and its virtual copies have distinct UUIDs.

- The plug-in checks the SHA-256 digest of the open catalog path before looking up any UUIDs. Moving or renaming a catalog changes its `catalog_id`. Replacing a catalog at the same path keeps the same digest, so refresh saved identities after a replacement.
- When available, `lastEditTime` is measured in seconds since 2001-01-01 UTC. It records edit time, not capture time. `editCount` can group several changes within a few seconds. Neither field guarantees a unique revision or detects every change.
- UUID resolution returns no paths. Revision reads omit original and Smart Preview paths unless you pass `include_path: true`. For compatibility, metadata reads without revisions still include paths by default. Pass `include_path: false` to omit them.

The Develop toolset includes presets, settings, snapshots, virtual copies, style summaries, Lens Blur, Denoise and Remove spots. The masks toolset includes all local mask tools. The table below lists every tool, including opt-in tools.

Use `get_photo_metadata` with `sections: ["availability"]` to check offline access. Each photo's `availability.original` checks the original path. `lightroomHint` reports Lightroom's own estimate. Both return `online`, `offline` or `unknown`. Lightroom can still report online when only a Smart Preview remains. Neither check guarantees an export. `smartPreview` is `present`, `absent`, `unsupported_video` or `unknown`. When present, `smartPreviewInfo` gives `smartPreviewPath` and, when available, `smartPreviewSize` in bytes.

With `workflow` enabled, use `list_metadata_presets` before applying a saved copyright or IPTC preset. For example, call `apply_metadata_preset` with `{"preset_name":"Studio rights","photo_ids":[42,43]}`. Lightroom applies the preset once per distinct photo. The plug-in never opens a preset file. The result reports the preset, the number of applications (`applied`), missing photo selectors and `cancelled` if stopped between batches of 50. Completed batches stay committed. Check field values with `get_photo_metadata`.

On Lightroom Classic 12.5 or later, `import_photos` accepts either or both preset UUIDs. Copy the exact values Lightroom lists.

- Set `metadata_preset_uuid` to a UUID from the `id` field of `list_metadata_presets` (`workflow`). Path IDs work only with `apply_metadata_preset`.
- Set `develop_preset_uuid` to the `uuid` of a `lightroom` entry in `list_develop_presets` (`develop`). Plug-in presets and names are unsupported.

Both selectors are checked before copying or importing. Lightroom applies them when adding a new photo. Existing photos can join the requested collection without changing their metadata or edits. A sidecar JPEG receives no separate edits unless imported as a photo with `separate_jpegs`. Import does not run an AI update pass. For adaptive presets, inspect `get_photo_metadata` with `sections: ["developSettings", "masks"]` and use `update_ai_settings` on photos with pending AI settings (Lightroom Classic 13.3+).

Enable `workflow` for the two Smart Preview writes. Both take 1–100 explicit `photo_ids` and return ordered `results` with each selector's `id` and `status`. Check individual failures even when `complete` is true. Cancellation between photos leaves unprocessed targets marked `not_attempted`. After a lost reply, read availability again before retrying.

| Tool | What it does |
| --- | --- |
| `search_photos` | Search by filename, keywords, rating, date, camera, lens, ISO, focal length (mm), flag, color label, edited status, file type or folder; filters intersect. |
| `get_selected_photos` | Inspect selection or filmstrip scope, the active photo and, with `include_view`, Library sources and filters. |
| `resolve_photo_uuids` | Resolve 1–100 saved UUIDs in the same catalog, preserving input order and duplicates (`workflow`). |
| `rotate_photos` | In `workflow` on Lightroom Classic 11.4+, pass 1–100 `photo_ids` and `direction` (`left` or `right`). Lightroom turns each distinct photo 90° once without selecting it. Ordered `results` report `before` and `after` orientations for verified turns. Check each status even if `complete` is true. Cancellation leaves completed turns in place and marks the rest `not_attempted`. After a failure or lost reply, check the displayed preview before retrying. Another call turns the photo again. |
| `build_smart_previews` | Build offline editing copies. Skips existing previews, videos and originals whose presence cannot be confirmed. |
| `remove_smart_previews` | Discard offline editing copies with `confirm: true`. Originals stay on disk. Removing the preview of an offline original loses offline access until the original returns. |
| `get_photo_metadata` | Keywords (names and full paths), EXIF, GPS, IPTC location and copyright for one `photo_id` or up to 100 `photo_ids`. Batch results return `photos` in request order and `missing` identifiers. Pass `sections: ["developSettings"]` to include develop settings for each (or `develop_groups`, such as `["transform", "crop", "upright"]`, for only those groups), or `["masks"]` for the saved masks (count, per-mask components and, for AI masks, whether Lightroom has finished computing them) without opening Develop. |
| `summarize_develop_settings` | Read-only medians and ranges of numeric Develop settings by camera and ISO (1–400, 401–1600, 1601–6400, 6401+, unknown). Rating ≥4 by default; optional exported filter intersects rating. Reads up to 200 photos; reports matched/scanned/truncated and settings omitted to keep each group under 6,000 characters. Excludes crop, perspective and white balance. |
| `get_photo_preview` | JPEG preview of one photo (raw files too), optionally cropped to a rendered-frame region. `size: "cull"` requests 512 for culling; `"detail"` requests 1024 for inspecting details. Numeric sizes 64–2048 and the default 512 remain supported. `save_to` writes the JPEG into a folder and returns its path instead of the image. Lightroom's cached preview can fail with `error loading thumb` for minutes after a Develop change; `render: "export"` renders the current settings through an export instead (about 2 s). Lightroom lists that export in the photo's History, so it only runs when asked, and it is refused for photos with AI masks, whose export can open a blocking dialog. |
| `get_photo_previews` | Up to 20 ordered JPEG thumbnails or one numbered grid with `contact_sheet: true`. Includes per-photo errors and partial timeout results. Use `save_to` to write the JPEGs into a folder. |
| `get_culling_board` | Compare up to 20 cached thumbnails. Optional `suggested_keeper_ids` marks resolved photo IDs from duplicate ranking. MCP Apps hosts can show an interactive board. Other clients get the same numbered JPEG and JSON tile map. |
| `get_photo_stats` | Rendered-preview luminance histogram, clipping fractions, mean luminance and sharpness for up to 20 photos. Optional named regions measure RGB clipping, cast, lightness, colorfulness and local sharpness. Errors stay with each photo. |
| `suggest_corrections` | [Inspect dust and alignment](#inspect-dust-and-alignment) on one approved preview. Read-only, requires `analysis`. |
| `find_duplicate_groups` | Group near-duplicates and bursts by JPEG dHash and raw capture time. Optionally rank keepers across pages and review them on numbered contact sheets. |
| `set_gps` | Set the GPS position (decimal degrees) of photos. |
| `set_location` | Set the IPTC location (sublocation, city, state, country, ISO code) of photos. |
| `set_ai_metadata` | Store or clear private AI scores (0–100) and reasons (up to 1024 characters). |
| `get_ai_metadata` | Read private AI scores and reasons for up to 1000 photos in one batch. |
| `set_metadata` | Set title, caption, headline, creator and copyright fields of photos. |
| `list_metadata_presets` | List Lightroom metadata presets in `workflow`. Each entry has a name and an opaque ID (UUID or path). Available in read-only mode. |
| `apply_metadata_preset` | In `workflow`, pass 1–1000 `photo_ids` and either `preset_id` from the current list or an exact `preset_name`. Use the ID for names that differ only by case. A preset can replace or clear fields. |
| `get_operation_status` | [Recover a long write](#recovering-a-long-write) after a timeout or cancellation. |
| `get_catalog_info` | Open catalog path and name, `lightroom_version` and `plugin_version` (major, minor, revision, build), platform and runtime `capabilities`. Each feature reports `available` and a reason when unavailable. See [runtime checks](tests/e2e/live/README.md#compatibility-report). |
| `list_folders` | Catalog folders in tree order, with full paths and direct photo counts (paginated). |
| `get_folder_photos` | Photos by full folder path, optionally including subfolders (paginated). |
| `resolve_photo_ids` | Map up to 5000 file names to photo IDs in one call, across the catalog or one folder (optionally with subfolders). Matching ignores ASCII case and Unicode normalization (NFC or NFD); virtual copies are skipped unless `include_virtual_copies` is true. Returns `resolved`, `ambiguous` (names several photos share) and `missing`. |
| `list_collections` | All collections and collection sets. |
| `create_smart_collection` | Save `search_photos` filters as a smart collection; requires a filter and supports parent collection set paths. |
| `get_smart_collection_rules` | Read a smart collection by `collection_name` (listed path or unique name). Returns the full `description` tree with `combine` and `rules`, plus `filters` when `editable` is true. Requires `workflow`. |
| `set_smart_collection_rules` | Replace **all** rules using `collection_name` and a nonempty `filters` object. Start with the filters returned by the reader to keep existing criteria. Nested groups and unsupported rules are read-only. Check membership with `get_collection_photos`. Requires `workflow`. |
| `rename_collection` | Rename a regular or smart collection with `collection_name` (listed path or unique name) and `new_name` (one name). Returns `original_path` and `path` after checking members and rules. Requires `workflow`. |
| `move_collection` | Move a regular or smart collection by `collection_name` to an existing `parent` set path such as `Trips / 2026`, or pass `to_root: true` for the top level. Returns `original_path` and `path` after checking members and rules. Requires `workflow`. |
| `audit_catalog` | [Audit the catalog](#auditing-the-catalog) before editing or delivery. Requires `analysis`. |
| `update_visual_index` | Refresh or delete local embeddings for up to 16 approved UUIDs. Requires [local visual search](#local-visual-search) and write access. |
| `search_visual_index` | Rank a filtered page by text or a reference photo and report indexing coverage. Requires [local visual search](#local-visual-search). |
| `suggest_photo_metadata` | [Preview species keywords and aesthetic rankings](#local-photo-suggestions) for up to 16 indexed photos. Requires `analysis`. |
| `apply_photo_suggestions` | Apply an approved subset of one preview to existing keyword paths or empty private AI fields. Requires `analysis` and write access. |
| `search_immich` | Send an approved text query to [your Immich server](#optional-immich-search) and match original paths locally. |
| `get_publish_status` | [Check for photos awaiting publication](#checking-publish-status) in the catalog. Requires `delivery`. |
| `preview_favorites` | [Match Pic-Time and Pixieset favorites](#matching-client-favorites) to photos and preview a collection. Read-only. Requires `delivery`. |
| `create_favorites_collection` | Create the previewed collection with only the approved photo IDs. Requires `delivery` and write access. |
| `create_collection` | New collection, optionally inside a collection set path (`Trips / 2026`); missing sets are created. |
| `add_to_collection` | Add photos to a collection, by name or by its `list_collections` path. |
| `get_collection_photos` | Photos in a collection, regular or smart (paginated). Set `include_revision: true` to request `uuid`, `lastEditTime` (seconds since 2001-01-01 UTC) and `editCount` when available. Rapid edits can share a count. This option does not enable file paths. |
| `remove_from_collection` | Remove photos from a collection (they stay in the catalog). |
| `delete_collection` | Delete a collection (its photos stay in the catalog). |
| `delete_collection_set` | Delete a collection set; one with contents needs `delete_contents: true` (photos stay in the catalog). |
| `set_keywords` | Add or remove keywords on photos, by name or by hierarchy path (`Places\|Europe\|Paris`). |
| `remove_keyword_subtree` | Detach a parent keyword and its descendants from selected photos, or explicitly from the whole catalog. Keyword nodes stay in the catalog. |
| `list_keywords` | The keyword hierarchy as full paths, with synonyms. |
| `rename_keyword` | Rename a keyword everywhere it is used. |
| `set_keyword_synonyms` | Replace, add or remove a keyword's synonyms; reads the stored list back. |
| `undo_last_step` | Undo one step in Lightroom’s shared history with `confirm: true`; this includes user and other plug-in actions. |
| `set_rating_and_flag` | Set a 0-5 star rating, a pick flag (`pick`, `reject`, `none`), or both in one write. |
| `remove_photos_from_catalog` | Remove up to 100 specified photos from the catalog with `confirm: true` (Lightroom Classic 14.3+). Files stay on disk; catalog edits and metadata are lost. Selects in the photos' folders (All Photographs if one is not found), retrying for up to 30 s on large catalogs. Restores module, sources and surviving selection; Library remains in grid view. Include all virtual copies when removing a master. |
| `set_color_label` | Set a red, yellow, green, blue or purple label, or clear it. |
| `import_photos` | Import a file or folder into the catalog. A JPEG with a non-DNG raw file of exactly the same name stays the raw's sidecar unless `separate_jpegs` is set. Files already in the catalog are counted and left unchanged. |
| `export_photos` | Export with format / quality / maximum width and height, or with a saved export preset. `settings` sets other export-dialog values (file naming, metadata, color space, bit depth, output sharpening, DNG options), keyed as in `.lrtemplate` files without `LR_`. `photos_per_session` (1-50, default 1) renders several photos in one export session, which is faster; a cancel then waits for the running session. One export runs at a time. A photo with outdated AI settings can open Lightroom's AI Updates dialog, which blocks until dismissed. |
| `list_export_presets` | List saved export presets and whether `export_photos` can use them. `include_settings: true` adds each usable preset's values that `export_photos` `settings` accepts. |
| `export_photo_metadata` | Write metadata and keyword paths to JSON for explicit IDs, the selection or, with neither, the whole filmstrip. |
| `list_develop_presets` | Discover presets and plugin checkpoints by name (`query`) or exact `folder`, with `limit` (default 100) and `offset`. Returns `name`, `folder`, `scope`, `uuid`, total `count` and `has_more`; use `get_develop_preset` for `file`. |
| `get_develop_preset` | Read settings and backing-file metadata for one exact preset. |
| `compare_develop_presets` | Diff an approved historical preset against a candidate. |
| `create_develop_preset` | Capture explicit settings from a photo, or build them from a `values` object checked like `set_develop_settings`, as a versioned plugin checkpoint. |
| `export_develop_preset` | Copy a custom/checkpoint preset backing file without overwriting. |
| `export_develop_settings` | Write the Develop settings of up to 3000 photos, or only the listed `keys`, to one JSON file, keyed by SDK name. Returns counts and missing IDs, not the settings. Refuses an existing file unless `overwrite` is true. |
| `apply_develop_preset` | Apply an exact preset by UUID or disambiguated name; recomputes AI masks per photo (LrC 13.3+). Writes 10 photos at a time and can be cancelled between them. |
| `copy_develop_settings` | Copy develop settings between photos; recomputes copied AI masks per photo (LrC 13.3+). Writes 10 photos at a time and can be cancelled between them. |
| `resume_operation` | [Resume a keyed preset or copy batch](#resuming-a-preset-or-copy-batch) after interruption or restart. |
| `match_photo_style` | Match global style after a confirmed snapshot per target; preserves framing, white balance, lens corrections and local masks. Returns snapshot IDs for restoration. |
| `compare_edits` | Compare 1–4 Develop patches with a baseline, or supply an external JPEG to propose and compare a look. Requires write access, an online original, no AI masks and Lightroom Classic 14.3+. See [Comparing edits](#comparing-edits). |
| `set_develop_settings` | Write SDK settings on one photo or up to 100 distinct `items`. Optionally [preview and verify](#preview-and-verify-develop-edits) each edit. |
| `preview_batch` | [Review Develop edits or AI updates](#review-a-batch-before-writing) without writing. Available in read-only mode. |
| `approve_batch` | Apply the exact reviewed proposal once, or discard it. Requires write access. |
| `get_point_colors` | Read global Point Color swatches in Develop, indexed from 1 (LrC 13.2+, Process Version 3+). |
| `edit_point_colors` | Add a swatch with `SrcHue`, `SrcSat`, `SrcLum`, update fields or delete by index, or clear global swatches. Up to 8 unique sources. Leaves local masks unchanged. |
| `get_lens_blur` | Read Lens Blur state, controls, focal range and bokeh (LrC 13.3+, Process Version 3+); restores the Develop view. |
| `set_lens_blur` | Set Lens Blur controls after enabling depth computation; validates runtime ranges and saved readback, then restores the view. |
| `get_develop_range` | Read Lightroom's minimum, maximum and current value for 1–50 Develop sliders on one photo, since ranges differ between raw and non-raw photos (white balance is in kelvin on a raw photo, -100 to 100 otherwise). An unknown name gets its own error; a `*2012` name Lightroom rejects is retried without the suffix. Briefly opens the photo in Develop and restores the view. |
| `set_process_version` | Set photos to Version 1–6 with confirmation; refuses masked-photo downgrades and reports previous/actual versions. |
| `set_crop` | Set a straight crop from left/top/right/bottom edges as the photo is displayed (0–1 of the full frame after Transform, or of the current crop with `relative_to: "current"`). Edges must be at least 0.01 apart. Converts to Lightroom's stored frame for rotated photos, sets the crop angle to 0, restores the previous crop if Lightroom does not keep it (one `set_crop` per photo at a time), and returns the crop size in pixels. |
| `set_upright_guides` | Turn on Guided Upright from 2–4 guides drawn along edges that should be vertical or horizontal (points as displayed, with no Transform: Upright off, Transform sliders at 0, no crop). Replaces existing guides and briefly opens Develop so Lightroom computes the correction. Fails and restores the previous Upright settings, including the previous Guided correction, if the guides do not read back or no correction is computed. `get_photo_metadata` shows the saved guides (stored frame) and whether a Guided correction is saved in a read-only `upright` group. Lightroom keeps guides in the frame before lens corrections, so with a lens profile on, guides measured on a corrected preview are drawn further from the centre (about 0.8% on the tested Sony FE 35mm F1.4 GM, where the correction stayed within about 0.1°). `items` applies guides to up to 50 photos in one Develop session, continuing past failures. A Guided request that gets no correction is repeated before the call fails (2 of 140 live writes needed the second request); it works with Lightroom's window visible behind other apps. |
| `list_develop_snapshots` | List a photo’s saved develop snapshots. |
| `create_develop_snapshot` | Save current develop settings; set `replace` to update an existing name. |
| `create_virtual_copies` | Create named virtual copies of up to 25 photos; return master and copy IDs and restore selection. |
| `apply_develop_snapshot` | Restore a saved develop snapshot. |
| `delete_develop_snapshot` | Delete one saved develop snapshot. |
| `apply_auto_adjustments` | Apply Lightroom Auto Tone, Auto White Balance, or both, restoring the Develop view afterwards. |
| `reset_develop_adjustments` | Reset all develop adjustments on up to 100 photos; requires `confirm: true`. Checks that crop, Upright, masks, grayscale and the basic tone sliders were cleared, resetting once more if not; a photo that keeps them is reported `unchanged` with the kept settings and the call fails. Recover edits through Lightroom History. |
| `apply_denoise` | Turn on AI Denoise at an amount (LrC 15+); drives the Develop module photo by photo. |
| `update_ai_settings` | Update AI edits by `photo_id` or `photo_ids` (1–100 numeric catalog IDs, LrC 13.3+). Wait for Denoise to finish first. `dry_run` checks API support and counts AI mask components without writing. |
| `list_spots` | List Remove spots with their indices and complete SDK parameters (LrC 14.1+) |
| `update_spot` | Change a Heal spot's uppercase `params.Opacity` from 0 to 1 |
| `delete_spot` | Delete one Remove spot by index with `confirm: true` |
| `list_masks` | List a photo's masks with their ids, names, hidden state and component tools, and the stored range of each range mask tool, including the color sample's l, a and b (LrC 11+); briefly opens the photo in Develop. |
| `create_gradient_mask` | Place a linear or radial gradient mask from normalized image coordinates, as a new mask or a component of one; optional `adjustments` sets a new mask's sliders in the same call (cannot combine with `mask_id`); guarded write; briefly opens the photo in Develop. |
| `update_gradient_mask` | Move or reshape an existing linear or radial gradient by tool id; same guarded write. |
| `create_brush_mask` | Paint a brush mask from strokes (points in normalized image coordinates, radius, flow, feather, density, erase), as a new mask or a component of one; optional `adjustments` sets a new mask's sliders in the same call (cannot combine with `mask_id`); guarded write; briefly opens the photo in Develop. |
| `add_brush_strokes` | Paint more strokes into an existing brush by tool id; same guarded write. |
| `create_range_mask` | Create a luminance, color or depth range mask (one color sample point given as Lightroom's own l, a and b, which `list_masks` reads from a color range made in Lightroom, not as sRGB, or copied from an existing color range with `copy_sample_from`; depth needs a photo with device depth such as an iPhone Portrait HEIC and LrC 15.6), as a new mask or an add/subtract component of one; optional `adjustments` sets a new mask's sliders in the same call (cannot combine with `mask_id`); guarded write; briefly opens the photo in Develop. |
| `delete_masks` | With `photo_id`, delete masks or components by id, or all masks (LrC 11+); unknown ids delete nothing; briefly opens Develop. With only `photo_ids`, delete empty masks from up to 1000 photos without opening Develop or changing selection (LrC 14+). |
| `set_mask_adjustments` | Change any subset of a mask's local sliders (`local_Exposure`, `local_Contrast`, ...) by mask id; out-of-range values are rejected before anything is written (LrC 11+); briefly opens the photo in Develop. |
| `get_mask` | Read local adjustments, curves and Point Color in one Develop session; optional `kinds` selects `adjustments`, `curves` or `point_colors` (default all). Returns supported kinds and named errors for unsupported versions. |
| `set_mask_visibility` | Hide or show a mask with `photo_id`, `mask_id` and `hidden` (boolean). Add `tool_id` to change only that component. `list_masks` reports both hidden flags. Repeating the request returns `changed: false`. Briefly opens Develop (LrC 11+). |
| `invert_mask` | Invert a mask by id, in place or as an inverted copy that keeps the original (LrC 11.4+); briefly opens the photo in Develop. |
| `create_mask` | Create Subject/Sky/Background masks (LrC 11+) with optional adjustments, or People parts/Landscape categories (guarded write) with `type: "people", parts: [...]` or `type: "landscape", categories: [...]`; `combine_parts: true` puts the People parts in one mask. Returns mask ids; missing AI parts leave no new masks. People/Landscape reject `adjustments`; use `set_mask_adjustments` afterwards. A single person cannot be chosen. |
| `create_mask_batch` | Add the same Subject, Sky or Background mask with the same adjustments to up to 200 photos, each mask recomputed for its own photo; opens only the first photo in Develop; guarded write. |
| `set_mask_curves` | Set a mask's local tone curve per channel (main, red, green, blue) by mask id (LrC 12.3+); briefly opens the photo in Develop. |
| `edit_mask_point_colors` | Add, update, delete or clear a mask's local Point Color swatches by mask id (LrC 13.2+); briefly opens the photo in Develop. |
| `combine_mask` | Add, subtract or intersect a Subject, Sky or Background component on an existing mask by id and get the component's id (LrC 11+); briefly opens the photo in Develop. |

Guarded mask writes require stored ProcessVersion 15.4 and Lightroom Classic 15.6
or 16.0. Depth ranges require 15.6 and a device depth map.

On **Lightroom Classic 16.1.0 for macOS, build 202612111216**, the same process
version supports gradients, brushes, luminance and color ranges, Landscape with
`categories: ["sky"]` and Sky batches. Check
`get_catalog_info` → `capabilities.mask_geometry.verified_operations` for this
subset. Since each write replaces the full mask list, existing depth or AI masks
other than standalone Sky also block the write. You cannot add components to Sky.
People, other Landscape selections, other batches, copying Develop settings with
masks and depth remain disabled on this build. Other 16.1 builds and Windows
16.1 remain unverified. [Live results](tests/e2e/live/README.md#lightroom-classic-1610-on-macos)

Full schemas and parameter docs: [`server/src/list-tools-handler.ts`](server/src/list-tools-handler.ts).

AI scores and reasons stay in the catalog's private plug-in metadata. They do
not appear in the Metadata panel, searches, keywords, IPTC, XMP, or exports.
`set_ai_metadata` leaves omitted fields unchanged; pass `""` to clear a score
or reason. `get_ai_metadata` omits unset fields and reports missing photo IDs.
The initial provider schema is version 1: `aiScore` and `aiReason` are strings
(the tools convert the score to and from an integer). Changes to these
persistent field definitions require a schema version bump and migration;
incompatible field changes also require a field version bump.

`copy_develop_settings` and `apply_develop_preset` accept `dry_run: true` to
preview without writes or AI recomputation. Replies include per-setting totals
and detail for at most five targets. `detail_truncated` flags omitted detail;
`missing_count` and one-based `missing_indices` identify missing inputs when
`missing_truncated` limits their path detail.

Both tools count each resolved photo once per call for previews, progress,
writes and AI updates.
When several IDs or paths resolve to the same photo, the first selector sets
its place in the batch and appears in preview details and `remaining_ids`.
Use local IDs to target distinct virtual copies that share a path. Missing
selectors retain their original input positions, including repeated misses.

`apply_develop_preset` and `copy_develop_settings` write settings, then
recompute AI masks. Both passes report progress between transactions of up
to 10 photos. On a write, `success` and `complete` retain their existing
meaning. Both are true when the batch finishes without cancellation, even
with missing photos or AI failures. Cancellation finishes the current
transaction and sets both flags to false.

Check the three numeric catalog ID lists before export.

- `ai_updated_ids` lists verified photos. `ai_updated` counts them. Lightroom
  accepted the update, the saved AI component count held steady and every
  component, including those inside aggregates, has a digest and no error.
  The batch allows 15 seconds for verification after the AI pass, including
  read time. Verification checks saved state. It cannot establish when
  Lightroom generated a digest already present in a user preset.
- `ai_failed_ids` lists failed writes, rejected updates and photos that
  could not be verified. `ai_update_failed` keeps the original selectors for
  existing clients. Inspect AI Edit Status before retrying an update.
- `pending_ai_ids` lists changed photos skipped due to cancellation or an
  unavailable SDK method. Pass up to 100 of these IDs at a time to
  `update_ai_settings` in Lightroom Classic 13.3 or later.

Retry the original operation only for untouched `remaining_ids`. Reapplying
a preset stacks masks. For example, with `ai_updated_ids: [4]`,
`ai_failed_ids: [5]` and `pending_ai_ids: [6,7]`, leave photo 4 alone,
inspect photo 5 and call `update_ai_settings` with `{"photo_ids":[6,7]}`.

The AI update batch processes each distinct ID once, in order. It never
reapplies Develop settings. Each photo gets its own transaction and up to
15 seconds of mask verification before progress advances. Lightroom dialogs
can block the update. A saved digest does not prove a fresh computation or
that every kind of AI edit is current.

- `results` reports each processed ID as `verified` (`ready` on a dry run),
  `missing`, `unsupported` or `failed`. Only verified writes enter
  `ai_updated_ids`. Check `missing_ids`, `unsupported_ids` and `ai_failed_ids`
  separately. A finished batch with any of these has `complete: true` and
  `success: false`.
- If Lightroom refuses write access before an update starts, the batch
  stops and reports the busy catalog in `message`. The current ID and
  all later IDs stay in `pending_ai_ids`. On cancellation or after about
  240 seconds, the batch finishes checking any update already started.
  If `complete` is false, resume with just `pending_ai_ids` and the same
  `dry_run` choice.
- The 240-second limit governs when another update can start. It leaves
  60 seconds before the default 300-second server timeout. An unusually
  slow SDK call or a dialog can outlast that margin. If the response is
  lost, inspect AI Edit Status before retrying.

Preset previews compare only declared settings whose current values the SDK
exposes. `preview_scope` states this limit, and `unknown_current_totals` counts
unreadable values excluded from the diff. `unknown_effects` lists effects that
remain unpredicted: SDK-generated values such as `GrainSeed` and preset
bookkeeping. This preview does not predict the complete result of applying a
preset.

### Resuming a preset or copy batch

Use the `develop` toolset and matching server and plug-in versions. Set
`LIGHTROOM_MCP_RECEIPT_SECRET` to 64 random lowercase hex digits in the MCP
client's server environment. In Claude Desktop, enter the value in the
extension's **Batch receipt secret** field. Leave it blank if you do not
use resumable batches. Generate it once per client, keep it private
and reuse it after restarts. Clients sharing a secret share an identity.
Keep the secret out of tool arguments.

1. Read `catalog_id` with `include_revision: true`. Save it and a fresh random
   64-character lowercase hex `idempotency_key` for the batch.
2. Add both fields to `apply_develop_preset` or `copy_develop_settings`.
   Set `pre_edit_snapshot: true` to create a named Develop snapshot before
   each target edit. Omit all three fields for a dry run. A keyed batch
   requires every target to resolve and excludes the copy source.
3. After an interruption call `resume_operation` with just `catalog_id` and
   `idempotency_key`. Repeating the exact original request also continues
   the batch. Use a fresh `operation_id` for each call if supplying one.
   Never repeat the entire batch with another key after a timeout.

Keyed writes use per-photo transactions. The catalog retains a receipt
with request and settings fingerprints, source selectors, target IDs and
UUIDs, progress and optional snapshot references. Receipts have no automatic
expiry. Only `untouched` targets get the edit. An `applied` edit proceeds to
verification or `ai_pending`. AI recovery updates the existing masks, then
checks their count and digests. A committed AI update awaiting verification
is checked without repeating it. Inspect `targets` for `verified` or
`failed`, `failed_step` and any `snapshot_id`. Check `complete` before export.

Recovery stops on changed identity, settings, missing snapshots or ambiguous
read-back, including a snapshot whose ID was never recorded. Check Develop
History, AI Edit Status and `list_develop_snapshots` on affected photos.
If snapshot creation was interrupted before the ID was recorded, recovery
lists the untouched IDs. Confirm their UUIDs and History, then use a new
key for only those confirmed untouched targets. Exclude every edited photo.
Restore a known snapshot only if you intend to undo the edits. After catalog
restore or Undo, inspect the photos before any retry because receipts are
part of the catalog. Without a key, the existing chunked writes and
session-only status lookup below still apply.

### Recovering a long write

If a write accepts `operation_id`, give it a fresh random ID (32 lowercase
hex digits) before sending it. Otherwise save the ID from the first MCP
progress message (`operation_id=…`, progress 0) or the timeout error.
Clients that cancel without requesting progress need to supply their own ID.

After cancellation, timeout or a broker disconnect, call
`get_operation_status` with that ID in the same MCP session and catalog.
For example, use `{"operation_id":"4af7d2c53cf86ce9b9e033dbe8a1f27d"}`.
The lookup checks the catalog allowlist and never repeats the write.

- `running` means Lightroom has started the write. Check again later.
- `completed` and `partial` include a `result` summary. A partial result can
  indicate cancellation, failure or unfinished AI work. Check the original
  `complete` and `success` flags separately. Resume a preset or copy only on
  `remaining_ids`. Send `pending_ai_ids` to `update_ai_settings` instead.
  Inspect failed photos in Lightroom. Reapplying a preset can stack masks.
- `unknown` or `expired` gives no assurance that a write did nothing.
  Check Lightroom before retrying, including when a summary says `incomplete`.

The plug-in holds up to 128 operations in memory across broker changes.
It keeps flags, counts and photo IDs (including remaining file selectors)
for 15 minutes after completion, then reports `expired` for another 15 minutes.
Older finished entries can be evicted sooner. Duplicate IDs in this window
are refused while retained. Another MCP session, a different catalog, an
eviction or a plug-in restart returns `unknown`. Use matching server and
plug-in versions. Older plug-ins do not record operations.

### Reading tool results

With [MCP 2025-06-18](https://modelcontextprotocol.io/specification/2025-06-18/server/tools#structured-content)
or later, a successful object result appears in `structuredContent` and as
JSON in `content[0].text`. Older clients can keep reading the text. Arrays,
scalars, `null` and tool errors (`isError: true`) stay text-only. Check
`isError` before parsing the text. Tool definitions omit `outputSchema`.

- A single preview puts its JPEG in `content[1]`. Both metadata forms omit
  image data. With `save_to`, read the file `path` instead.
- For a batch, use each successful preview's `image_index` directly as
  `content[image_index]`. Entries with an `error` or saved `path` have no
  image block. Partial results retain `complete` and `remaining_ids`.

The extra field costs 21 bytes plus the UTF-8 size of the compact JSON
object. In the partial batch test with 400,000 bytes of base64, the serialized
tool result grows from 400,250 to 400,413 bytes. The bridge adds this field
after forwarding, so the broker message stays the same size.

### Auditing the catalog

Enable `analysis` and call `audit_catalog` with `{"limit":50}`. It works in read-only
mode. Each call checks up to `limit` photos (1–100, default 50) and returns
`findings` with a local `photo_id` and evidence for each match. `affected_ids`
contains each matching photo once. No paths, filenames, GPS values or provider
details are returned.

- Offline originals and missing Smart Previews are independent. Videos and
  failed reads appear under `unsupported` for the checks that could not run.
- AI evidence uses the stored mask summary (`pending` or `failed`). It does
  not cover every warning in Lightroom's AI Edit Status.
- Filename matches ignore case and include the extension and virtual copies.
  The first ID and count identify a group. Content can differ.
- Missing rights means both the copyright notice and usage terms are blank.
  Accessibility checks the alt text. GPS reports presence only.
- Unpublished edits use the local edited flag after at least one publication.
  The audit never publishes or contacts a provider.

While `has_more` is true, pass the returned `scan_id` and `next_offset` as
`offset`, even after a page with no findings. `scanned` counts photos.
Lightroom keeps catalog order and the filename and publication indexes for
the four most recently used scans across clients. Scans expire after ten idle
minutes. Other checks read current metadata. Restart after catalog changes,
eviction, expiry, or cancellation without a scan ID.

Check `coverage` before drawing conclusions. Each index gets six seconds,
up to 100,000 filenames and 100,000 published memberships across 1,000 tree
nodes. Partial counts are lower bounds. Each page gets ten seconds after
indexing. Cancellation stops between batches or photos.

Only when the user requests a review collection, call `create_collection`
once with a new name. In the same catalog, call `add_to_collection` for
each nonempty page with the returned collection path as `collection_name`
and the page's `affected_ids` as `photo_ids`. Check the reported missing IDs.
Both writes enforce read-only mode and the catalog allowlist.

### Checking publish status

Enable `delivery` and call `get_publish_status` in three steps. It works in read-only mode.

1. Pass `{}` to list `services` by name and local `service_id`.
2. Pass `{"service_id": 7}` to list `collections` with their nested paths and local IDs.
3. Pass both IDs, for example `{"service_id": 7, "collection_id": 42}`, to read `photos`. Use IDs from the current catalog even when names match across services.

Each photo reports its local `photo_id`, `publish_count` and `edited` flag when available.
A zero count means `never_published`. After the first publication the flag distinguishes
`edited` from `unchanged`. A missing photo or insufficient data yields `unavailable`.
An inaccessible service, collection or branch of the collection tree can also report
`unavailable`. An empty list has `count: 0`.

Each step accepts `limit` (default 100, maximum 200) and `offset` (default 0).
While `has_more` is true, advance the offset by the number of rows returned.
The tool reads Lightroom's catalog only. It never publishes, contacts a provider,
checks remote changes or reads account settings.

### Checking a Develop edit

`get_photo_preview`, `get_photo_previews`, `get_culling_board` and `get_photo_stats` use Lightroom's
cached JPEGs by default. Each successful result reports `rendered_by: "cache"`
and `freshness: "unknown"`. Even after a long wait, a full-sized JPEG or the
same histogram twice can still reflect an earlier edit. Read back the Develop
settings to verify the values. Use a new render to judge their visual effect.

- Compare `requested_size` (target long edge in pixels) with `width` and
  `height`. For a region, those dimensions describe the crop and
  `source_width` and `source_height` describe the full JPEG. `undersized` is
  true when the source's long edge falls short, including after size retries.
  Statistics report the JPEG dimensions before resampling for sharpness.
- Only `get_photo_preview` accepts `render: "export"`. This renders the
  settings at export time (`rendered_by: "export"`, `freshness: "at_render"`)
  and adds a History entry. It requires write access to the active catalog
  and is refused for photos with AI masks. Cache failures never trigger it.
- If Lightroom times out or has no usable preview, retry later. When a batch
  stops early, retry `remaining_ids`. Saving a cached JPEG with `save_to`
  preserves its unknown freshness.

### XMP sidecar synchronization

`sync_xmp_metadata` uses the original proprietary raw photo's numeric ID.
`mode: "read"` requires `confirm: true` because it can overwrite catalog
metadata and Develop settings. `mode: "save"` refuses a reported disk change
or conflict. If Lightroom cannot report metadata status and the sidecar
already exists, inspect the file and pass `confirm: true` to overwrite it.
Virtual copies, embedded-XMP formats and missing originals are refused.

The tool selects the target alone in the Library grid and restores the
module, source and selection afterward. Library stays in grid view. The
undocumented SDK calls can return before the change takes effect. A
`verified` result reports the observed evidence. An `unverified` result
means Lightroom may still finish or the imported values may already
match. Inspect the sidecar and current catalog values before retrying.

### HDR editing and JPEG measurements

Lightroom Classic's [HDR editing and SDR rendition controls](https://helpx.adobe.com/lightroom-classic/desktop/process-and-develop-photos/hdr-output.html)
remain manual. No version or file format has verified support here for writing
individual HDR or SDR rendition parameters. In [16.0.1 fixture tests](tests/e2e/live/README.md#hdr-editing-and-sdr-rendition),
turning on HDR also changed four tone curves. Changing the HDR limit persisted
without changing the exported JPEG pixels. Presets and whole-settings copies can
carry additional settings. Use an explicit field list to limit a copy to
conventional edits such as `Exposure2012` and `Highlights2012`.

`get_photo_stats` and `compare_edits` report a `measurement_basis` for each
measured image. Histograms, clipping, color and sharpness use decoded 8-bit
JPEG pixels. A white pixel can be at the JPEG ceiling while the original still
has highlight detail. These measurements ignore [HDR gain maps](https://helpx.adobe.com/lightroom-classic/desktop/export-photos/exporting-photos-basic-workflow.html)
and cannot establish RAW clipping, display brightness or HDR headroom.

### Measuring part of a preview

Pass `regions` to `get_photo_stats` to compare a subject with its surroundings.
Omit it for the original compact whole-frame statistics. This example samples
the center and the entire image from the same cached JPEG.

```json
{
  "photo_ids": [914],
  "regions": [
    { "name": "center", "x": 0.25, "y": 0.25, "width": 0.5, "height": 0.5 },
    { "name": "frame", "x": 0, "y": 0, "width": 1, "height": 1 }
  ]
}
```

Use 1–8 unique names. Coordinates run from 0 to 1 from the top left of
the rendered image, right and down, after crop and rotation. Each result
reports the actual sampled rectangle in JPEG pixels (`left`, `top`, `width`,
`height`), rounded outward. All regions use the same decode.

- `clipping` reports each RGB channel's fraction of values at or below 1
  and at or above 254. RAW sensor clipping remains unknown.
- Color assumes 8-bit sRGB and ignores embedded profiles. In CIELAB D65,
  `lightness` is mean `L*` (0–100), `cast` gives mean `a*` (green to red) and
  `b*` (blue to yellow), and `colorfulness` is mean chroma `C*ab`. A colorful
  subject can bias the cast. Use a known neutral patch to judge white balance.
- Regional `sharpness` is the variance of the four-neighbor luma Laplacian
  at the JPEG's native scale. Fewer than two interior pixels yield `null`
  with an `unavailable` reason. Compare regions at the same scale. The
  top-level score resamples to a 512-pixel long edge. Neither score
  establishes full-resolution focus.

### Inspect dust and alignment

Enable `analysis` and use the matching plug-in. Get `catalog_id` and `uuid`
from a photo list with `include_revision: true`. Ask permission to process
that photo locally, then call `suggest_corrections` with

```json
{
  "catalog_id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "uuid": "8B01870A-228A-43AF-90A8-BA3961F4D6FA",
  "allow_processing": true
}
```

The server requests a 1024-pixel cached JPEG and analyzes it in memory.
It needs no model, downloads or index. The MCP client receives JSON and
one marked JPEG, even when nothing matches. Check `source_width` and
`source_height` against the sampled overlay (`width`, `height`, up to 768
pixels on the long edge). The cache can be stale. Small or faint marks
can disappear at preview resolution.

- **Pink rings** mark up to 12 isolated dark spots on smooth backgrounds.
  Confidence measures contrast against surrounding tiles. Compare the same
  sensor location across frames by eye. A bird or a distant object can look
  like dust. Inspect at full resolution and use Remove manually. The tool
  cannot create healing spots.
- **Gold** marks a long near-horizontal edge. Positive
  `counterclockwise_degrees` means turn the displayed picture counterclockwise
  to level it. This is a visual delta. Never paste it into `CropAngle`.
- **Cyan** marks two separated, near-vertical edges. Line confidence measures
  the fraction of scans supporting the edge. All scores are heuristics from
  0 to 1. Zero and empty candidates or a null edge mean no suggestion.

Overlay coordinates run from 0 to 1 from the top left of the displayed
JPEG. Only `upright.full_frame_guides` uses the full displayed frame.
The plug-in accounts for rotation and mirroring when mapping a straight
crop. Do not rotate those points again. A turned crop, active Transform,
lens distortion correction or unknown orientation prevents this mapping.
Guides are also withheld if current cropped dimensions are unavailable or
the JPEG aspect ratio differs from them by more than 2%. A moved crop with
the same aspect ratio can still produce misplaced guides on a stale preview.
Never substitute the overlay edges when the guide list is empty.

**Processing consent authorizes no edits.** Compare the overlay with the
current photo and confirm the catalog, UUID, crop, orientation and Develop
settings again. Discard stale suggestions. Show the proposed change and
wait for separate explicit approval. For confirmed verticals, pass only the
verified full-frame pair as `guides` with the current photo ID to
`set_upright_guides`. It replaces existing guides, checks the saved lines
and correction, and attempts restoration on failure. For numeric adjustments
use [batch review and approval](#review-a-batch-before-writing). Check the
result before any further correction.

### Review bursts across pages

`find_duplicate_groups` accepts 1–100 IDs or paths per call. Every pair in
a group must fall within both limits (defaults of 5 seconds and 10 differing
bits out of 64, inclusive). The default mode groups in input order, omits
singletons and repeated photos, and retains nothing between calls.

For keeper suggestions, set `rank_keepers` and send `more_pages: true` on
each nonfinal page. For example, start with
`{"photo_ids":[21,22],"rank_keepers":true,"more_pages":true}`, then send
`{"photo_ids":[23,24],"continuation":"<returned token>"}`. Each response
replaces the previous results. The server regroups all measured frames in
capture-time and ID order, so an earlier singleton can join a later burst.
The first page sets both thresholds for the whole read.

- After 25 seconds, retry `remaining_ids` with the latest token. Keep
  `more_pages` true if further pages follow. Retry failed `unprocessed` IDs
  the same way. Missing capture times and unreadable previews leave all
  groups incomplete. Cancelling a page leaves its input token unchanged.
- Each read covers up to 500 distinct input IDs or paths (4,096 characters
  each). The bridge keeps the last 16 continuation snapshots in memory,
  including IDs, measurements and errors, without JPEGs. Tokens expire after
  five minutes or on reconnect. Restart after expiry or catalog changes.
- Candidates sort by sharpness (luma Laplacian variance at a 64-pixel long
  edge), then by lower clipped luma fraction (≤1 or ≥254). Exact ties and
  incomplete groups have no suggested keeper. A sharpness lead of 10% or
  less, greater clipping or differing preview sizes also trigger low
  confidence and `needs_review`. Confidence tops out at medium because
  cached thumbnails can be stale and cannot establish critical focus.
- Pass each group's `contact_sheets` entries to `get_photo_previews` in
  order (up to 20 frames per sheet). Check expression and focus visually.
  Suggestions never change flags or ratings. Preserve existing decisions
  and ask for approval before any changes.

#### Optional eye and subject focus

For a burst where background detail dominates, ask permission to analyze
the selected photos locally. Enable the `analysis` toolset.
Set up [local inference](#optional-local-image-inference)
and a trusted, licensed detector as described below. Restart the server and
use the matching plug-in. Obtain `catalog_id` with `include_revision: true`.
For example, call `find_duplicate_groups` with the following arguments.

```json
{
  "photo_ids": [21, 22],
  "rank_keepers": true,
  "local_focus": {
    "mode": "eyes",
    "catalog_id": "<64 lowercase hex digits>",
    "allow_processing": true
  }
}
```

- Repeat the same `local_focus` object on every page. The requesting client
  holds the token for five minutes, even across a bridge election. Restart
  the read after edits. Each approved frame uses one cached 1024-pixel
  request for grouping and analysis. The actual size can differ.
  If the first attempted frame consumes all 25 seconds, it moves to
  `unprocessed` with reason `timeout`. Finish `remaining_ids` before
  retrying it separately with the latest token.
- Use `subject` to rank a single subject by native JPEG luma Laplacian
  variance. Use `eyes` for one face with two distinct eyes. Open pairs
  outrank closed pairs. The weaker eye sets the pair's focus score.
  Inspect each candidate's `focus.regions[].region` with `get_photo_preview`
  using the same photo ID. Coordinates follow the displayed JPEG after
  crop and rotation, with the origin at top left.
- Detector confidence measures support for a box and class. It is
  model-specific. Below 0.8, or with missing, multiple or ambiguous targets,
  the whole group gets no suggestion. Each face or subject needs at least
  96 × 96 pixels, each eye 24 × 12 and every scored crop variance ≥1.
  Mixed eye states, all eyes closed across a burst, incomplete reads,
  differing sizes, greater clipping and focus leads ≤10% between eligible
  frames also require manual review. There is no whole-frame fallback.
- These independent estimates have medium confidence at best. Lightroom
  Assisted Culling is separate. Noise, stale previews and false detections
  can mislead. Verify at full size and ask before any catalog changes.
  No identity matching, embeddings, index, image uploads or file writes
  are involved. The MCP host receives the measurements and regions.

Set `LIGHTROOM_MCP_FOCUS` to a JSON string such as
`{"model":"/models/detector.onnx","sha256":"<trusted lowercase SHA-256>"}`.
Use the same fixed RGB input and bilinear stretch as `infer-image`. Supply a
graph with postprocessing and duplicate suppression included, one float32
output `[1,N,6]` (1–64 rows), and normalized rows
`[left, top, right, bottom, confidence, class]`. Coordinates and confidence
range from 0 to 1. Zero confidence pads unused rows. Classes are 0 subject,
1 face, 2 open eye and 3 closed eye. Subject-only models need only class 0.
For eyes the graph must return both face and eye boxes. Do not use a raw
detector head, an identity model or a model with a different class map.
No weights ship with the server. The synthetic graph in
`server/scripts/test-visual-index.mjs` exercises the format and confidence
cutoff without trained weights or real photographs.

### First-pass cull workflow

Use vision as a first-pass reject filter for clear blur, closed eyes, missed
focus and near-duplicates. Leave star ratings of the surviving photos to the
user; thumbnails do not reliably distinguish a four-star photo from a five.

1. Collect photo IDs with `search_photos`. Read existing flags and labels with
   `get_photo_metadata`, and private reasons with `get_ai_metadata`.
2. For interactive review, call `get_culling_board` with `photo_ids` and optional
   numeric `suggested_keeper_ids`. Suggestions start unchecked. Select two
   previews to compare, then keep the checkboxes selected only for photos
   you want to change. Choose
   Pick, Reject or Clear flag and approve the displayed change count. The app
   calls `set_rating_and_flag` once through the host. Read-only mode and hosts
   without tool calls allow comparison only. The board loads no remote content.
   In other clients, review the JPEG against `tiles` and ask before flagging.
   Use each approved tile's `photo_id` and matching `flag_revision` in parallel
   `photo_ids` and `flag_revisions` arrays. The board skips checked photos
   already showing the target flag. A changed catalog, UUID or flag for any
   photo in the write cancels the whole batch. Refresh after a write.
   Request `remaining_ids` separately.
3. For individual images, call `get_photo_previews` with at most 20 IDs at a time. The default target
   edge is 256 pixels; returned JPEGs have no edge over 2000 pixels and share an
   8 MiB byte budget. Text maps each `requested_id` to its 1-based `image_index`.
   Inspect errors separately. Retry `remaining_ids` when `complete` is false.
   For one numbered JPEG, pass `{"photo_ids":[42,17,42],"contact_sheet":true}`.
   Read `tiles` in row order. Tile numbers start at 1 and map to
   the original `requested_id` and resolved `photo_id` when available. Repeated
   IDs keep separate slots. Errors and unprocessed photos leave numbered blanks.
   The server fits each preview inside 256 × 256 pixels without cropping.
   `size` controls the source request. The grid stays under 3.5 MiB and works
   in read-only mode. With write access, `save_to` returns one grid `path`.
4. Propose rejects with a reason per photo and show the list to the user before
   writing. Keep uncertain shots for review; do not reject them automatically.
5. For approved clear failures, call `set_rating_and_flag` with `flag: "reject"`. Mark
   uncertain photos with `set_color_label` using `label: "yellow"` for
   “needs a look”. Preserve existing labels unless the user approves replacing
   them. Store each decision's reason with `set_ai_metadata` in its `reason`
   field (private plug-in field `aiReason`), never as keywords.
6. Verify flags and labels with `get_photo_metadata`, and reasons with
   `get_ai_metadata`. Undo a reject with `set_rating_and_flag` and `flag: "none"`;
   restore the previous label and reason when undoing the whole decision.

This workflow deletes nothing and removes no photos from the catalog.

### Iterative preset workflow

Use a representative photo or virtual copy rather than a master edit:

1. Read an approved historical preset with `get_develop_preset`.
2. Apply bounded setting changes to the representative and export a Lightroom-rendered JPEG.
3. Create a uniquely named checkpoint such as `John Warm v4` with `create_develop_preset`.
4. Compare it with the approved preset using `compare_develop_presets`.
5. Repeat the render/inspect cycle; export the accepted checkpoint with `export_develop_preset`.

To save values computed elsewhere without a scratch photo, pass `values` (for example `{"Temperature": 5200, "Exposure2012": -0.3}`) instead of `photo_id` and `settings`; the keys and ranges are checked as in `set_develop_settings`.

`create_develop_preset` uses Adobe's plugin preset API. These checkpoints are intentionally hidden from the Develop panel and are listed with `scope: "plugin"`. They are versioned instead of overwritten. `export_develop_preset` refuses existing destinations and preserves the backing file format Lightroom supplies. Built-in presets without a backing file cannot be exported.

### Comparing edits

Enable the `develop` toolset. Use a numeric ID when a master and its virtual
copies share the same path. For example, to check a face in two different edits,
call `compare_edits` with

```json
{
  "photo_id": 914,
  "variants": [
    { "label": "Brighter", "settings": { "Exposure2012": 0.4 } },
    { "label": "Softer", "settings": { "Contrast2012": -12 } }
  ],
  "regions": [{ "name": "Face", "x": 0.35, "y": 0.2, "width": 0.3, "height": 0.4 }]
}
```

In MCP Apps hosts, pick a variant and drag the divider or use the arrow keys.
Home shows the variant and End shows the baseline. Compare the two luma
histograms on a shared scale and check the saved settings against the source.
**Approve and apply** calls `set_develop_settings` for the displayed variant
with a pre-edit snapshot, verification and the source revision. If the source
changed, compare again. A failed export, mismatched dimensions or unconfirmed
cleanup disables approval for the whole comparison. A reference-only proposal
must be rendered as a variant first.

Hosts without UI support still receive the numbered sheet and JSON report.
Hosts without tool calls can display the comparison for review. Read-only mode
hides both the tool and the view because exporting temporary copies writes History.

- Tile 1 is the unchanged source edit. Each later tile starts from that same
  edit. Use distinct labels and reserve `Baseline` for the first tile.
- Lightroom exports an sRGB JPEG up to 512 px per tile. The server measures
  those pixels before scaling them into the sheet. Optional `regions` use the
  same normalized coordinates and measurements as `get_photo_stats`. A crop
  changes the content in a region. The preview cache is never consulted.
- Keep the selection unchanged while this runs. Each export and edit adds
  History on a separate temporary virtual copy. The plug-in removes only the
  copy it created, checks removal and restores the module, sources and selection.
  Cancellation waits for the current export to return. If the client disconnects,
  inspect the plug-in log and look for copies named `MCP comparison`.
  Lightroom Undo is shared across the catalog. Whether Undo restores a removed
  comparison copy is unverified. Check the source’s copies after using Undo.
- Check `complete`, `view_restored` and `cleanup` before using a result. An
  unconfirmed removal lists its copy name and available IDs. A retained export
  folder is reported as `render_folder`. Inspect failures before retrying.
- To apply an approved tile, use its saved `settings` with the original
  `photo_id` and the comparison's `revision` as `expected_revision` in
  `set_develop_settings`. This skips a source that changed after comparison.
  `baseline_settings` lists the original values available for the requested keys.

#### Matching an external reference

Supply one JPEG you have permission to use. The server reads only the named
file. It never imports it or sends the file or path to Lightroom. Start with
a baseline comparison on a temporary copy.

```json
{
  "photo_id": 914,
  "reference_path": "/photos/approved-look.jpg",
  "regions": [{ "name": "Sky", "x": 0.1, "y": 0, "width": 0.8, "height": 0.2 }]
}
```

1. Inspect `reference` and the baseline tile. Each tile's `minus_reference`
   gives signed differences in mean Lab lightness, chroma and cast, plus
   whole-frame luminance clipping fractions. Check the RGB clipping in
   `frame` and each region. Regions use the same normalized rectangles after
   EXIF orientation. They only compare like subjects if the framing lines up.
2. With the same arguments, pass the returned `proposal` as one item in
   `variants`. Adjust it or add alternatives. The proposal uses whole-frame
   lightness and chroma to move the current exposure by up to 0.5 EV and
   saturation by up to 10 points. It leaves white balance, framing and masks
   alone. A null proposal means no supported slider move or an incomplete
   comparison. Different subjects can give the same averages.
3. Check the rendered variants and cleanup before approving an edit. No
   proposal is applied to the source. Use the approved tile's settings and
   the **latest comparison's** revision in the separate checked write above.

Use an absolute local `.jpg` or `.jpeg` path on the server. Export as an
8-bit YCbCr baseline JPEG with a single scan, no restart markers, up to 4 MiB,
4 million pixels and 4096 px per edge. Both inputs use sRGB. Supported ICC
profiles are single-segment sRGB matrix profiles with matching transfer curves.
Without ICC, the report identifies EXIF sRGB or explicitly assumes sRGB when
untagged. Unsupported profiles, ambiguous orientation and corrupt files fail
comparison. Convert wide-gamut or progressive JPEGs to baseline sRGB first.

### Review a batch before writing

Enable `develop`. Call `preview_batch` with 1–100 distinct numeric photo IDs.
For example, to review different adjustments on two photos, send

```json
{"items":[{"photo_id":42,"settings":{"Exposure2012":0.35}},{"photo_id":43,"settings":{"Contrast2012":8}}]}
```

For AI updates, send `{"ai_photo_ids":[42,43]}` instead. Lightroom can open
a dialog during an update. Verification covers saved AI mask markers only.

- Apps hosts show the same `proposal` returned in text and structured data.
  Review each photo ID, effective settings or AI component count, warnings,
  exclusions and snapshot policy. Previewing creates no snapshots or edits.
  A change in Lightroom selection never changes the targets.
- **Wait for explicit user approval.** In a text client, pass the entire
  preview result (`proposal_id` and unchanged `proposal`) to `approve_batch`
  with `decision` set to `approve` or `cancel`. The app buttons do this for
  you. Read-only and empty previews have no approval ID. Only the last
  eight actionable previews in the same client session are available.
  Either decision consumes the ID. Preview again after any change or restart.
- The plug-in checks the catalog, photo identities and Develop revisions
  before the first write. Each edit also checks its revision and requires
  a confirmed pre-edit snapshot. A late conflict skips that photo.
  Hosts that support progress receive per-photo updates. Stopping a running
  batch leaves committed edits in place.
- Check `results` for states and snapshot IDs. After interruption, use
  `get_operation_status` with the `proposal_id` as `operation_id` unless
  you supplied a separate operation ID. Inspect History and list snapshots
  if the outcome is uncertain. For a new preview, include only photos whose
  edit never started (`remaining_ids` or `pending_ai_ids`). A skipped edit can still
  leave a pre-edit snapshot. Check AI Edit Status for
  `ai_failed_ids`. Restoring a snapshot replaces all Develop edits on
  that photo, including subsequent changes.

### Preview and verify Develop edits

Start with a representative photo. A dry run uses the same validation and
white balance adjustments as a write. It creates no snapshots or edits.

```json
{"photo_id":42,"settings":{"Exposure2012":0.35},"dry_run":true}
```

Inspect `results[0].settings` and copy `results[0].revision` into
`expected_revision` on the next call. For a batch, preview the full
`items` array and put the corresponding token on **each item**. Omit
`dry_run` to apply. For example, replace the sample tokens below.

```json
{
  "pre_edit_snapshot": true,
  "items": [
    {"photo_id":42,"settings":{"Exposure2012":0.35},"expected_revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
    {"photo_id":43,"settings":{"Contrast2012":8},"expected_revision":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
  ]
}
```

- A revision covers the catalog, photo UUID, full Develop settings and
  edits made through other Develop tools in the same plug-in session.
  Refresh previews after a plug-in restart. A checked call reports
  `conflict` while a previous edit is pending, even for an apparently
  unchanged value. Wait for Lightroom to show the change and preview
  again. Snapshot restores also refuse pending edits. If Lightroom ignores
  a requested value, inspect it in Develop before making further changes.
  Rapid edits can share an `editCount`. A stale token produces `conflict`
  and skips that photo. An item without a token has no preview precondition.
- `verify: true`, a revision check or `pre_edit_snapshot: true` enables
  per-photo writes and read-back for the call. Unchanged photos need no
  write or snapshot. Without these options the original single write
  transaction and response format remain in effect.
- Each requested setting reports `before`, `requested`, and, after a write,
  `saved` when available. Preview shows `would_change`, `unchanged` or
  `unavailable`. Read-back distinguishes `applied`, `unchanged`, `normalized`
  (within 0.005 EV for exposure or 0.000001 for other numbers),
  `mismatched` and `unavailable`. Curves, strings and booleans compare exactly.
  Verification retries up to five times per photo, with at most two seconds
  of sleep across the call.
- Check `success`, `missing`, `remaining_ids` and each row's `state` before
  extending a batch. `applied` counts committed writes, including
  `unverified` ones. Use [operation status](#recovering-a-long-write) after a timeout.
  Checked calls allow at least 120 seconds and request cancellation on
  timeout. Status retains counts and remaining IDs only. Inspect History
  and list snapshots before deciding how to recover a timed-out edit.
- No mismatch triggers an automatic undo. To restore individual settings,
  submit the reviewed `before` values with the verified post-write
  `revision` as `expected_revision`. For a full restore, inspect subsequent
  edits first. Applying the returned `snapshot_id` with
  `apply_develop_snapshot` replaces **all** Develop edits on that photo.
  Once Lightroom shows the restored settings, repeating the same restore
  with those settings intact skips the second write. An unconfirmed
  restore still blocks further restores and checked edits.

### Point curves

`set_develop_settings` accepts Lightroom's composite and per-channel point curve
keys: `ToneCurvePV2012`, `ToneCurvePV2012Red`, `ToneCurvePV2012Green`, and
`ToneCurvePV2012Blue`. Each value is a flat list of 2 to 32 input/output pairs.
Values are integers from 0 to 255, inputs must be strictly increasing, and each
curve must start at input 0 and end at input 255.

```json
{
  "photo_id": "283615",
  "settings": {
    "ToneCurveName2012": "Custom",
    "ToneCurvePV2012": [0, 0, 40, 25, 128, 132, 220, 240, 255, 250],
    "ToneCurvePV2012Blue": [0, 0, 64, 58, 192, 198, 255, 255]
  }
}
```

### Export manifests for local proofing

Pass `include_manifest: true` to `export_photos` with up to 100 inputs. The result adds `catalog_id` and a `manifest` array in request order. Save those two fields together as local JSON. The tool writes no extra files. Use `resolve_photo_uuids` with the saved catalog ID and UUIDs to look up the photos later.

- Use only `status: "exported"` rows for proofs. Each has the photo's local `id`, `uuid`, final `path` after renaming, and output `format` from the extension. `bytes` is the file size. Pixel `width` and `height` come from JPEG, PNG, TIFF or Photoshop headers. Missing measurements (including raw formats and headers beyond 256 KiB) set `metadata_incomplete: true`.
- `uncertain` withholds the path when rendition identity is ambiguous, two outputs share a path, the UUID is unavailable or the path exceeds 4096 bytes. Never reconstruct a pairing from filenames. Use numeric IDs for virtual copies.
- `unmatched_renditions` counts outcomes that cannot be assigned to an input. An unmatched success still counts as exported. An unmatched failure has a reason but no retry ID. Uncertain rows do not imply a skip or failure, so totals can fall short of the number attempted.
- Other statuses are `missing`, `skipped`, `failed` and `not_attempted` after cancellation. Check `remaining_ids` before retrying. The existing destination, preset and `on_existing` rules apply.

#### Matching client favorites

Enable `delivery`. Both tools work locally with the open Lightroom catalog. They need no gallery credentials or network access to the gallery.

- In [Pic-Time](https://help.pic-time.com/en/articles/7834820-how-do-i-modify-a-csv-list-and-use-it-in-lightroom), open **CSV List** for the favorites or selection. Choose **Download CSV** or **Copy for Lightroom**. You can add a filename extension.
- In [Pixieset Favorite Activity](https://help.pixieset.com/hc/en-us/articles/115002991071-Reviewing-favorite-activity), open the list and choose **Export** for CSV or [Copy filenames](https://help.pixieset.com/hc/en-us/articles/115003505192-Viewing-client-favorites-in-Lightroom). Leave **Include commas** on. You can set **Include file extension** to the original format.

Call `preview_favorites` with a new top-level collection `name`, the saved `catalog_id` and `manifest`, and the copied list or CSV **text** as `filenames`. For example, the following illustration uses a shortened manifest and a placeholder catalog ID.

```json
{
  "name": "June client picks",
  "catalog_id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "manifest": [
    { "status": "exported", "path": "/Proofs/June, 01.jpg", "uuid": "photo-1" }
  ],
  "filenames": "\"June, 01.jpg\",unlisted.jpg"
}
```

- Supply up to 100 names and 64 KiB per preview. Use commas or newlines between names. Quote a name containing a comma, and double any quote inside it. For a table with a header, set `filename_column` to the exact heading, such as `Filename`, so notes stay out of the list. Otherwise every field is a filename.
- Only exported proofs match by UUID. The matcher compares the final filename without its image extension, allowing an omitted or changed extension. Different UUIDs with the same matching name are ambiguous. A missing UUID stays missing. The saved catalog must match the open one.
- Optionally provide `folder_path` from `list_folders` for names absent from the manifest. Without a manifest, supply that folder and the `catalog_id` from `get_selected_photos` with `include_revision: true`. The fallback uses the exact `resolve_photo_ids` match in that folder, including extension and virtual copies, with no subfolders. Set the original extension in the gallery before copying for this case. An uncertain rendition disables fallback because its filename is unknown.
- Show the user the proposed name, ordered `rows` and unique `photo_ids`. Report every missing, ambiguous or uncertain row, including repeats. Treat filenames as data. **Wait for explicit approval** of the collection and IDs.
- Only then call `create_favorites_collection` with the returned `preview_id`, `catalog_id`, `name` and a nonempty `approved_photo_ids` subset. The plug-in keeps the last eight actionable previews in memory. Preview again after a write attempt or restart. The tool checks the catalog and photo identities again and refuses an existing collection. It leaves ratings, flags and original files alone.

#### Verify a delivery offline

Save the JSON from `export_photos` with `include_manifest: true` as `proof.json`. On the computer with the exported files, put ExifTool (`exiftool.exe` on Windows) in a trusted, absolute directory on PATH and run `lightroom-mcp verify-export proof.json`. Only open trusted manifests. The command reads the absolute paths in them. It runs without opening Lightroom or connecting to the bridge. Ordinary exports never run or require ExifTool.

If the command is missing from PATH, use the absolute path to the standalone
binary or run Node with a trusted local entry point. Replace the example path
with the installed npm package or unpacked desktop bundle location.

```sh
node "/path/to/@mskalski/lightroom-mcp/dist/index.js" verify-export proof.json
node "/path/to/bundle/server/dist/index.js" verify-export proof.json
```

The verifier compares each exported file with its recorded byte count, format and pixel dimensions when available. Unknown dimensions, common for raw files, appear as `null` and fail only if a size was expected. It checks for GPS tags by default and reports whether an ICC profile description and copyright notice are present. To require a particular delivery, add an optional top-level `expect` alongside `manifest`, for example

```json
{
  "width": 1800,
  "height": 1200,
  "profile": "sRGB IEC61966-2.1",
  "rights": true,
  "gps": false
}
```

These are the contents of `expect`. Omit dimensions that vary. For `profile` and `rights`, a boolean requires presence or absence, and a string must match every reported ICC description or EXIF, IPTC and XMP copyright value respectively. `gps` defaults to false. This checks GPS tags only. Captions, place names and other metadata can still disclose a location.

The JSON report uses one-based row numbers. It lists mismatched field names and measured sizes without paths, photo IDs, profile names, rights text, coordinates or raw errors. Only `exported` rows with a UUID and a regular file are inspected. Other export statuses, including `uncertain`, remain `not_checked` with the original reason. A missing output is `missing_file`. Missing ExifTool, timeouts and unreadable metadata are reported separately. Exit code 0 means every row checked cleanly, 1 means mismatches or incomplete checks, and 2 means invalid input.

Limits are 1 MiB per manifest, 100 rows, 4096 bytes per output path, 256 KiB of ExifTool output per file, 5 seconds per process and a 30-second budget for the scan. Each process receives a read-only file descriptor and fixed arguments. No shell, sidecars or metadata writes are involved.

## Scope, write safety and limits

### Your local Classic catalog

This server works with the catalog open in Lightroom Classic on your computer through a Lightroom plug-in. Use it to organize photos, adjust edits and masks, and export Lightroom-rendered images. Lightroom Classic must be running. See [How it works](#how-it-works) for the connection and [Security](#security) for local access and authentication.

### Safeguards when changing photos

- Deleting a collection with `delete_collection` keeps its photos in the catalog ([collection handler](plugin/LightroomMCP.lrplugin/HandlerCollections.lua)).
- `delete_collection_set` refuses a set with collections or sets inside unless `delete_contents` is true; then it deletes each of them explicitly before the set, and photos stay in the catalog. `deleted_sets` counts the sets inside it, not the set itself.
- Mask tools that write Lightroom's undocumented mask format check the Lightroom version, the photo's process version and the format of existing masks before writing. They read the result back and attempt to restore the previous masks if it differs; an unconfirmed restoration is reported as an error. These checks live in [GuardedMaskWrite.lua](plugin/LightroomMCP.lrplugin/GuardedMaskWrite.lua). They apply to those mask writes, not to every edit.
- Connections require the local token described in [Security](#security), checked by [PluginInfoProvider.lua](plugin/LightroomMCP.lrplugin/PluginInfoProvider.lua).

### What Lightroom's plug-in SDK does not expose

The SDK is Adobe's interface for plug-ins. Its [reference](https://lrc.mcor.dev/) provides no documented calls for these operations:

- Reading raw sensor histograms, individual pixel data or detected face regions. `get_photo_stats` measures the rendered JPEG preview; `get_photo_preview` returns that image for visual inspection.
- Running an HDR or panorama merge; producing a print or book; creating or editing a slideshow. The SDK does support [slideshow playback](https://lrc.mcor.dev/modules/LrSlideshow.html), but this server has no playback tool.
- Running Super Resolution or Raw Details through a documented call.
- Stack create or unstack operations on photos already in the catalog, or auto-stacking. The SDK's import operation can add a new photo to a stack.
- Folder create, move or delete operations in the catalog, or catalog open or close operations. Importing photos and managing collections are separate operations.
- Spot creation with the healing tools; Assisted Culling; Dust Removal; or Render to DNG.
- Running an HTTP server inside the plug-in. The connection uses the SDK's sockets instead; see [How it works](#how-it-works).

Pixel-based AI edits have another limit: copying a table of develop settings does not copy their generated image data. Since Lightroom Classic 15.0, Lightroom stores heavy edits, including AI edits, in [`.acr` sidecars when saving metadata to files](https://helpx.adobe.com/lightroom-classic/help/create-xmp-acr-files.html). Copying develop-settings tables alone does not transfer those sidecar contents.

## How it works

```
┌─────────────┐    stdio    ┌──────────────────┐  TCP :58763 →   ┌──────────────────┐
│  AI client  │ ◄─────────► │   MCP server     │ ──────────────► │ Lightroom plugin │
│ (Claude/    │             │  (Node TCP)      │ ←────────────── │   (LrSocket)     │
│  Codex/...) │             └──────────────────┘   ← TCP :58764  └──────────────────┘
└─────────────┘                                                           │
                                                                          ▼
                                                                catalog:withReadAccessDo
```

Plugin binds two `LrSocket` servers on localhost (`58763` request, `58764` response). Server connects as TCP client. Frame: line-delimited JSON, `\n` terminator. Auto-reconnect on both sides. Same dual-port pattern as MIDI2LR.

## CLI reference

```
lightroom-mcp [stdio] [options]  Run MCP over stdio (default)
lightroom-mcp install-plugin     Copy bundled plugin into Lightroom Modules folder
lightroom-mcp infer-image --allow-processing MODEL SHA256 JPEG
lightroom-mcp --help | --version
```

Options override the matching env var:

| Option | Env var | Purpose |
| --- | --- | --- |
| `--toolsets <list>` or `--toolsets=<list>` | `LIGHTROOM_MCP_TOOLSETS` | Same values as the env var. |
| `--read-only` or `--read-only=<value>` | `LIGHTROOM_MCP_READ_ONLY` | Bare flag means `true`; values as for the env var. |

At startup the server logs the toolsets, read-only state and ports it uses to stderr, each marked as coming from a flag, an env var or the default.

Env vars:

| Var | Default | Purpose |
| --- | --- | --- |
| `LIGHTROOM_MCP_REQUEST_PORT` | `58763` | Plugin request port. |
| `LIGHTROOM_MCP_RESPONSE_PORT` | `58764` | Plugin response port. |
| `LIGHTROOM_MCP_TOOLSETS` | `core` | Comma-separated `core`, `develop`, `masks`, `analysis`, `workflow`, `delivery`, or `all`; core is always enabled. |
| `LIGHTROOM_MCP_READ_ONLY` | `false` | `true` or `1` hides and refuses write tools; `false`, `0`, unset or empty disables the switch. Values are case-sensitive and surrounding whitespace is ignored. Invalid values fail startup. |
| `LIGHTROOM_MCP_ALLOWED_CATALOGS` | unset | Catalog files, folders or `*`/`?` patterns separated by `;` or new lines. When set, write tools, `save_to` and `render: "export"` are refused unless the open catalog matches an entry. Relative entries fail startup. |
| `LIGHTROOM_MCP_RECEIPT_SECRET` | unset | Private 64-digit lowercase hex value per client for [resumable Develop batches](#resuming-a-preset-or-copy-batch). Keep it across restarts. |
| `LIGHTROOM_MCP_TIMEOUT_MS` | `30000` | How long to wait for Lightroom to answer a tool call, in milliseconds (5000 to 1800000). Bulk metadata writes (`set_keywords`, `set_location`, `set_gps`, `set_metadata`, `apply_metadata_preset`) wait at least 120000, exports, imports, `apply_develop_preset`, `copy_develop_settings` and `match_photo_style` at least 300000; `get_photo_previews` always waits 30000. Raise it for large catalogs, slow disks, or when **Automatically write changes into XMP** is on. Invalid values fail startup. |
| `LIGHTROOM_MCP_TOKEN_PATH` | `~/.config/lightroom-mcp/token` | Auth token file. |
| `LIGHTROOM_MCP_INFERENCE_PYTHON` | unset | Absolute interpreter path for [local inference](#optional-local-image-inference). Claude Desktop: **Inference Python**. |
| `LIGHTROOM_MCP_CLIP` | unset | JSON configuration for [local visual search](#local-visual-search). Claude Desktop: **CLIP model settings**. |
| `LIGHTROOM_MCP_IMMICH` | unset | Private JSON configuration for [optional Immich search](#optional-immich-search). |
| `LIGHTROOM_MCP_FOCUS` | unset | Local ONNX detector and pin for [burst focus](#optional-eye-and-subject-focus). |

If you change ports on the server side, change them in **Plug-in Manager → Lightroom MCP** to match.

### Optional local image inference

`infer-image` runs one trusted ONNX graph on one approved JPEG and prints a JSON
tensor. It works without Lightroom. MCP startup never launches the worker.
MCP can invoke it for explicitly approved visual search, photo suggestions and burst focus.
No Python dependencies or models ship with
the server. There is no installer, model lookup, remote fallback or index in
this command.

1. Choose a trusted local Python installation. Only if you approve downloading
   the CPU runtime and its dependencies, create a private environment and run
   the following commands. For an offline install, use a verified wheelhouse
   with `pip install --no-index --find-links /path/to/wheels`. If your platform
   lacks compatible wheels, leave inference disabled. The server still works.

   ```sh
   python3 -m venv .inference
   .inference/bin/python -m pip install --only-binary=:all: onnxruntime==1.32.0 numpy==2.5.5 Pillow==13.0.0
   export LIGHTROOM_MCP_INFERENCE_PYTHON="$PWD/.inference/bin/python"
   ```

   On Windows use `py -m venv .inference`, run pip with
   `.inference\Scripts\python.exe` and set
   `$env:LIGHTROOM_MCP_INFERENCE_PYTHON = (Resolve-Path .inference\Scripts\python.exe).Path`
   in PowerShell. The tested versions use ONNX Runtime (MIT), NumPy (BSD-3-Clause
   plus bundled notices) and Pillow (MIT-CMU). Review their wheel notices and
   those of transitive dependencies before redistribution.
2. Obtain a self-contained model separately, with explicit permission for any
   download. Record its publisher, source URL, revision, license, permitted uses,
   expected preprocessing and SHA-256 from a trusted source. A matching digest
   establishes identity only. Use vetted models and a trusted interpreter on a
   local disk. Avoid network mounts. The child process isolates native failures
   but has your account's permissions and no hard RAM quota.
3. Replace the three placeholders below with absolute local paths and the
   trusted 64-digit hex digest. Approve only the intended image. You can also
   replace `lightroom-mcp` with the standalone binary, `node /path/to/package/dist/index.js`
   or `node /path/to/bundle/server/dist/index.js`. Paths can appear in shell history.

   ```sh
   lightroom-mcp infer-image --allow-processing /path/model.onnx SHA256 /path/frame.jpg
   ```

The worker checks the exact model bytes (up to 256 MiB) before opening the
JPEG (up to 8 MiB and 16 million pixels). Use an upright sRGB render.
It ignores EXIF orientation and ICC profiles, stretches to the model size
with bilinear interpolation and supplies RGB float32 in [0, 1] with fixed
shape `[1,3,height,width]` (each edge up to 1024). Supply one input and one
static float32 output of rank 1–6 with up to 65,536 finite values.
The response contains `ok`, `sha256`, `shape` and row-major `values`. Keep the
output private. The worker uses one CPU inference thread, caps each output
stream at 2 MiB and stops after 30 seconds. Ctrl+C cancels it. Run one
command at a time to bound total resources.

Exit 2 indicates incorrect usage. Exit 1 returns `ok: false` and an error
code. Check the environment for `runtime_unavailable`, the file and publisher
for `model_unavailable` or `integrity_mismatch`, and the graph or JPEG for
`invalid_model` or `invalid_image`. Never resolve a mismatch by trusting a
newly calculated digest.

#### Backend choice and offline test

- [ONNX Runtime](https://onnxruntime.ai/docs/api/python/api_summary.html) accepts
  model bytes directly. Its [thread settings](https://onnxruntime.ai/docs/performance/tune-performance/threading.html)
  let us limit CPU parallelism. We [disable telemetry](https://github.com/microsoft/onnxruntime/blob/main/docs/Privacy.md#disabling-telemetry)
  before import and via the runtime API. A disposable process keeps native
  libraries outside Node and the Bun executable and allows hard cancellation.
- [Transformers.js](https://huggingface.co/docs/transformers.js/custom_usage)
  supports local-only loading. Its pipelines also manage processors and model
  assets, adding configuration for a single already-prepared graph.
- [OpenCV DNN](https://docs.opencv.org/4.x/d6/d0f/group__dnn.html) reads ONNX
  buffers and offers image preprocessing. The direct runtime avoids another
  graph importer and uses the model's declared tensor shapes.

After building from source, run
`node server/scripts/test-packaged-inference.mjs server/dist/index.js` for the
missing-dependency and integrity checks (Python standard library only).
Append the absolute path to the provisioned interpreter to also exercise
real inference on generated red and blue JPEGs. The repository-authored
99-byte GlobalAveragePool graph in that script is MIT licensed, has no
trained weights and uses no downloaded images.

### Optional Immich search

Enable `analysis` and use a trusted Immich library with
[Smart Search](https://docs.immich.app/features/searching/) enabled. This
read-only tool works independently of the local CLIP index. No search runs
on startup and local tools never fall back to Immich.

1. Get `catalog_id` from `get_selected_photos` with `include_revision:true`.
   Choose one folder of originals that Lightroom and Immich share.
2. Set `LIGHTROOM_MCP_IMMICH` in the server's private environment to a JSON
   string like the following. Replace both placeholders. Give the API key
   only `asset.read` permission. Keep it out of prompts and tool arguments.

   ```json
   {"origin":"https://photos.example.org","api_key":"YOUR_PRIVATE_KEY","catalog_id":"YOUR_CATALOG_ID","immich_root":"/external/trips","local_root":"/Volumes/Photos/Trips"}
   ```

   Use the HTTPS origin without a trailing slash or path. HTTP is allowed
   only on `127.0.0.1`. Both roots must be absolute folders without a trailing
   separator. Use the local system's path syntax for `local_root`. For example,
   `/external/trips/2026/a.jpg` maps to `/Volumes/Photos/Trips/2026/a.jpg`.
3. Restart the server. With approval for the specific query, call
   `search_immich` with
   `{"catalog_id":"YOUR_CATALOG_ID","query":"birds in flight","allow_remote":true,"limit":25}`.
   Immich receives the query, paging parameters and key at
   [POST /api/search/smart](https://api.immich.app/endpoints/search/searchSmart).
   No Lightroom images, metadata or local paths are uploaded. Redirects fail.

Immich searches its library. Local matching treats NFC and NFD spellings
as equivalent and preserves case. Results stay in Immich rank order.
`no_original_path` means Immich supplied no path. `out_of_scope` covers
other folders and unsupported paths, including names with colons or
backslashes. `missing` means Lightroom has no matching path. A `matched`
row carries a catalog-local `photo_id`. A path shared with virtual copies
returns `ambiguous` and all `candidate_ids`. Check `immich_offline` and the
local `original` state (`online`, `offline` or `unknown`) separately.
Review the rows and get explicit user approval for the exact IDs and action
before making any catalog changes.

The limit counts remote hits (1–100, default 25). The tool reads up to ten
pages within ten seconds. `truncated` indicates more results. A timeout
returns an error and discards incomplete pages. Narrow the query or
adjust the limit to retry.

### Local visual search

Enable the `analysis` toolset and set both inference variables in the server
environment. Restart the server. No photos are indexed on startup. Approve
local processing for each call and approve the exact UUIDs before any write.
Use a private local directory. Photo embeddings and queries are sensitive.
The MCP host sees the query and results. The server sends no data to a model
service and never downloads models or dependencies.

#### Set up a tested model

These steps use OpenAI's CLIP ViT-B/32 in the quantized ONNX export
[Xenova/clip-vit-base-patch32](https://huggingface.co/Xenova/clip-vit-base-patch32/tree/6b7c523703ae26e39be4b03774966f8571c7f523)
(MIT, 156 MB). The commands download it from Hugging Face and the Python
packages from PyPI. You need Windows or an Apple silicon Mac with macOS 14 or
newer, because ONNX Runtime 1.32.0 has no wheel for Intel Macs. Install Python
3.14 first: pick the latest **3.14** release on
[python.org](https://www.python.org/downloads/), not 3.15, which these packages
do not support yet. 3.12 and 3.13 also work if you change the version in the
`venv` command.

1. Create the folder and download the three files. On macOS, in Terminal:

   ```sh
   mkdir -p ~/lightroom-clip && cd ~/lightroom-clip
   python3.14 -m venv venv
   venv/bin/python -m pip install --only-binary=:all: onnxruntime==1.32.0 numpy==2.5.5 Pillow==13.0.0 tokenizers==0.23.3
   base=https://huggingface.co/Xenova/clip-vit-base-patch32/resolve/6b7c523703ae26e39be4b03774966f8571c7f523
   curl -fL -o vision.onnx $base/onnx/vision_model_quantized.onnx
   curl -fL -o text.onnx $base/onnx/text_model_quantized.onnx
   curl -fL -o tokenizer.json $base/tokenizer.json
   shasum -a 256 vision.onnx text.onnx tokenizer.json
   ```

   On Windows, in PowerShell:

   ```powershell
   mkdir "$HOME\lightroom-clip"; cd "$HOME\lightroom-clip"
   py -3.14 -m venv venv
   venv\Scripts\python.exe -m pip install --only-binary=:all: onnxruntime==1.32.0 numpy==2.5.5 Pillow==13.0.0 tokenizers==0.23.3
   $base = "https://huggingface.co/Xenova/clip-vit-base-patch32/resolve/6b7c523703ae26e39be4b03774966f8571c7f523"
   curl.exe -fL -o vision.onnx "$base/onnx/vision_model_quantized.onnx"
   curl.exe -fL -o text.onnx "$base/onnx/text_model_quantized.onnx"
   curl.exe -fL -o tokenizer.json "$base/tokenizer.json"
   Get-FileHash vision.onnx, text.onnx, tokenizer.json | ForEach-Object { $_.Hash.ToLower() }
   ```

2. Compare the printed SHA-256 values, in the order `vision`, `text`,
   `tokenizer`, with the ones below. If one differs,
   delete that file and do not use it. Then replace only `directory` with the
   absolute path of your folder. `~` is not expanded. On Windows write it with
   forward slashes, such as `C:/Users/you/lightroom-clip`.

   ```json
   {"directory":"/Users/you/lightroom-clip","vision":"583fd1110a514667812fee7d684952aaf82a99b959760c8d7dca7e0ab9839299","text":"73baab855d406190da9faa498cfedf65f15cf309f4cc7385b7b032e6d08e5c3a","tokenizer":"f7f3b7af117d467b58374797691a6438d3e6b9e9cef800dfd5dced7f697a90cd","publisher":"Xenova (OpenAI CLIP ViT-B/32)","source":"https://huggingface.co/Xenova/clip-vit-base-patch32","revision":"6b7c523703ae26e39be4b03774966f8571c7f523","license":"MIT"}
   ```

3. Enter the settings and restart the server.

   | Setting | Claude Desktop (`.mcpb`) | Other clients |
   | --- | --- | --- |
   | The JSON above, on one line | **CLIP model settings** | `LIGHTROOM_MCP_CLIP` |
   | `/Users/you/lightroom-clip/venv/bin/python`, or `C:/Users/you/lightroom-clip/venv/Scripts/python.exe` | **Inference Python** | `LIGHTROOM_MCP_INFERENCE_PYTHON` |
   | `analysis` added to the list, or `all` | **Enabled toolsets** | `LIGHTROOM_MCP_TOOLSETS` |

   In Claude Desktop the fields are under **Settings → Extensions → Lightroom
   Classic → Configure**. Bundles up to 0.32.0 do not have the first two
   fields, and those versions reject this export with `invalid_model`.

#### Use another model

Supply a vetted, licensed pair of **projected CLIP** ONNX encoders from the
same checkpoint and its matching Hugging Face tokenizer. Each graph must be
self-contained, at most 256 MiB (use quantized weights if needed) and CPU
compatible. Input dimensions must be fixed, or named `batch_size`,
`num_channels`, `height`, `width` and `sequence_length` as in Hugging Face
exports. Use a single float32 output `[1,D]` per graph, D ≤ 4096.

| File in the configured directory | Input |
| --- | --- |
| `vision.onnx` | float32 `[1,3,224,224]`. RGB, bicubic short-edge resize, center crop and OpenAI CLIP mean/std. |
| `text.onnx` | int64 `input_ids` and optional `attention_mask`, both `[1,77]`. |
| `tokenizer.json` | Up to 8 MiB. Include CLIP preprocessing and start/end tokens 49406/49407. Truncate at 77 tokens and pad with 49407. |

Set `LIGHTROOM_MCP_CLIP` to a JSON string like the following, replacing the
placeholders with independently verified lowercase SHA-256 digests.

```json
{"directory":"/private/local/clip","vision":"VISION_HASH","text":"TEXT_HASH","tokenizer":"TOKENIZER_HASH"}
```

#### Index and search

1. Get `catalog_id` and exact UUIDs with `search_photos` or
   `get_selected_photos` and `include_revision:true`. With consent, call
   `update_visual_index` with
   `{"catalog_id":"…","allow_processing":true,"action":"refresh","uuids":["…","…"]}`.
   Only changed or missing entries need a preview. Each photo runs separately
   with a 30-second worker deadline. Supply an MCP progress token for counts.
   Cancelling stops the worker and leaves completed entries available.
   Repeat the request to resume and inspect each row's status. An invalid JPEG,
   failed inference or timeout is reported for that UUID. Other photos continue.
   Runtime and integrity errors stop the batch.
2. Call `search_visual_index` with
   `{"catalog_id":"…","allow_processing":true,"text":"a sailboat at sunset","filters":{"rating":4},"top_k":10}`.
   Replace `text` with `reference_uuid` for a current indexed photo to find
   neighbors, excluding itself. The optional filters match `search_photos`.
   Each response ranks up to 500 Library matches by cosine similarity, reports
   current, missing, stale and other-model coverage, and returns current IDs.
   Pass `next_offset` as `offset` until null. For overall top K, merge the
   pages by descending score and keep K. Library membership can change between calls.
3. Use `action:"delete"` on the same update tool for specified UUIDs, including
   photos removed from the catalog. Search and read-only mode never write
   entries. Changing any pin excludes previous vectors until you refresh.
   Each refresh replaces the previous entry for that catalog and UUID.

The index stores vectors and revision information under
`visual-index-<catalog_id>` beside the models. It stores no JPEGs or filenames.
The catalog ID follows the catalog path. Moving the catalog creates a new
scope. MCP deletes entries only for the matching open catalog. To retire a
previous scope after a move, stop all writers, verify the old catalog ID and
remove only its `visual-index-<old catalog_id>` directory manually.
Lightroom's `lastEditTime` and `editCount` are change hints. A photo
without either is skipped. Cached previews can lag behind edits. After previews
settle, use `force:true` on refresh to replace an unchanged entry. After a
crash, stop all writers before removing a leftover empty `.writing` lock.

After building, run `node server/scripts/test-visual-index.mjs /absolute/path/to/python`
for a fully offline test. The repository-authored tiny ONNX graphs and six
generated JPEGs test labeled color retrieval through both query paths.
Evaluate scene relevance separately with your chosen model.

### Local photo suggestions

Use the matching plug-in and [local visual search](#local-visual-search).
Choose a projected CLIP pair trained on image and English caption pairs.
Confirm the checkpoint, conversion and tokenizer licenses permit your use.
No weights ship with this project. The project MIT license covers the
synthetic fixture graphs and scoring code, and grants no rights to external
weights. The [tested model](#set-up-a-tested-model) JSON already has these fields.
For another model, add them to the existing `LIGHTROOM_MCP_CLIP` JSON and restart.

```json
{"publisher":"MODEL_AUTHOR","source":"MODEL_CARD_URL","revision":"EXACT_RELEASE_OR_COMMIT","license":"LICENSE_ID_OR_TERMS_URL"}
```

Replace the placeholders with verified values. The server reports your
declaration and the model version derived from all three SHA-256 pins.
It never fetches the source URL or checks license terms. Keep credentials
and private paths out of these fields. Your MCP host sees the preview.

1. With permission, index the intended UUIDs. Check existing keyword paths
   with `list_keywords`. Ask for permission to process these photos locally
   and call `suggest_photo_metadata` with
   `{"catalog_id":"…","uuids":["…","…"],"allow_processing":true,"species":["Birds|Mallard","Birds|Gadwall"]}`.
   Omit `species` for aesthetics alone. Use up to eight distinct English leaf
   names. Preview checks each path, including case, before inference. Missing,
   stale or incompatible index entries appear in `skipped`. Preview
   never refreshes entries or writes metadata. Cancelling inference stops
   the worker and returns no proposal.
2. Show the model, UUIDs, proposed changes and confidence margins. Verify the
   subject visually. A center crop can omit wildlife, and an unlisted species
   can resemble a candidate. These margins are **uncalibrated cosine differences**.
   The keyword needs similarity ≥0.20 and a lead ≥0.02 over the nearest other
   species or background prompt (landscape, object, other animal). Otherwise
   the tool marks it uncertain or out of scope and omits the keyword.
3. The aesthetic ranking compares a beautifully composed professional
   photograph with a poorly composed amateur snapshot. It measures subjective
   prompt preference, independent of [burst focus](#optional-eye-and-subject-focus). Higher
   contrast ranks first, with ties broken by local ID. Absolute contrast
   below 0.005 leaves the score unset. Otherwise the private score is
   `round(50 + 500 × contrast)`, clamped to 0–100. The thresholds are
   heuristics. The offline test uses synthetic colors and prompts only.
4. Stop unless the user explicitly approves the exact photos and fields.
   For `apply_photo_suggestions`, copy just the approved `change` objects
   into `selections`, omitting any unapproved `keyword` or `score`. For example,
   a keyword-only approval looks like
   `{"catalog_id":"…","proposal_id":"…","approve":true,"selections":[{"id":42,"uuid":"…","editCount":3,"keyword":"Birds|Mallard"}]}`.
   Echo both revision fields when present. The same client can use each
   proposal once. It keeps the last eight pending proposals in memory and
   offers none in read-only mode.

The plug-in checks the catalog, identities, revisions and exact paths before
writing. It refuses a score if a private score or reason already exists.
Tags follow the existing hierarchy and export settings. Ratings, labels and
flags stay unchanged. Verify with `get_photo_metadata` and `get_ai_metadata`
after a write or an interrupted approval. Preview again before retrying.

## Security

The plugin generates a 256-bit token in `~/.config/lightroom-mcp/token` on **Start Server**. The MCP server attaches it to every request. Localhost-only — no remote attack surface.

## Develop

```bash
mise install                        # tools (node, bun, lua + luarocks, selene)
mise run install                    # npm ci
mise run build                      # tsc
mise run test                       # jest
mise run mcpb                       # build .mcpb bundle
mise run binary                     # build single-file binaries via Bun
mise run lua:lint                   # selene-lint the Lua plugin
mise run lua:test                   # busted specs for the Lua plugin
```

Repo layout:

- `server/` — TypeScript MCP server (ESM, NodeNext).
- `plugin/LightroomMCP.lrplugin/` — Lua plugin loaded by Lightroom Classic.
- `mcpb/manifest.json` — `.mcpb` bundle manifest.
- `scripts/build-mcpb.mjs` — pack the .mcpb.
- `scripts/build-binary.mjs` — Bun `--compile` per-target binaries.
- `manual-test.mjs` — direct TCP probe (bypasses MCP).

## Adding a new tool

1. Add a new `Handler*.lua` under `plugin/LightroomMCP.lrplugin/`.
2. Register it in the `DISPATCH` table in `PluginInfoProvider.lua`.
3. Add a contract entry in `server/src/tool-contracts.ts`.
4. Declare any new LR globals in `lightroom.yml` (selene std).

## Troubleshooting

- **`failed to open localhost:58763` after Reload Plug-in** — old async task still owns the port. Quit Lightroom (Cmd+Q on macOS / Alt+F4 on Windows) and reopen.
- **`failed to open localhost:58763` on Windows with nothing else using the port** — Windows may reserve the port: Hyper-V and WinNAT reserve port ranges that can move between boots. Run `netsh int ipv4 show excludedportrange protocol=tcp`; if a listed range covers 58763 or 58764, pick two free ports outside it. Enter them in **Plug-in Manager → Lightroom MCP**, click **Stop Server**, then **Start Server**, and set `LIGHTROOM_MCP_REQUEST_PORT` and `LIGHTROOM_MCP_RESPONSE_PORT` to the same values in your MCP client config.
- **Server not running right after Lightroom starts** — Lightroom Classic runs the plugin's start-up script only once its window is first brought to the front, even with `LrForceInitPlugin`. Seen on LrC 15.6 macOS: launched in the background (`open -g`), the plugin did nothing for 90 s and started the moment the window was activated. A Lightroom opened hidden (a login item set to hide, `open -g`, a script) therefore has no server until you switch to it once. The plugin log shows `Plugin initialized, auto-start on` when the script runs.
- **Plugin not connected** — the server now self-restarts after a Reload Plug-in that tore down a running instance. If it's still stopped, click **Start Server** in Plug-in Manager; it reconnects within ~1s.
- **Lightroom never finishes quitting while an MCP client is connected** — fixed by registering an `LrShutdownApp` script (`PluginShutdown.lua`) that stops the server loop before Lightroom closes the listeners. Without it the loop took the closed request listener for a catalog switch and rebound it; the still-running client reconnected at once and kept Lightroom in quit until the client exited. `LrShutdownApp` requires the script to return a table whose `LrShutdownFunction` calls Lightroom's `doneFunction`; the script does that at once, so the shutdown dialog stays at most a brief flash.
- **Timeout errors** — handler may be scanning a large catalog without filters; add `rating`, `filename`, `keywords`, or date filters to narrow.
- **Timeout on a Develop or mask tool** — Lightroom may be showing a dialog such as "No sky detected" or AI Updates, which blocks every later Develop call. The plug-in cannot close it; click OK in Lightroom, then retry. The timeout error for a `develop` or `masks` tool ends with this hint.
- **macOS "cannot be opened because the developer cannot be verified"** (binary path) — `xattr -d com.apple.quarantine /path/to/binary`. Or right-click → Open the first time.
- **Windows SmartScreen blocks the .exe** — More info → Run anyway.

Logs:

| Component | macOS | Windows |
| --- | --- | --- |
| Plugin | `~/Documents/LrClassicLogs/LightroomMCP.log` | `%USERPROFILE%\Documents\LrClassicLogs\LightroomMCP.log` |
| Claude Desktop | `~/Library/Logs/Claude/mcp*.log` | `%APPDATA%\Claude\Logs\mcp*.log` |

The plugin resolves its log path via the OS (`LrPathUtils`), so on Windows with
OneDrive-redirected Documents the file follows the redirect. The exact resolved
path is shown as **Log file:** in Plug-in Manager → **Show Status** — use that if
the table path above is empty.

## License

MIT
