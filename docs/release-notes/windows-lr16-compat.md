# Windows import paths and localized process versions

On Windows Lightroom Classic 16.0, `LrFileUtils.exists` can accept a path with
forward slashes while `catalog:addPhoto` rejects that same path. Import now
normalizes `source_path` and `copy_to` to native separators before lookup, copy
and import. Case and Unicode spelling stay unchanged; non-Windows inputs pass
through unchanged.

The Chinese Lightroom UI returns labels such as `版本 6` from
`getProcessVersion`. These are normalized to the public `Version 6` enum for
comparisons and responses, in `set_process_version` and in the Lens Blur
process check. The setter still receives the English SDK enum;
unknown labels fail closed.

On Windows 16.0 only, if the controller accepts the enum but does not change
either the displayed version or the stored process version, the handler can
use `photo:applyDevelopSettings` between the two verified versions: Version 5
(`11.0`) and Version 6 (`15.4`). A photo on Version 1 to 4 never takes this
route, since it needs Lightroom's own settings conversion. It verifies both stored and displayed versions
afterwards. Existing masked-downgrade refusal, active-photo checks and selection
restoration remain in place. The result identifies this route with
`method: "photo_settings_fallback"` and includes the stored before/after versions.
Failed writes are reported as failures, not automatic rollbacks.

The original local patch was exercised on Windows, Chinese Lightroom Classic
16.0: forward-slash import and an unmasked Version 6 → 5 → 6 round trip passed.
This port to current main is covered by mocked SDK regressions; it has not been
reinstalled into Lightroom for a new live test.

Other fixes in the original local snapshot are already covered or superseded
upstream: the 16.0 guarded-mask gate, color-grading fields, and explicit export
previews. This change keeps the upstream explicit preview API and its AI-mask
guards rather than introducing automatic export fallback, which can add History
entries or trigger a blocking AI update dialog.
