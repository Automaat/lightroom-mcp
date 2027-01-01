// Batch export/import render files and can run for minutes; the default
// timeout would report a spurious failure mid-export. See issue #128.
// apply_develop_preset and copy_develop_settings recompute AI masks per photo,
// 15-20 s each when Lightroom computes them from scratch (issue #501).
const LONG_RUNNING_FLOOR_MS = 300_000;
// Bulk metadata writes run in chunks of 50 photos with a yield between them
// (CatalogWrite.lua). Up to 1000 photos per call, each chunk also queuing XMP
// sidecar writes when "Automatically write changes into XMP" is on, so give
// them longer than a read before giving up and asking the plug-in to stop.
export const BULK_WRITE_FLOOR_MS = 120_000;

/** Per-action plug-in response timeouts; others use the request timeout. */
export function actionTimeoutsMs(requestTimeoutMs: number, pingTimeoutMs: number): Record<string, number> {
  const longRunning = Math.max(LONG_RUNNING_FLOOR_MS, requestTimeoutMs);
  const bulkWrite = Math.max(BULK_WRITE_FLOOR_MS, requestTimeoutMs);
  return {
    audit_catalog: Math.max(30_000, requestTimeoutMs),
    get_photo_previews: 30_000,
    get_culling_board: 30_000,
    build_smart_previews: longRunning,
    remove_smart_previews: longRunning,
    rotate_photos: bulkWrite,
    set_keywords: bulkWrite,
    set_location: bulkWrite,
    set_gps: bulkWrite,
    set_metadata: bulkWrite,
    save_xmp_metadata: longRunning,
    apply_metadata_preset: bulkWrite,
    export_photos: longRunning,
    export_photo_metadata: longRunning,
    export_develop_settings: longRunning,
    import_photos: longRunning,
    set_process_version: longRunning,
    set_upright_guides: longRunning,
    set_lens_blur: longRunning,
    update_ai_settings: longRunning,
    preview_batch: bulkWrite,
    approve_batch: longRunning,
    apply_denoise: longRunning,
    reset_develop_adjustments: longRunning,
    compare_edits: longRunning,
    create_virtual_copies: longRunning,
    apply_auto_adjustments: longRunning,
    apply_develop_preset: longRunning,
    copy_develop_settings: longRunning,
    resume_operation: longRunning,
    match_photo_style: longRunning,
    create_mask: longRunning,
    create_mask_batch: longRunning,
    combine_mask: longRunning,
    remove_photos_from_catalog: longRunning,
    ping: pingTimeoutMs,
  };
}
