# Can Lightroom preview a temporary edit in memory?

**Keep the virtual-copy export for [compare_edits](../../../README.md#comparing-edits).**
On macOS Lightroom Classic 16.0.1 build 202611171809, the private probe
returned **no JPEG** for any of the four cases in [#616](https://github.com/Automaat/lightroom-mcp/issues/616).
Even with an available final-quality negative, rendering failed. No version
is approved for this path. Keep private calls out of the shipped plug-in.

## What the interfaces guarantee

- [Adobe's Classic SDK](https://developer.adobe.com/lightroom-classic/) documents
  [LrPhoto](https://lrc.mcor.dev/modules/LrPhoto.html) settings reads and
  `requestJpegThumbnail` (SDK 5.0+). The latter accepts minimum dimensions
  and a callback. It has no argument for a trial settings table and returns
  no edit revision with the bytes. Keep `get_photo_preview` on the cache by
  default with unknown freshness. Never substitute it for a failed comparison.
- [LrExportSession](https://lrc.mcor.dev/modules/LrExportSession.html) takes
  catalog photos and export settings. [waitForRender](https://lrc.mcor.dev/modules/LrExportRendition.html)
  returns a path on success. A private destination does not prevent an
  Export step. Direct preview export remains explicit and refuses AI masks.
  Comparison requires write access and Classic 14.3+ for copy cleanup. It
  refuses pending plug-in revisions, AI masks and missing originals. Each
  tile gets a separate verified copy, including the baseline. Check cleanup
  and view restoration even on errors.
- Lightroom Agent at [4c0906b](https://github.com/fadedDexofan/lightroom-agent/blob/4c0906b1814abbd5a3e391878c74cfcf0b7bc0a6/docs/reference.md#L10-L11)
  describes committing the pending slider edit before rendering. It reports
  that Classic 16.0.1 can lose a previously available negative as the user
  opens other photos, and that Lightroom can populate defaults after a miss.
  [Its acquisition code](https://github.com/fadedDexofan/lightroom-agent/blob/4c0906b1814abbd5a3e391878c74cfcf0b7bc0a6/plugin/LightroomAgent.lrplugin/develop/PrivateNegative.lua#L10-L26)
  reaches through a thumbnail request to `requestSet:loadNegativeInfo` and
  checks final quality. [Its renderer](https://github.com/fadedDexofan/lightroom-agent/blob/4c0906b1814abbd5a3e391878c74cfcf0b7bc0a6/plugin/LightroomAgent.lrplugin/export/HandlerPreview.lua#L136-L197)
  converts merged settings to parameters and calls `renderToJPEGBlob` with
  orientation. These internals have no documented compatibility, freshness
  or side-effect contract in the SDK above. [Saved renders](https://github.com/fadedDexofan/lightroom-agent/blob/4c0906b1814abbd5a3e391878c74cfcf0b7bc0a6/plugin/LightroomAgent.lrplugin/export/HandlerExport.lua#L936-L983)
  can retry in Develop and request a copy. Auto Tone and profiles can require
  a copy from the start. A successful tool call can therefore conceal a
  private miss. Committing a pending edit would also change the experiment.

## Existing controls

[PR #657](https://github.com/Automaat/lightroom-mcp/pull/657) records the
following on that Mac build at [74625a2](https://github.com/Automaat/lightroom-mcp/blob/74625a2c517eb62996525e649b23c867bb43a7c0/tests/e2e/live/compare-edits.mjs#L32-L84).
These results cover the public routes only.

| Case | Pixels | Catalog and History |
| --- | --- | --- |
| Saved edit | A 512 px cache request returned 960 × 768. Explicit export after an edit returned 512 × 410. Replaying a comparison tile matched whole-frame and region measurements. | Cache added no History. Direct export added an Export step to its disposable copy. Comparing a virtual copy preserved the master, sibling, source edits and their three History lists. |
| Immediately after a **verified** write | After priming the cache and saving Exposure2012 at +0.5, the exported chart center was lighter than the old baseline. The −1 and +1 tiles bracketed it. | The script checked source settings, selection and copy cleanup. The run reported source History preserved. It did not establish a pending slider state. |
| Computed Sky mask | Comparison refused, no tile. | No leftover copy. No separate before/after History trace reported for this case. |
| Missing original | Moving the disposable PNG caused refusal. Restoring it allowed a retry. | The script checked settings, copy IDs and selection. No separate History trace reported for this case. |

Undo ownership was ambiguous. Do not infer an empty Undo stack from copy
removal. Neither an in-memory MCP test client nor a simulated SDK tests
Lightroom's negative or its lifetime.

## Live results for #616

We ran [the probe at 7f72e8f](https://github.com/Automaat/lightroom-mcp/blob/7f72e8f877a65d2d64d17e1b0317b93412f522f3/tests/e2e/live/RenderProbe.lua)
in a marked disposable catalog on the build above. Of 23 attempts including
repeats, six returned `no_negative` at acquisition. The other 17 passed the
quality and parameter checks, then `AgCRContext:renderToJPEGBlob` raised
`dng_error_unknown`. All 23 thumbnail requests finished by callback. It sometimes
reported `error loading thumb` separately. Render errors also occurred
with successful callbacks. Times below include the local request round trip.

| Case | Private result | Catalog and History |
| --- | --- | --- |
| Saved chart and unmasked ARW | Before visiting Develop, the unselected chart at 0 had no negative (280 ms). Active in Develop it hit the render error (251 ms). At verified +0.5, saved, trial −1, trial +1 and saved again all hit the render error on both files (238–246 ms). | The chart stayed at one Import step until setup. Both files kept their two steps after setup. Neither trial persisted. |
| Pending chart edit | During SDK tracking the controller read +1 on both sides of the probe. Both saved reads and the render input were −1. The render error took 262 ms round trip, 22 ms inside tracking. No pixels to distinguish the endpoints. | The probe snapshots matched. After releasing tracking, History grew from 5 to 6 by one Exposure step. The no-probe control went from 3 to 4 with the same step. Both settled at +1 with the same stored settings row. |
| ARW with Sky mask | Global +0.5, local exposure −1, one computed mask with a digest. Render error active in Develop (238 ms), no negative with the chart selected in Library (626 ms). | Same digest, settings and four History entries. `compare_edits` refused the AI mask. |
| Missing chart, no Smart Preview | At +0.5, render error online (240 ms), no negative offline in Develop or with the ARW selected in Library (242/249 ms), render error on restoring the original (244 ms). | Seven History steps throughout. Comparison refused the missing original. On a repeat the filesystem check showed offline immediately while Lightroom's availability hint caught up on the delayed read. |

Across these trials the saved settings fingerprints, edit counts, last edit
times and export flags matched inside each probe. Trials without tracking and
idle controls preserved selection, module, sources, copy IDs, settings and
History on immediate and delayed reads. After switching away, the two
database reads agreed. The tracked edit committed on release. These checks
cannot establish the effect of a successful render or what Undo would do.

### Pixel controls

- On separate disposable chart copies, two 512 × 410 exports at each of
  −1, +0.5 and +1 matched pixel for pixel within each pair. The master's
  settings and History stayed unchanged. From −1 to +0.5 the maximum and
  mean absolute RGB differences were 183 and 60.88 on a 0–255 scale.
  From +0.5 to +1 they were 57 and 20.54. Center-half luminance increased
  by 0.23091 and 0.08530 respectively on a 0–1 scale.
- We repeated the tracking control and probe, reading the Library cache
  before tracking and after release. Both runs gave the same 1000 × 800
  pixels at −1 and the same pixels at +1. Between endpoints, maximum and
  mean absolute RGB differences were 210 and 81.55, and center-half
  luminance rose by 0.31651. These reads bracket the pending interval.
- We repeated probes between cache reads after switching modules. On the
  saved chart, before and after pixels matched at 1000 × 800 in Library
  and 320 × 256 in Develop. With the original moved aside, the 1000 × 800
  cache also matched the online and restored reads, even though no negative
  was available. All six sibling copies kept their stored rows and History.
- The first four cache calls around the Sky probe failed with
  `error loading thumb`. On retry, Library returned 6000 × 4000 and Develop
  320 × 213 for the same 512 px request. Within each module, the maximum
  absolute RGB difference was zero, including the top and bottom 10% bands.
  We did not export the AI photo. A stable cache cannot prove freshness.

### First cold attempt and control

Keep the first run at `71214d8` separate. On a freshly imported, unselected
chart in Library, the old probe stopped at acquisition with `cleanup_failed`.
It assumed the request supported cancellation. The corrected probe keeps
the request alive until callback delivery when cancellation is unavailable.
The settings fingerprint matched inside that first attempt, then changed
from `70619f8b` to `b8ba0b39` on the next read and stayed there after 5 s.
The stored row hash changed from `5812dfad` to `8d49df55` (prefixes).
Exposure and edit count stayed at zero, the export flag stayed false and
History retained just Import.

After restarting, we imported a byte-identical chart under a new name,
selected the ARW in Library and repeated the reads without a probe.
At the initial read, 15 s later, after another 280 ms and again 5 s later,
both hashes stayed at their original values with one Import step. This
single control in a new session cannot isolate the cause of the earlier
change. The corrected probe ran on the already initialized chart.

## Disposable experiment

[RenderProbe.lua](RenderProbe.lua) is outside the release bundle. It makes
one attempt with a 512 px edge, 8-bit sRGB and quality 85. It never opens
Develop, commits sliders, exports, creates copies or uses thumbnail callback
pixels. Run the [mock specs](../../../plugin/spec/RenderProbe_spec.lua) with
`mise run lua:test`. They check the guard, inputs and release paths only.

1. Require an unlocked Mac, an exclusive test slot, no running Lightroom and
   no competing bridge on either of two newly chosen, unused non-default
   ports. Back up the installed bundle outside the temporary directory.
   Work only in a new private absolute directory ending in
   `/lrmcp-616-` plus a random alphanumeric suffix. Use the physical ASCII
   path (`pwd -P`), preferably under `~/.cache` to avoid Documents access
   prompts, without aliases such as `/var`. Back up Lightroom preferences
   before launching the clone. The probe compares paths exactly.
   Clone a verified stopped
   throwaway catalog as `render616.lrcat` with its matching `.lrcat-data`.
   Require the seed marker's exact catalog path, no lock and no nonempty
   WAL. Rewrite the clone's `lrmcp-live-catalog.json` with its exact
   `catalogPath`. Do not reuse seed photo IDs or files.
2. In a **scratch copy only** of `PluginInfoProvider.lua`, replace the body
   of `readPortPrefs()` with a return of the two chosen integer ports in
   request, response order. Saved preferences override the defaults. Leave
   Plug-in Manager port fields untouched so test values never persist.
   Replace the body of `tokenDir()` with a return of the absolute private
   clone directory ROOT. This puts the token at `ROOT/lightroom-mcp/token`.
   Copy the probe into that scratch bundle. Add one entry to the scratch
   `DISPATCH` table, substituting the fixed clone directory for ROOT
   (`render616 = require('RenderProbe')('ROOT'),`). Keep it off MCP.
   Install that copy before launch. Give the isolated server the matching
   `LIGHTROOM_MCP_REQUEST_PORT`, `LIGHTROOM_MCP_RESPONSE_PORT`,
   `LIGHTROOM_MCP_TOKEN_PATH` and the exact catalog file as
   `LIGHTROOM_MCP_ALLOWED_CATALOGS`.
3. Launch only the clone. Before every mutation and probe, verify unlock,
   owned PID, window title, sole open catalog and both listeners via
   `lsof`, marker and authenticated MCP `get_catalog_info.path` against
   that file. Stop on mismatch or a dialog. Import new regular copies of
   synthetic chart80 and CC0 [arw_14bit](manifest.json) directly under ROOT
   as `chart.png` and `sky.ARW`. Verify paths, IDs and UUIDs with
   `get_photo_metadata` using `include_path` and `include_revision`. Add
   `"render616":{"chart":{"id":7,"uuid":"…"},"sky":{"id":8,"uuid":"…"}}`
   to the clone marker using the actual identities.
4. For each trial capture the initial state and check the catalog over MCP.
   Use one isolated pair of [PluginSocket](../../../server/src/plugin-socket.ts)
   connections with a shared [Dispatcher](../../../server/src/dispatcher.ts)
   for both the test MCP server and the raw request. Never open a second
   client on these ports. The dispatcher sends one authenticated line with `id`,
   `hello` (token), `action: "render616"` and `params: {"fixture":"chart"}`
   or `{"fixture":"sky"}`. Keep secrets out of logs. Capture the final
   state over MCP. The probe checks build, catalog, marker, path,
   master status and UUID. Never change the production dispatch table.
5. On completion or failure, quit only the owned instance normally, verify
   exit, restore the explicit backup and verify with `diff -rq`. Restore
   the original preferences and compare with the saved values. Remove
   only owned test artifacts. Stop on cleanup failure.

### Measurement protocol

For each row, record build, fixture, module, cold/warm state, requested and
saved exposure, outcome, dimensions, pixel deltas, before/after state and
History, and elapsed time. Run one control with the same setup and delay
without the probe to detect changes from Lightroom itself.

- Capture module, sources, selection, active photo, copy IDs, settings, masks,
  availability and [developHistory](lib/catalog-db.mjs) for source and siblings
  before and after each trial. Compare the returned `before` and `after`
  fingerprints, edit fields and export flag. Repeat after 5 s, then switch to
  another owned fixture and read `storedSettingsRow` and History twice until
  stable. Record delayed changes separately. Never switch while measuring a
  pending edit. Keep setup edits and reference exports outside the interval.
- For a `candidate` outcome, decode the `jpeg` field with
  [decodeJpegBase64](lib/preview.mjs). Verify reported and
  decoded sizes and orientation. For matching dimensions, record max absolute
  RGB difference over every pixel, mean absolute RGB difference and signed
  center-half luminance change via `regionDeltas` with bounds 0.25–0.75 on
  both axes. Compare against two independent 512 px `render: "export"`
  references on separate verified disposable copies with the same saved or
  trial settings. Measure reference-to-reference variation first. Keep
  mismatches visible, including dimensions. Never resize or score a miss
  as zero difference. Treat cleanup failures as a stop.
- **Saved and trial edits.** Request the chart before visiting Develop and
  again with the chart active there. Save +0.5 with verification. Request
  saved settings, then add `exposure: -1` and `exposure: 1` separately to
  the probe parameters, then repeat saved settings. Compare all four with
  their respective controls. The final saved image must not inherit a trial.
- **Pending edit.** Prime the chart at −1 in Develop. Capture initial state.
  In a scratch-only handler, verify the active master and module, then use
  [LrDevelopController](https://lrc.mcor.dev/modules/LrDevelopController.html)
  to call `startTracking("Exposure2012")` and `setValue("Exposure2012", 1)`.
  Within the same task read `getValue`, invoke the bound probe on the chart
  without an override, and read `getValue` again. Use `LrTasks.pcall` so
  cleanup can verify the target and call `stopTracking(false)` even on
  error. Only these reads and the probe snapshots cover the held interval.
  If the values have converged, mark pending unobserved. Take the final MCP
  and History captures after release. For the control, substitute a single
  saved settings read for the probe. Compare with both endpoint references.
- **AI.** On the ARW compute a Sky mask, apply a visible local exposure
  change and verify the digest and mask state. Capture cache pixels after
  settling before and after the probe. Compare the sky and foreground
  separately. Record the guarded comparison refusal outside the interval.
  Never force an AI export. This row can reveal drift or side effects.
  Without an independent reference, even a cache match leaves AI rendering
  unverified. Keep refusing comparisons on AI-masked photos.
- **Missing original.** With no Smart Preview, save an online reference,
  then move only the owned chart file aside and verify offline status.
  Probe before and after leaving Develop. Compare any returned pixels
  against the online reference and record the refusal from `compare_edits`
  separately. Restore the exact file in cleanup after verifying ownership
  and an empty destination. Recheck availability and retry online.

A miss, an unexplained pixel or state difference, or an unobserved case
leaves the private route unverified. Keep the existing guarded behavior.
