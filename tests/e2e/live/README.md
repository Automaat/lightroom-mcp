# Live-test kit

Reproducible fixtures and helpers for live testing the plugin against a real Lightroom Classic (macOS only, LrC 15.6). The mask tools need a live Lightroom, so CI cannot cover them. This kit makes a live run repeatable: the same images, the same throwaway catalog setup, the same pixel checks.

Everything that needs no Lightroom (PNG/EXIF encoders, orientation maths, manifest verification, catalog guard, preview maths) has unit tests in `unit/`. CI runs them (`mise run live:test`).

Run `node tests/e2e/live/smart-previews.mjs` with the candidate installed in a throwaway catalog. It imports a fresh copy of the wide JPEG, builds a Smart Preview, temporarily moves the copy offline and checks confirmed removal. The restored copy stays in the throwaway catalog.

For `metadata-presets.mjs`, copy [the test preset](LRMCP-583-au6de8.lrtemplate) into Lightroom's **Metadata Presets** folder before launch. Refuse an existing file with the same name. Start the isolated plug-in and marked throwaway catalog, then run `node tests/e2e/live/metadata-presets.mjs`. It imports a private JPEG copy and checks discovery, rejection of a missing name, application by name and ID, and preservation of title and caption. Quit the test instance and remove only the unchanged fixture copy.

**AI preset digests and batch recovery**

1. Back up the installed bundle and snapshot the marked throwaway catalog. Use an isolated port pair and set both `LIGHTROOM_MCP_REQUEST_PORT` and `LIGHTROOM_MCP_RESPONSE_PORT`. Run `node tests/e2e/live/make-batch.mjs 2` in a fresh fixtures directory.
2. In Lightroom, create a **new** uniquely named user preset (`LRMCP-589-<random suffix>`) from a disposable copy of the CC0 sky photo with a computed Select Sky mask and local exposure −2. Include only masking. Record the test preset's UUID and file. Leave existing presets untouched.
3. Run `node tests/e2e/live/ai-preset-digests.mjs LRMCP-589-<random suffix>`. The probe imports fresh copies of the two different crops, applies the preset once, checks stored masks and JPEG export deltas, then exercises the separate AI batch. Record the printed build, digest comparisons and luminance changes. Compare the darkened bands with the actual sky on each crop. Export writes History and can raise an AI Updates dialog. The preset application includes an update, so the first stored row already follows that pass.
4. Remove only the test preset after checking its identity. Restore the backed-up bundle and the original port configuration. Leave the disposable copies in the throwaway catalog.

On macOS, Lightroom Classic 16.0.1 build 202611171809, the source Sky mask had a saved `MaskDigest`. Neither the Lightroom-created user preset XMP nor `getSetting()` carried it. Each crop saved a different digest from the source and from the other crop. The top tenth of the two exports darkened by 0.054 and 0.118 respectively on a 0–1 luminance scale. A second AI update retained both digests and changed no decoded export pixels. A cached 320 px preview had missed the change on the second crop. This tests one native preset and cannot establish the age of an existing digest or how other preset writers handle it.

