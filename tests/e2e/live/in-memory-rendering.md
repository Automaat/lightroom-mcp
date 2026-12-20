# Can Lightroom preview a temporary edit in memory?

**Keep the virtual-copy export for [compare_edits](../../../README.md#comparing-edits).**
No Lightroom version is approved for private rendering. The experiment below
targets macOS Lightroom Classic 16.0.1 build 202611171809 only. There are no
private-render observations yet for any of the four cases in [#616](https://github.com/Automaat/lightroom-mcp/issues/616).
A returned JPEG alone cannot establish which edit it shows or whether
requesting it changed the source.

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
   path (`pwd -P`) under Documents, without aliases such as `/var`. The
   probe compares paths exactly. Clone a verified stopped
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
4. For each trial capture the initial state and check the catalog over MCP,
   then close the owned MCP session to free both sockets. Use the same private
   pair for one authenticated newline-delimited raw request with `id`,
   `hello` (token), `action: "render616"` and `params: {"fixture":"chart"}`
   or `{"fixture":"sky"}`. Keep secrets out of logs. Disconnect and resume
   the isolated MCP session for the final capture. The probe checks build, catalog, marker, path,
   master status and UUID. Never change the production dispatch table.
5. On completion or failure, quit only the owned instance normally, verify
   exit, restore the explicit backup and verify with `diff -rq`. Remove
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
- **Pending edit.** Prime at −1. Capture the initial state and finish the
  MCP checks before dragging. With the raw session prepared, drag the
  Develop exposure slider toward +1 and hold it while requesting the saved
  chart without an override. Record the displayed value and returned saved
  value before releasing. If the task runs only after release or the values
  have already converged, mark pending unobserved. Compare against both
  endpoint references. Record any commit during the probe and the History
  step after release separately. Only the probe snapshots cover the held
  drag. Reconnect MCP and take the final capture after release.
  Also try an immediate read after an
  unverified plug-in write. Count it as pending only with evidence of lag.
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