In a separate four-photo run on that build, a TCP cancellation during progress returned two verified and two pending IDs. Passing only the pending pair to `update_ai_settings` verified both. All four still had one AI component each. Use the per-photo SDK method to keep one cancellation and verification boundary per target. The [catalog method](https://lrc.mcor.dev/modules/LrCatalog.html) falls back to target photos when no photos are supplied and documents no per-photo outcomes.

For `import-presets.mjs` (Lightroom Classic 12.5+), also copy [the exposure preset](LRMCP-584.xmp) into Adobe's **CameraRaw/Settings** folder before launch, refusing any existing file. Run `node tests/e2e/live/import-presets.mjs` on isolated ports in the marked throwaway catalog with both presets installed. It checks missing UUIDs, individual and combined presets, copyright and exposure on fresh JPEG and RAW copies, an unchanged existing photo, a JPEG sidecar and a temporary collection. The test removes the collection and leaves the copies in the throwaway catalog. Quit the test instance and remove only the unchanged fixture presets.

For `visual-index.mjs`, follow [Set up a tested model](../../../README.md#set-up-a-tested-model), export `LIGHTROOM_MCP_CLIP` and `LIGHTROOM_MCP_INFERENCE_PYTHON`, and run `node tests/e2e/live/visual-index.mjs` in the marked throwaway catalog. It indexes the chart, the gray ramp and both CC0 raws, checks the top result of three text queries and one reference photo, and deletes its index entries. It writes nothing to the catalog. Lightroom can report `preview_unavailable` until it has rendered a photo once, so the script retries. It passed on macOS, Lightroom Classic 16.1.0, plug-in 0.32.0.

Run `node tests/e2e/live/smart-collection-rules.mjs` on isolated ports in the marked throwaway catalog. It creates temporary collections, rejects regular and ambiguous targets, round-trips filters, switches membership from `wide_plain` to `ramp256` and removes the collections and their sets.

Run `node tests/e2e/live/collection-changes.mjs` on isolated ports in the marked throwaway catalog. It renames and moves temporary regular and smart collections, checks paths, members and saved rules, and tests ambiguous names, missing parents and collisions. It removes the temporary collections and sets and checks both fixture photos remain.

## Safety rules

- Live tests run only in a throwaway catalog. `lib/catalog-guard.mjs` finds the open catalog from Lightroom's open files (`lsof`) and refuses unless its folder holds `lrmcp-live-catalog.json` (written by `setup-catalog.mjs`) or `LRMCP_LIVE_THROWAWAY_CATALOG` names it. The real catalog (`~/Pictures/Lightroom`) is always refused, marker or not.
- `setup-catalog.mjs` clicks File > New Catalog while the real catalog is open, and does nothing else to it. It writes no marker and imports nothing until the new catalog is open and verified.
- The throwaway catalog is rebuilt, never committed. Never commit a `.lrcat`, a photo of unknown license, or a depth HEIC.
- Check the frontmost process before every click or keystroke. `ensureLightroomFrontmost()` activates Lightroom and throws if it still is not in front. Edge, Discord, ghostty and sail steal focus.
- Drive dialogs with Accessibility (AX) only. Do not send keystrokes into a window you have not confirmed. Do not force quit Lightroom or remove another process's socket.
- Back up the installed bundle outside `$TMPDIR` (macOS wipes it), restore it afterwards, verify with `diff -rq`.
- End the session on the real catalog in the Library module, ports 58763/58764 listening, Plug-in Manager closed, and `node tests/e2e/mcp-runner.mjs tool list_collections '{"limit":1}'` answering.

## Compatibility report

Run `node tests/e2e/live/compatibility.mjs` after bootstrap with the candidate bundle loaded. Capture stdout as JSON. The report lists Lightroom and plugin builds, platform, feature flags, generated fixture names and check outcomes. It excludes paths, catalog names, photo IDs, metadata and raw error messages. A failure exits nonzero. A skip means the stated check was not run.

- The script imports fresh synthetic PNGs beside the marked throwaway catalog. It creates a virtual copy of chart80 and checks both directions of the master/copy link on the first metadata read.
- It requests a new star rating for a mixed batch containing the ramp256 ID followed by the shared chart80 path. The error must name the master and copy IDs in order, and all three ratings must stay unchanged.
- On hosts with `remove_photos_from_catalog`, the script removes only its disposable wide_plain record. That handler selects the new folder and restores the previous source. The script repeats both checks after the switch. The generated files and remaining records stay in the throwaway catalog for inspection. Use a fresh throwaway catalog or discard the test copy after testing.

`get_catalog_info` reports runtime support without examining the selected photo. A false `available` gives a `reason` and, where applicable, the missing `call` or `minimum` Lightroom version. `mask_geometry` and `depth_range` report tested major/minor versions. Their `photo_requirements.process_versions` are stored ProcessVersion values. The actual write still checks the photo's process version, existing mask schema and, for depth, device depth. Lens Blur uses the Process Version label instead. Availability does not override server toolsets, read-only mode or catalog restrictions.

## Guarded mask matrix

Run `build-slot node tests/e2e/live/guarded-masks.mjs` after bootstrap on macOS. Omit
`build-slot` if it is unavailable. Use a marked, disposable catalog with one
fixture selected, no dialogs and no other edits in progress. Take a snapshot
with `node tests/e2e/live/catalog-snapshot.mjs snapshot before-masks` first.
The runner checks the open catalog, its marker and the MCP catalog path.
It imports fresh files alongside the catalog, including copies of any optional
fixtures. Discard that catalog and the copies after the run. Restore the original
bundle and catalog as described below.

Save stdout as JSON. Progress goes to stderr. A failure or inconclusive
preview exits nonzero. A request timeout stops the run. Inspect the disposable
catalog after Lightroom finishes the call before assuming cleanup succeeded. Check
every row for skips even after exit zero. The report includes the detected
host, plug-in build, capabilities, stored process versions, rendered deltas
and restoration results. It omits paths, photo IDs, image data and raw errors.

| Case | What to verify |
|---|---|
| Linear, EXIF 1–8 | Displayed corner colors match the orientation. The top brightens and the bottom stays unchanged. |
| Radial on EXIF 6 | Updating rotation keeps both IDs. The rendered ellipse overlaps the expected shape by at least 0.8 IoU. |
| Brush | The center brightens before a hard eraser removes it. Paint remains on the left. |
| Luminance and color | Compare selected and control patches. Copy exactly one color sample and check the existing mask and stored range. |
| Landscape and batch Sky | Check saved AI state, then lower exposure in Develop on each computed mask. Compare sky and tree patches on the CC0 raws. AI uses stable cached previews because export can block. |
| People | Supply `LRMCP_LIVE_PEOPLE_PHOTO` at setup. Check the computed entire-person component and a localized render change. Inspect the outline separately. |
| Depth | On a supported host, require the no-depth JPEG rejection before checking a supplied `LRMCP_LIVE_DEPTH_HEIC`. Verify near and far regions against the device map separately. A version refusal gives no evidence about depth detection. |

Each case starts with no masks, compares saved IDs with the Develop listing,
and verifies empty saved state and the selected photo IDs after cleanup.
Pending or unknown AI state stops cleanup writes. Check the module and view
source separately. Export renders leave History entries on disposable photos.
Applying exposure during batch creation can leave only an oversized cached
preview on the second raw. Adjusting it separately gave stable previews on
16.0.1. A stable 320 px preview can still be temporary. The runner requests
512 px, retries undersized baselines and requires matching dimensions before
comparing AI renders. Persistent mismatches or cache errors are inconclusive.
Append `--batch-sky` to rerun only that row on two fresh raw copies. Check
both reported sizes and sky/tree deltas. A focused run covers only that row.

### Lightroom Classic 16.1.0 on macOS

Build 202612111216, plug-in 0.31.0 with the candidate guard, stored
ProcessVersion 15.4. The unchanged plug-in refused the gradient as expected.
In a marked disposable catalog, a Sky mask created through the Lightroom SDK
stored a `Mask/Image` in `CorrectionMasks` and a computed `MaskDigest`. The
candidate preserved the original ID, saved mask and digest when a separate
linear gradient was added, updated and removed.

The candidate passed 15 rows. The eight orientations brightened at the top
and stayed unchanged at the bottom. The rotated radial scored 0.952 IoU.
The brush, luminance and color checks measured +0.357, +0.378 and +0.329
inside, with no change in their control patches. Landscape Sky and both
batch Sky renders darkened the sky by 0.228–0.233 with less than 0.002
change on the tree. Each row restored masks and selection. Separate checks
compared the active photo, module and active sources around imports and
mask calls on the isolated plug-in. To repeat them, record the Library
source and active photo before the run and compare after each case.

Additional checks on fresh fixtures added a linear gradient, brush, luminance
or copied color component to an existing brush mask. Place a small initial
dab at (0.98, 0.98) with exposure +2, add the component by mask ID, list both
tools and compare the same patches as above. The color sample came from a
second copy of the chart. All four passed. ProcessVersion 11.0 was refused.

`capabilities.mask_geometry.verified_operations` lists the allowed operations
on this build. In that run, People and device depth skipped for missing
fixtures. The JPEG depth control hit the version guard. Device depth detection
remains untested. Multi-category or non-Sky Landscape and non-Sky batch
requests were refused. The 16.1 guard checks the entire array before and after
building the change. Copying settings with masks also stays outside the
allowlist. No 16.1 Windows or other build was verified. The existing 15.6 and
16.0 rules are unchanged.

#### Existing AI masks and People

A later run on the same build admitted People and the AI kinds that real
photos carry. The kit has no consented portrait fixture, so this run used four
virtual copies of portraits in a working catalog, with the photo owner's
consent, outside the marked throwaway catalog. The masks on them were made by
hand in Lightroom. The copies were removed afterwards, and the masters' stored
AI components, digests included, were unchanged. Before writing, the stored AI
components of each copy matched its master. The unchanged
plug-in refused a linear gradient on a copy with Subject and Background.

The copies held these AI forms, read from the stored settings: Subject
(subtype 1), Background (0 with category 22), SDK Sky (2), People parts stored
as 3 or as 0 with the part id, and one skin correction holding four People
components. With the candidate, every step below kept all carried AI
components with the same subtype, category, `MaskDigest`, `InputDigest` and
`LocalInputDigest`. Deltas are mean preview levels from 0 to 1.

| Copy | Step | Inside | Control |
| --- | --- | --- | --- |
| Subject, Background | linear add | -0.223 (top) | -0.002 (bottom) |
| | linear update | +0.024 (band) | +0.002 |
| | radial add, 30°, feather 20 | +0.256 | 0 |
| | brush add | +0.227 (stroke) | 0 |
| | brush erase over the stroke | +0.031 left of +0.227 | 0 |
| | delete the three masks | 0 (whole frame) | |
| Subject, Background, Sky, 4 People parts | linear add | -0.208 (bottom) | 0 (top) |
| | delete | 0 (whole frame) | |
| Subject, Background, combined skin | radial add | -0.166 (corner) | 0 |
| | People, combine `face_skin` and `body_skin` | computed in 7 s, both with digests | |
| | delete | 0 (whole frame) | |
| Subject, Background, Sky | People `entire_person` | computed in 8 s, with digests | |
| | brush beside the new People | 4 AI components kept | 0 |
| | delete | 0 (whole frame) | |

A gradient added by `mask_id` to an AI mask was refused before writing.
After review the guard was narrowed to the forms seen in this run. Subtracted
or inverted AI, a correction mixing AI kinds other than People parts, and a
carried AI mask that is still computing (no digest and no error) are refused.
Landscape Sky and Sky batches still need a photo whose only AI mask is a
standalone Sky. Every row above was repeated with the narrowed guard on four
fresh copies and passed again, with deltas within 0.01 of the first run and
the gradient by `mask_id` refused. After the deletes, the first copy's preview
matched its master's exactly. Not covered live: a rollback after a real digest
loss and the refusal of a mask still computing (specs only), digests after a
Lightroom restart, Landscape kinds other than Sky, and Person parts of a
person other than the first after Lightroom recomputes them.

## Bootstrap

```sh
mise run build
mise run live:fixtures
node tests/e2e/live/install-bundle.mjs install
mise run live:setup
node tests/e2e/live/smoke.mjs
```

- `live:fixtures` generates the synthetic images, downloads the CC0 raw samples, verifies hashes and verifies the generated files. Output goes to `tests/e2e/live/.fixtures/` (gitignored). Set `LRMCP_LIVE_FIXTURES_DIR` to share one folder between worktrees.
- `install-bundle.mjs install [candidate-dir]` backs up the installed bundle to `~/.cache/lightroom-mcp-live-backups/<stamp>/`, installs the candidate (default: this checkout's plugin), and verifies with `diff -rq`. It lists added Lua files: Reload Plug-in does not see them, so quit and reopen Lightroom. The File > New Catalog relaunch in the next step also loads the new files.
- `live:setup` (`setup-catalog.mjs`) needs Lightroom running and the Accessibility permission for the process running `osascript`. It creates `~/Documents/lrmcp-live-<stamp>/` through File > New Catalog, waits for the relaunch, dismisses the blocking modals, waits for the plug-in, copies the fixtures into `<catalog folder>/images/`, imports each through `import_photos`, and writes photo ids by fixture name into `<catalog folder>/lrmcp-live-catalog.json`. Options: `--name`, `--parent-dir` (must be the folder the dialog proposes, normally Documents).
- `smoke.mjs` proves the kit works: EXIF orientation of all 8 previews, `list_masks`, a linear gradient on `orient_6` (preview diff by region), a radial gradient on `wide_plain` (IoU against the analytic ellipse), and the stored develop row. It removes its masks.
- Run `node tests/e2e/live/rotate-photos.mjs` with both `LIGHTROOM_MCP_REQUEST_PORT` and `LIGHTROOM_MCP_RESPONSE_PORT` set to the isolated plug-in ports. Back up the throwaway catalog first. The script checks displayed corners, selection and Develop settings on `orient_1` through `orient_8` before and after a right turn and its inverse. It reverses verified turns only. Restore the backup after an interrupted or failed run.
- `open-recent-catalog.mjs "Lightroom Catalog.lrcat"` returns to a catalog through File > Open Recent and clicks Relaunch. Then restore the bundle with `install-bundle.mjs restore`, closing Lightroom first if Lua files were added.

Manual fallback: if the New Catalog dialog proposes another folder or AX fails, create an empty catalog by hand (File > New Catalog in an empty folder), leave it open, and run `node tests/e2e/live/setup-catalog.mjs --adopt-open-catalog`. It refuses the real catalog and any catalog that already holds photos.

## Fixtures

Generated (`generate-fixtures.mjs`, deterministic; PNG is pure JS, JPEG goes through `sips` and gets its EXIF orientation injected in JS):

| Key | File | Purpose |
|---|---|---|
| `chart80` | 1000x800 PNG | 80 patches in a 10x8 grid, 100 px each: 72 HSV patches (12 hues x 6 saturation/value variants) then 8 grays. Known sRGB per patch (`chart80Patches()`). Color range, point colors, HSL. |
| `ramp256` | 1024x1024 PNG | 16x16 patches of 64 px, patch `i` is gray level `i`. Luminance range, curves, tone checks per patch. |
| `wide_plain` | 1000x600 JPEG | Flat gray 110 with 2 levels of noise. Any mask shape appears as a clean brightening, so IoU against an analytic shape works. |
| `pano` | 2400x240 JPEG | 10:1. Hue sweep over the top 80 percent, gray ramp in the bottom 20 percent. Aspect-ratio checks for radial width/height fractions. |
| `orient_1`..`orient_8` | 1000x600 JPEG | One asymmetric pattern (red, green, blue, yellow corner squares and a white F) stored once, EXIF orientation tag 1..8. A turned or mirrored result is detectable: `expectedDisplayedCorners(n)`, `classifyOrientation(sampleCorners(pixels))`. Orientations 5..8 display 600x1000. |
| `batch/batch_001..200.jpg` | 1200x800 JPEG | `make-batch.mjs [count]`: distinct crops of the 14-bit CC0 raw, with sky. `import-batch.mjs` imports them into the open throwaway catalog and stores their ids under `batch.ids` in the marker file (about 4 minutes for 200). For `create_mask_batch` and `delete_masks` with only `photo_ids`. |

Downloaded (`manifest.json`, `fetch-samples.mjs [--verify]`): both from raw.pixls.us, CC0 (the site lists them as Creative Commons 0 with the checksums used here). The manifest test rejects any non-CC0 sample or a bad hash, and the downloader only fetches URLs listed in `DOWNLOADABLE_URLS` in `lib/manifest.mjs`, so a new sample needs a code change as well as a manifest entry.

| Key | File | Purpose |
|---|---|---|
| `arw_14bit` | `_DSC0009.ARW` (Sony ILCE-7M3, 6000x4000) | Real raw with sky and trees: `create_mask` sky/subject/background, `create_mask` with `type: "landscape"`, batch source, denoise. |
| `arw_12bit` | `_DSC0010.ARW` | Same scene, 12-bit: second raw for batch and multi-photo checks. |

Supplied by you (never committed; the setup script imports whichever env var is set, checks skip when absent):

| Env var | Needed for |
|---|---|
| `LRMCP_LIVE_DEPTH_HEIC` | Depth range. Must be a real iPhone Portrait HEIC that carries a device depth map. Synthetic disparity files are ignored by Lightroom, so there is no generated stand-in. The Lightroom Killer Tips sample has no stated license, so it is not downloaded. |
| `LRMCP_LIVE_SUBJECT_PHOTO` | Subject/object mask on a clear foreground subject. |
| `LRMCP_LIVE_PEOPLE_PHOTO` | `create_mask` with `type: "people"` (needs a person). |

Other env vars: `LRMCP_LIVE_FIXTURES_DIR`, `LRMCP_LIVE_THROWAWAY_CATALOG`, and the usual `LIGHTROOM_MCP_REQUEST_PORT` / `LIGHTROOM_MCP_RESPONSE_PORT`.

## Helpers

| Module | Use |
|---|---|
| `lib/mcp.mjs` | `McpSession`: spawns the built server over stdio, waits until the plug-in answers, `tool(name, args, {timeoutMs})` returns `{isError, data, text, image, ms}`. Default timeout 120 s (`mcp-runner.mjs` has 35 s); pass a longer one for imports and batches. |
| `lib/live-catalog.mjs` | `openLiveSession()`: guard, marker (photo ids by fixture name), session. `requireFixtureId(marker, key)`. |
| `lib/catalog-guard.mjs` | `requireThrowawayCatalog()`, `assertThrowawayCatalog(list)`, `isRealCatalog`. Call first in every script that writes masks. |
| `lib/ax.mjs` | `ensureLightroomFrontmost()`, `dismissBlockingModals()` ("No X detected" gets OK, "Enable address lookup?" gets a decline button, never Enable), `closePluginManager()`, `clickMenuItem()`, `openNewCatalogDialog()`, `openRecentCatalog()`. |
| `lib/preview.mjs` | `measureChange(session, photoId, applyChange)`: settle protocol (stable preview before, run change, wait 3.5 s, stable preview after). `regionDeltas`, `bandDeltas`, `patchDeltas` (per-region or per-patch deltas), `intersectionOverUnion` with `ellipseInside` / `rectangleInside`. Before and after previews can differ in size (600x1000 then 540x900), so everything compares by normalized position. |
| `lib/catalog-db.mjs` | `readFlushedSettings(session, photoId, flushPhotoId)`: opens another photo in Develop to flush the lagging sqlite row, reads until two reads agree. `storedMaskGroups`, `summarizeMaskGroups`, `developHistory`. |
| `lib/snapshot.mjs`, `catalog-snapshot.mjs` | `snapshot [label]` copies the throwaway `.lrcat` with `-wal`/`-shm` to `~/.cache/lightroom-mcp-live-snapshots/<label>-<stamp>/` and runs `quick_check` on the copy. `restore <dir> <catalog>` needs Lightroom closed. |
| `lib/plugin-bundle.mjs`, `install-bundle.mjs` | Install and restore the bundle, backups outside `$TMPDIR`, `diff -rq` verification, added-Lua-file detection. |

A check is a few lines:

```js
const { session, marker } = await openLiveSession();
const photoId = requireFixtureId(marker, "orient_6");
const { before, after } = await measureChange(session, photoId, () => applyMask(session, photoId));
const deltas = regionDeltas(before, after, [{ name: "top", x0: 0.3, y0: 0, x1: 0.7, y1: 0.08 }]);
```

## Verification matrix

For rating and flag changes, use `set_rating_and_flag` with `photo_ids` and either field or both. On a disposable copy, set `rating: 3` and `flag: "pick"`, read back `rating` and `pickStatus` with `get_photo_metadata`, then restore both original values. Rating `0` and flag `"none"` clear their fields; an omitted field stays unchanged.

For `get_photo_preview.region`, compare one `chart80` patch with the same pixels
from a full-frame preview at the source size reported by `requested_size`.
Require mean RGB differences within 0.03 per channel and a flat patch interior.
On `orient_6`, crop a displayed corner and compare with
`expectedDisplayedCorners(6)`. Record full-frame, small-preview and region
dimensions and image-token estimates: a region requests a larger source before
cropping, capped at size 2048. Verify omitted-region bytes and metadata retain
their full-frame behavior, and malformed regions fail before rendering.

`node tests/e2e/live/duplicate-groups.mjs` reads the two ARW fixtures and `wide_plain`, derives the raw capture gap from `find_duplicate_groups.photos`, and checks that only the ARWs group at that gap. It verifies ratings, flags, keyword paths and reported collections stay unchanged. `get_photo_metadata.dateTimeOriginal` remains a display string and is never parsed. The script reads the marked throwaway catalog without changing its shared fixtures.

`node tests/e2e/live/photo-stats.mjs` checks `get_photo_stats` on untouched `ramp256` and `wide_plain`: each ramp quarter holds 25 percent of the histogram mass within 5 points; plain gray has mean luminance 110 within 4 and no clipping. The script only reads the marked throwaway catalog.

For a catalog whose shared fixtures already have develop edits, import your own gray ramp and gray-110 images and pass their IDs as `node tests/e2e/live/photo-stats.mjs RAMP_ID PLAIN_ID`. Preserve the shared fixtures and their edits.

For AI metadata, run `node tests/e2e/live/ai-metadata.mjs write`, then `verify`
after Reload Plug-in and again after quitting and reopening Lightroom. Run
`clear` to check clearing and restore the fixtures' original plug-in values.
Each phase checks that keywords, title and caption stay unchanged. The new
metadata provider registers a persistent schema: obtain approval of its field
IDs and types before installing it, keep it confined to the throwaway catalog,
and restore the original bundle while Lightroom is closed before reopening
the real catalog. Finish with `node tests/e2e/live/smoke.mjs` on the throwaway
catalog.

Positions are always in the displayed frame of the uncropped photo; Lightroom stores masks in the unrotated frame (`ImageFrame.lua`) and before lens corrections, so with a lens profile on a mask footprint moves with the content (0.74-0.88% radially on the FE 35mm F1.4 GM).

| Tool | Fixtures | Key checks |
|---|---|---|
| `list_masks` | any photo with masks | Ids are reusable for later calls. A range made in the Lightroom UI appears only after Lightroom saved it. Module, view source and selection are restored. Empty list for a photo without masks. |
| `create_gradient_mask` linear | `orient_1`..`orient_8`, `wide_plain`, `pano` | On every orientation the brightening lands on the side the displayed start point is on (`regionDeltas` top vs bottom, left vs right). A cropped and rotated copy (set `Crop*` and `CropAngle` on a duplicate): coordinates stay relative to the uncropped frame. |
| `create_gradient_mask` radial | `wide_plain`, `orient_1`..`orient_8`, `pano` | IoU against `ellipseInside` at 0 feather is at least 0.8 (0.99 measured). Large angles: rotation 60 and -60 differ, the opposite rotation scores clearly lower, rotation past 45 is reported as swapped width/height with the angle turned back by 90. Width/height are fractions of the image, so `pano` stays 10:1. `area: outside` is the complement.  With the create call's `adjustments: {exposure: 1}`, verify `local_Exposure` reads back as 1 and the selected region brightens without a separate `set_mask_adjustments` call; the create call finishes within 30 s. |
| `update_gradient_mask` | same as create | Only the given fields change, tool/mask ids and adjustments survive. |
| `create_brush_mask`, `add_brush_strokes` | `wide_plain`, `orient_6` | Delta band follows the stroke path in the displayed frame. Radius is a fraction of the long edge. Erase strokes remove earlier paint. Brush on a cropped photo.  With the create call's `adjustments: {exposure: 1}`, verify `local_Exposure` reads back as 1 and the selected region brightens without a separate `set_mask_adjustments` call; the create call finishes within 30 s. |
| `create_range_mask` luminance | `ramp256` | `patchDeltas` over the 256 patches: inside `[min, max]` full change, outside none, falloff ramps linearly, ramps clipped at 0 and 1. Band narrower than 0.01 refused.  With the create call's `adjustments: {exposure: 1}`, verify `local_Exposure` reads back as 1 and the selected region brightens without a separate `set_mask_adjustments` call; the create call finishes within 30 s. |
| `create_range_mask` color | `chart80` | Selection follows Lightroom's `l a b` triple, not sRGB (#338/#339): take the triple from a range clicked in the UI (`list_masks`) or use `copy_sample_from`. Exactly one sample point: two crash Lightroom and crash-loop the catalog. |
| `create_range_mask` depth | `LRMCP_LIVE_DEPTH_HEIC` | Range on near vs far regions of the depth map. Fails cleanly and leaves the photo unchanged on any photo without depth. Skip the check when the env var is unset. |
| `create_mask` subject/sky/background | `arw_14bit`, `arw_12bit`, `LRMCP_LIVE_SUBJECT_PHOTO` | Sky mask covers the sky region of the preview. "No X detected" modal blocks Develop until dismissed via AX. |
| `create_mask_batch` | `batch.ids` (200) | Budget: at most 200 photos per call, a call stops after about 230 s with `complete: false` and `remaining_ids`; repeat with the remainder until `complete`. First photo opens in Develop, so a "No X detected" on it stops the batch. Masks of earlier photos are kept. |
| `create_mask` with `type: "people"` | `LRMCP_LIVE_PEOPLE_PHOTO` | One mask per selected part; a single person cannot be chosen. Skip when absent. |
| `create_mask` with `type: "landscape"` | `arw_14bit` | Mask of the chosen landscape category appears on the right region. |
| `combine_mask` | `wide_plain` | Intersect pixel check: only pixels inside both shapes change (IoU against the intersection of two analytic ellipses). Add and subtract against the union and difference. |
| `set_mask_visibility` | `wide_plain` with two masks, one with two components and local exposure | Record selections, module, adjustments and `list_masks`. Hide and show the mask, then one component, twice each. Verify only the target hidden flag changes and repeats return `changed: false`. Reject unknown and wrong-parent IDs. Check adjustments, selections and module after every call, including an initially empty Masking panel. Switch photos and back to verify visibility persists. |
| `invert_mask` | `wide_plain` | Changed region is the complement of the shape. Inverting twice restores the original diff. |
| `set_mask_adjustments`, `get_mask` (`kinds: ["adjustments"]`) | `wide_plain`, `ramp256` | Settle-after-adjust: the call returns after saving the sliders; the preview is stable only after about 3.5 s, so use `measureChange`. Stored row after `readFlushedSettings`: `local_Exposure` +2 is stored as `LocalExposure2012 = 0.5`. |
| `set_mask_curves`, `get_mask` (`kinds: ["curves"]`) | `ramp256` | `patchDeltas` per gray level follow the curve points; round trip through `get_mask` with `kinds: ["curves"]`. |
| `get_point_colors`, `edit_point_colors` | `chart80` | Use a fresh import. Keep a local swatch on a gradient mask. Add a global red source (`SrcHue: 0, SrcSat: 1, SrcLum: 0.5, HueShift: 0.7`), reject a duplicate, update to `HueShift: -0.6` and read it again after switching photos. Compare export-rendered previews. The red patch shifts toward orange then pink, cyan and gray stay within JPEG tolerance. Add a second source, delete the first, clear, check the original colors and compare local swatches with `get_mask`. |
| `edit_mask_point_colors`, `get_mask` (`kinds: ["point_colors"]`) | `chart80` | A point-color edit changes the patches near the sampled color and leaves distant patches alone; round trip through `get_mask` with `kinds: ["point_colors"]`. |
| `delete_masks` | any, `batch.ids` | With `photo_id` plus `mask_ids`, `tool_ids` or `all`, remaining count matches and the photo stays in the catalog. With only `photo_ids`, empty masks are removed, nonempty masks and photos remain, `photos_checked`/`photos_changed`/`missing` match, and module/selection stay unchanged without opening Develop. Mixed selector forms fail before dispatch. |

`node tests/e2e/live/export-presets.mjs` writes its own presets to a new folder beside `User Presets` and the catalog's preset folder, then checks numbering across photos, size overrides and units, fractional megapixels and percentages, skipped and unwritable exports, parallel calls, malformed presets, the quality override with a file size limit, the same preset in two scopes, non-ASCII names and Windows line ends. It removes its presets and exports. Check `AI Updates Recommended` by hand on `arw_14bit` after its AI masks are outdated: the call waits, Cancel returns the photo in `failed`, Export writes the file.

Run `node tests/e2e/live/folders.mjs` after importing the 200-photo batch to verify folder paths, fixture membership, pagination, direct counts, and count timing.

## Catalog removal check

After installing the candidate bundle and restarting into the marked throwaway catalog, run `node tests/e2e/live/remove-from-catalog.mjs`. It imports three uniquely named JPEG copies, verifies confirmation guards, removes two in one call, checks the catalog count and every original fixture, verifies surviving selection, and checks all three files still exist after cleanup. The copied files remain in the throwaway catalog folder for inspection. Run with exclusive app and bridge ownership: the script briefly closes MCP to stage selection through the test-only TCP action.

Stop without retrying if removal opens a blocking dialog, affects only the active photo, or removes unrequested virtual copies or stack members. Check master/virtual-copy and stacked-photo behavior manually on additional disposable imports before accepting a new Lightroom version. The tool refuses a master unless all its virtual copies are explicitly included. It restores module, sources and selection; Library remains in grid view because the documented SDK has no primary-view getter.

`node tests/e2e/live/lens-blur.mjs` creates and removes its own virtual copy of `arw_14bit`. It checks off/on, Amount50, preview change with `measureChange`, persistence after switching photos, cat's eye, highlights, focal endpoints, Ring bokeh and restored selection. Inspect module and view source restoration through Accessibility. Lens Blur needs LrC 13.3+ and Process Version 3+. The controller returns a boolean active value and a four-number focal-range string; only the inner near/far endpoints are editable, and Lightroom supplies the outer 80-unit falloff. An uninitialized photo returns nil controls and bokeh. Enable Lens Blur before changing controls, then call `stopTracking(false)` for global edits and verify saved settings; `stopTracking(true)` flushes local mask edits.

## RAW+JPEG pair check

In the marked throwaway catalog, run `node tests/e2e/live/raw-jpeg-pairs.mjs [path/to/sample.dng]`. It copies `arw_12bit` and `wide_plain` into a new folder under the catalog folder and checks through the catalog that a folder import adds only the raw and keeps the JPEG in `AgLibraryFile.sidecarExtensions`, whatever the extension's case. A stem that differs in case (`R.ARW` + `r.jpg`) and a DNG pair must import both files as photos, because Lightroom makes no sidecar for them (LrC 15.6). A single-file import of a paired JPEG must fail, name the raw as spelled on disk and add nothing; a JPEG whose stem differs in case from the raw's must import. A path in NFD to a JPEG stored in NFC must also find its raw; that refusal names the raw as spelled on disk. The same NFD path to `Café.jpg` beside `café.ARW` (stems differ in case) must import. `separate_jpegs` must add the JPEG as its own photo, for a file and for a folder. Run with no other bridge on the ports: an older leader bridge rejects `separate_jpegs` as an unknown property. Importing the first folder again must add only a new pair and report the other raws and the lone JPEG in `already_in_catalog`; a raw renamed in case only (`A.ARW` to `a.ARW`) counts there too. The imported photos are removed from the catalog afterwards; the copies stay on disk.

## Case-variant folder check

On a case-sensitive volume (for example a sparse disk image created with `hdiutil create -size 200m -fs "Case-sensitive APFS" -type SPARSE`), run `node tests/e2e/live/import-case-folders.mjs <folder on that volume>` in the marked throwaway catalog. It imports `Dir2/a.jpg`, adds `dir2/a.jpg`, and imports the parent twice: both calls must answer with `imported: 0`, `already_in_catalog: 1` and the `dir2` file in `failed` (Lightroom would file it under `Dir2` as a duplicate record, and the next import of the folder never answered, #473). A single-file import of the `dir2` file must fail, and an unrelated folder must still import. The catalog must hold only `Dir2/a.jpg` and the unrelated file. Detach the image and delete it afterwards. If the call hangs, Lightroom stays stuck on `withWriteAccessDo ... blocked by another write access call` until a normal quit.

## Case-variant file check

On the same kind of volume, run `node tests/e2e/live/import-case-files.mjs <folder on that volume>` in the marked throwaway catalog. It imports `one/A.jpg`, adds `one/a.jpg` beside it, and imports the file alone and its folder: Lightroom's `addPhoto` fails on the second spelling (`failed to import photo`) and `findPhotoByPath` returns `A.jpg` for `a.jpg` even with case sensitivity requested, so both calls must refuse `a.jpg` with `differs only in case` before `addPhoto` and the folder import must still count `A.jpg` in `already_in_catalog` (#470). A fresh folder with `B.jpg` and `b.jpg` imports the first and lists the second in `failed`; importing `src/c.jpg` with `copy_to` set to a folder holding cataloged `C.jpg` fails without copying the file; importing the exact `A.jpg` path again counts it in `already_in_catalog`. The catalog must hold one file per folder. On a case-insensitive volume, importing `Q.jpg` for a catalog `q.jpg`, and a folder holding `q.jpg` renamed to `Q.jpg`, both count in `already_in_catalog`. Detach the image and delete it afterwards; remove the imported photos with `remove_photos_from_catalog` (their empty root folders stay in the catalog).

## Known traps

`node tests/e2e/live/style-summary.mjs` checks the single-photo median on `arw_14bit`, restores its exposure/rating and all other five-star ratings, then times a 200-photo summary (requires `make-batch.mjs` and `import-batch.mjs` first). Issue 387's prerequisite was checked on LrC 15.6 with a fresh synthetic import: protected raw `isExported` was Boolean `false`, `export_photos` exported one JPEG, and the same raw getter returned Boolean `true`. The diagnostic action was private to the temporary probe bundle. The summary intersects exported state with rating, uses SDK numeric keys, and reports settings omitted by the per-group size limit.

- `LrInitPlugin` runs only when Lightroom's window is first activated: after a relaunch that leaves another app in front, no server starts. `setup-catalog.mjs` and `ensureLightroomFrontmost()` activate it.
- "No X detected" and "Enable address lookup?" modals block the UI and make mask creation silently do nothing. Run `dismissBlockingModals()` after every launch and after any AI mask call that finds nothing.
- `get_photo_preview` is stale right after a photo enters Develop and can answer "error loading thumb" after a settings change until you select another photo and back. Use `measureChange` (stable twice before, 3.5 s wait, stable twice after) or a diff shows a false uniform change.
- The develop-settings sqlite row lags until you switch photos. Lightroom can also show a change in the panel and never save it, so verify through history or the flushed row, never the panel.
- Develop zoom changes between photo opens. Use View > Toggle Zoom View for Fit before pixel work.
- Reload Plug-in does not see an added `.lua` file (restart Lightroom), and `mise run plugin:reload` can leave Plug-in Manager open, which blocks clicks: `closePluginManager()`.
- After switching catalogs the plug-in can bind and then drop its sockets after the 10 s no-client timeout: Plug-in Manager, Stop Server, Start Server.
- `import_photos` silently skips RAF and CR3. ARW, CR2, NEF and JPEG import. Imports take about 1.2 s per small JPEG; pass a long `timeoutMs`.
- A Color Range with two PointModels crashes Lightroom and crash-loops the catalog. If it happens, quit Lightroom normally and `restore` a snapshot.
- Take a snapshot (`catalog-snapshot.mjs snapshot <label>`) before any test that writes masks you cannot delete again.
- klaudiush rejects comments in new code, also in JS. Put the reasoning in names and in this README.

## Remove spots (Lightroom Classic 15.6)

`list_spots`, `update_spot` and `delete_spot` use the documented SDK spot calls. Make two Heal spots manually on an owned virtual copy in the marked catalog. List them, set `params: { Opacity: 0.6 }` on index 1, switch photos and list again: both `Opacity` and `opacity` must match, and spot 2 must be unchanged. Delete index 1 with `confirm: true`; use `measureChange` on a spot that heals a visible feature, then verify count 1. An index outside the listed range must change nothing. Compare module, source, selection and active tool before and after success and failure, including a call that opens Remove from Loupe. Remove only the owned copy afterwards.

Live SDK probe: `getAllSpots` works with Remove closed. `getSelectedTool` calls Remove `dust`. A Heal spot reports `HealVersion`, `Masks`, `Method`, `Feather`, `Opacity`, `SourceX`, `OffsetY`, `SourceState`, `SpotType`, `Seed`, and aliases `centerX`, `centerY`, `radius`, `sourceX`, `sourceY`, `opacity`, `sourceState`, `spotType`, `seed`. Nested `Masks` fields are returned verbatim. These fields are SDK output, not a writable schema.

Send the complete fresh `getSelectedSpotParams` table and change only uppercase `Opacity`. A partial `{ opacity: 0.5 }` raised an assertion and cleared both spots on a disposable copy. A complete table changing lowercase `opacity` read back temporarily but reverted after switching photos. Changing only uppercase `Opacity` from 0.5 to 0.6 persisted after switching photos, left the second spot unchanged, and refreshed both aliases to 0.6. Only Heal spot `Opacity` is exposed for editing; other spot parameters remain read-only.

For the combined `get_mask` check, set sliders, a curve and a Point Color swatch on one disposable mask, then omit `kinds` and compare all three results with the set-tool readbacks. Check curves-only omits adjustments/swatches, invalid kinds fail, unknown mask reads no state, and the prior module/selection are restored.

## HDR editing and SDR rendition

Adobe's [Lightroom Classic SDK](https://developer.adobe.com/lightroom-classic/)
documents the following numeric fields under SDK 13.0 in
[`photo:getDevelopSettings()`](https://lrc.mcor.dev/modules/LrPhoto.html#photo:getDevelopSettings)
(SDK reference mirror). [Adobe's HDR guide](https://helpx.adobe.com/lightroom-classic/desktop/process-and-develop-photos/hdr-output.html)
requires still photos and Process Version 3 or later. HDR display also depends
on the display and graphics hardware. Automatic HDR defaults for specific
files do not establish which SDK writes work.

| Control | SDK evidence | MCP support |
|---|---|---|
| Global HDR edit and limit | `HDREditMode`, `HDRMaxValue` | Mode changes other settings. The limit had no measurable JPEG effect. |
| SDR rendition | `SDRBrightness`, `SDRContrast`, `SDRClarity`, `SDRHighlights`, `SDRShadows`, `SDRWhites`, `SDRBlend` | Observed in whole-settings copies only. No verified individual slider writes. |
| Preview on SDR display and Visualize HDR | No corresponding switch documented in that table or [Develop controller reference](https://lrc.mcor.dev/modules/LrDevelopController.html). | Manual UI only. |

[`photo:applyDevelopSettings()`](https://lrc.mcor.dev/modules/LrPhoto.html#photo:applyDevelopSettings)
accepts a table without specifying per-field write behavior. A returned
`getRange` alone proves nothing. On 16.0.1 even an unknown slider can return
−100 to 100. Inspect `getValue` errors separately from saved photo settings.
No individual HDR or SDR rendition key is
enabled for any version or format. HDR merge is a separate operation.

### Live results on macOS, Lightroom Classic 16.0.1 (202611171809)

On the synthetic PNG ramp and CC0 Sony ARW below, Process Version 6
(`15.4`), Develop reported ranges of 0–1 for `HDREditMode`, 1–8 for
`HDRMaxValue`, −100 to 100 for all seven SDR controls and −5 to 5 for
exposure. Turning HDR on changed the saved mode from 0 to 1 **and** populated
the four composite and RGB `ExtendedToneCurvePV2012` curves with
`[0,0,255,255]`. The probe refused to copy either edit. The master JPEGs
changed, but this does not isolate the effect of the mode.

The table gives peak absolute luma change (0–1) from the previous baseline
for fresh 512 px JPEG exports. All 18 whole-settings copies below matched
the master's complete settings immediately and after switching photos.
Peak luma mismatch between each copy and master was zero. Exposure used
`set_develop_settings` in SDR. The other edits used Lightroom's UI with HDR
on. Each row retained preceding edits, with the HDR limit changed last on
the ramp and before the SDR sliders on the ARW.

| Field | Edit | PNG | ARW |
|---|---|---:|---:|
| Exposure2012 | 0.5 → 0 on PNG, 0 → 0.5 on ARW | 0.1098 | 0.1333 |
| HDRMaxValue | 2.3 → 5.7 | 0 | 0 |
| SDRBrightness | 0 → 49 | 0.0824 | 0.0980 |
| SDRContrast | 0 → 51 | 0.0392 | 0.0521 |
| SDRClarity | 0 → 60 | 0.0510 | 0.1074 |
| SDRHighlights | 0 → −56 | 0.1137 | 0.0503 |
| SDRShadows | 0 → 60 | 0.1882 | 0.1177 |
| SDRWhites | 0 → −53 | 0.0196 | 0.0454 |
| SDRBlend (Highlight Sat.) | 0 → 65 | 0.0078 | 0.0331 |

Both limit changes and the ramp's `SDRBlend` change failed the 0.01 effect
threshold. Toggling Preview for SDR Display on both fixtures and Visualize
HDR on the ARW left the saved SDK tables and decoded JPEG RGB unchanged.
These observations do not establish a saved preview switch.

All 58 retained exports were 8-bit baseline JPEGs with an sRGB profile,
including 53 with HDR editing enabled in XMP. Inspection found no MPF,
gain-map XMP, ISO 21496 marker or trailing image. The export session does
not explicitly select HDR output. These checks cover only the JPEG pixels
from this build and these files. HDR output and display brightness remain
unverified.

### Reproduce a single-control check

1. Use an unlocked Mac and an owned, stopped, marked disposable catalog clone
   named `lrmcp-hdr-<unique>.lrcat` in a private directory (mode 0700).
   Set the marker's `catalogPath` and `LIGHTROOM_MCP_ALLOWED_CATALOGS` to
   the exact canonical clone path. Use unused non-default request and response
   ports on both sides and `LIGHTROOM_MCP_TOKEN_PATH` set to the clone
   directory's private `token`. Back up the installed bundle before using
   the isolated test bundle. Verify the window title, PID, open catalog,
   listeners and authenticated `get_catalog_info` path before editing.
2. Import a fresh copy of the kit's `ramp256.png` or CC0 `_DSC0009.ARW`
   directly inside that directory. Record its own ID and absolute path under
   `fixtures.ramp256` or `fixtures.arw_14bit` in the marker. Use Lightroom
   Classic 16.0.1, Version 6 (stored `15.4`), no masks, no presets and no
   automatic sync. The first whole-settings copy can add an empty
   `FilterList`, which fails strict read-back. To prime the disposable
   fixture, make a virtual copy, verify its path, both directions of the
   master link and identical complete settings, then copy all settings
   from that unchanged copy back to the fixture master. Stop if anything
   except a missing `FilterList` becoming `[]` changed. For an SDR rendition
   slider or HDR limit, enable HDR before making the next baseline.
3. Make a fresh virtual copy as the baseline. Change only one control on the
   **fixture master** in Lightroom. Add `"hdrProbe": {"fixture":"ramp256",
   "copyId":123,"control":"SDRBrightness"}` to the marker with the actual
   numeric copy ID and SDK key. First run `Exposure2012` on an SDR fixture
   as a positive control. Repeat from fresh baselines for each field and
   format. Record the UI values and any coupled changes.
4. After `mise run build`, run `node tests/e2e/live/hdr.mjs <owned-PID>`.
   The probe writes settings JSON beside the clone, records export History
   and **overwrites the marked virtual copy** with a full settings copy. It
   checks the fixture digest, format, copy relationship, runtime, control
   values, immediate and post-switch SDK reads and fresh 512 px JPEG exports.
   The full exported settings must match except for the chosen control
   before copying and match exactly at both read-backs. The copy must change
   by more than 0.01 in peak normalized JPEG luma and match the hand-edited
   source within 0.01. Missing control values, additional changes or
   indistinguishable renders are inconclusive.
   Keep those fields disabled. Close the owned instance normally, verify exit,
   restore and compare the bundle backup, then discard the clone.
5. A passing replay establishes only whole-settings behavior on that build
   and fixture. Before adding an individual key, repeat with an isolated
   single-key SDK write, verify untouched settings and rollback, and test
   unsupported versions and formats. Validate HDR output with an HDR-aware
   renderer and suitable display. The probe compares decoded JPEG pixels.
   It requires the observed single-scan 8-bit sRGB layout and rejects
   unexpected APP2 segments, known gain-map XMP markers and appended data.
   This narrow fixture check cannot determine the export mode in general.
   `mise run live:test` exercises the probe offline.

## Comparing temporary edits

Run `node tests/e2e/live/compare-edits.mjs` only with the candidate plug-in
loaded in the marked disposable catalog and no competing edits or exports.
The script imports its own copy of chart80, primes the preview cache, edits
the disposable source and checks measured lightness against the old baseline.
It moves only its own PNG to exercise an offline original and a render failure
after preflight. It restores the PNG, verifies a fresh comparison, aborts
another and checks the plug-in cancellation log and a subsequent clean run.
A failure leaves the disposable source for inspection and prints its path.

Run from both Library Loupe and Develop with an unrelated multi-selection.
Check that module, view mode, sources, selection and source History are
unchanged after each comparison, before the script's final removal of its
disposable source (which uses Library Grid). Stop on a dialog or unexpected
selection. Repeat manually on an existing virtual copy and verify that the
master and sibling copies survive. An AI-masked source must fail before
creating any copy.

For the shared Undo check, use a separate disposable source whose virtual
copy IDs you have recorded. Run one variant, verify removal and record the
two generated copy names. With no intervening edits, inspect the Edit menu.
Only if Undo targets this comparison, undo once and check whether either name
reappears under the master. Record the Lightroom version, menu label and copy
IDs. Remove only verified test copies. Leave an unrelated Undo step untouched.

### Separate rendering investigation

The two render paths in this repository have different guarantees.
`requestJpegThumbnail` returns a cached image without a Develop revision,
so it cannot prove the patch was rendered. `LrExportSession` exports a catalog
photo and records History. A private destination folder only isolates the file.
The comparison uses the latter path on a separate copy for every tile.
No private rendering API is enabled. Before considering a different path,
verify it against a known export in the disposable catalog, including an
immediate second edit, source History, cancellation and cleanup.

The [in-memory rendering investigation](in-memory-rendering.md) separates
the recorded export controls from the private experiment and describes
how to repeat the checks without enabling a new product route.
