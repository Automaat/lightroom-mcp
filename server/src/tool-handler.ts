import { mkdir, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";
import { UnknownOutcomeError, type CallOptions, type Dispatcher } from "./dispatcher.js";
import { validateToolArgs, validateImmichLookup } from "./validate-args.js";
import { createDuplicateFinder, type DuplicateGroupArgs } from "./duplicate-groups.js";
import { getPhotoStats, type PhotoStatsArgs } from "./photo-stats.js";
import { cropPreview, regionRenderArgs, type PreviewArgs } from "./preview-region.js";
import { PREVIEW_SIZES } from "./preview-sizes.js";
import { checkedDevelopWrite } from "./tool-contracts.js";
import { contactSheet } from "./contact-sheet.js";
import { comparisonFrames, type ComparisonRequest, type ComparisonResult } from "./comparison.js";
import { readReference } from "./reference-jpeg.js";
import { measureReference, proposeEdit } from "./reference-match.js";
import { suggestCorrections, type CorrectionRequest } from "./corrections.js";

export interface ToolHandlerDeps {
  dispatcher: Pick<Dispatcher, "call">;
  connectionGeneration?: () => number;
  isReady: () => boolean;
  notReadyMessage?: () => string;
  settleReadiness?: () => Promise<void>;
}

interface TextBlock {
  type: "text";
  text: string;
}

interface ImageBlock {
  type: "image";
  data: string;
  mimeType: string;
}

export interface ToolResponse {
  // The first block is always text, so callers can read content[0].text.
  content: [TextBlock, ...(TextBlock | ImageBlock)[]];
  isError?: boolean;
  outcomeUnknown?: boolean;
  [key: string]: unknown;
}

interface ImagePayload {
  image: { data: string; mime_type: string };
  [key: string]: unknown;
}

function isImagePayload(result: unknown): result is ImagePayload {
  if (typeof result !== "object" || result === null || !("image" in result)) return false;
  const { image } = result;
  return typeof image === "object" && image !== null
    && "data" in image && typeof image.data === "string"
    && "mime_type" in image && typeof image.mime_type === "string";
}

// A plugin result carrying `image` (get_photo_preview) becomes an MCP image
// block. The rest of the result still comes first as JSON text, as for every
// other tool, without the base64 data repeated in it.
function successContent(result: unknown): ToolResponse["content"] {
  if (typeof result === "object" && result !== null && "previews" in result
    && Array.isArray(result.previews)) {
    const images: Array<ToolResponse["content"][number]> = [];
    const previews = result.previews.map((preview: unknown) => {
      if (!isImagePayload(preview)) return preview;
      const { image, ...rest } = preview;
      images.push({ type: "image", data: image.data, mimeType: image.mime_type });
      return { ...rest, image_index: images.length };
    });
    return [{ type: "text", text: JSON.stringify({ ...result, previews }) }, ...images];
  }
  if (isImagePayload(result)) {
    const { image, ...rest } = result;
    return [
      { type: "text", text: JSON.stringify(rest) },
      { type: "image", data: image.data, mimeType: image.mime_type },
    ];
  }
  return [{ type: "text", text: JSON.stringify(result) }];
}

export const SAVE_TO_TOOLS: ReadonlySet<string> = new Set(["get_photo_preview", "get_photo_previews"]);

function saveFolder(raw: string): string {
  const expanded = raw === "~" || raw.startsWith("~/") ? path.join(homedir(), raw.slice(1)) : raw;
  if (!path.isAbsolute(expanded)) throw new Error("save_to must be an absolute folder path (~/ is expanded)");
  return expanded;
}

// Never overwrites: a second preview of the same photo and size gets -2, -3...
async function writeNewFile(folder: string, base: string, data: Buffer): Promise<string> {
  for (let n = 1; n < 1000; n++) {
    const file = path.join(folder, n === 1 ? `${base}.jpg` : `${base}-${n}.jpg`);
    try {
      await writeFile(file, data, { flag: "wx" });
      return file;
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw e;
    }
  }
  throw new Error(`save_to already holds 999 files named ${base}`);
}

// Writes each preview image into the folder and puts its path in place of the
// image, so previews measured offline cost no image tokens.
async function savePreviews(result: unknown, folder: string): Promise<unknown> {
  await mkdir(folder, { recursive: true });
  const save = async (preview: unknown): Promise<unknown> => {
    if (!isImagePayload(preview)) return preview;
    const { image, ...rest } = preview;
    const base = `${String(rest.photo_id ?? "contact-sheet")}-${String(rest.width)}x${String(rest.height)}`;
    return { ...rest, path: await writeNewFile(folder, base, Buffer.from(image.data, "base64")) };
  };
  if (typeof result === "object" && result !== null && "previews" in result && Array.isArray(result.previews)) {
    const previews: unknown[] = [];
    // One file that cannot be written fails only its preview, so the paths of
    // the files already written are still returned.
    for (const preview of result.previews) {
      try {
        previews.push(await save(preview));
      } catch (e) {
        const { image: _image, ...rest } = preview as { image?: unknown };
        previews.push({ ...rest, error: `save_to: ${e instanceof Error ? e.message : String(e)}` });
      }
    }
    return { ...result, previews };
  }
  return save(result);
}

export const NOT_CONNECTED_MESSAGE =
  "Lightroom plugin not connected. Bring Lightroom to the front or click 'Start Server' in Plug-in Manager.";

export const NOT_CONNECTED_DETAILS =
  "Lightroom plugin not connected. If Lightroom is already open, bring its window to the front once: " +
  "Lightroom starts plug-ins only after its window is first activated, so a Lightroom launched hidden or " +
  "in the background has not started the server yet. Otherwise open Lightroom and click 'Start Server' " +
  "in Plug-in Manager.";

export function createCallToolHandler(deps: ToolHandlerDeps) {
  const findDuplicateGroups = createDuplicateFinder(async (id, remaining, options) => {
    const response = await deps.dispatcher.call("find_duplicate_groups", { photo_ids: [id] }, remaining, options);
    if (response.error) throw new Error(response.error);
    return response.result;
  }, deps.connectionGeneration);
  return async (name: string, args: unknown, options?: CallOptions): Promise<ToolResponse> => {
    // The stdio client owns remote search. Only mapped paths cross the broker.
    const invalid = name === "search_immich" ? validateImmichLookup(args) : validateToolArgs(name, args);
    if (invalid) {
      return {
        content: [{ type: "text", text: invalid }],
        isError: true,
      };
    }

    await deps.settleReadiness?.();

    if (!deps.isReady()) {
      return {
        content: [{ type: "text", text: deps.notReadyMessage?.() ?? NOT_CONNECTED_MESSAGE }],
        isError: true,
      };
    }

    try {
      let saveTo: string | undefined;
      if (name === "search_visual_index") {
        const { filters, offset } = args as { filters?: object; offset?: number };
        args = { ...filters, offset, limit: 500, include_revision: true };
      }
      if (SAVE_TO_TOOLS.has(name) && typeof args === "object" && args !== null && "save_to" in args) {
        const { save_to: folder, ...rest } = args as Record<string, unknown>;
        saveTo = saveFolder(String(folder));
        args = rest;
      }
      let sheetIds: (string | number)[] | undefined;
      if (name === "get_culling_board") {
        sheetIds = (args as { photo_ids: (string | number)[] }).photo_ids;
      }
      if (name === "get_photo_previews") {
        const { contact_sheet, ...batch } = args as { contact_sheet?: boolean; photo_ids: (string | number)[] };
        if (contact_sheet) sheetIds = batch.photo_ids;
        args = batch;
      }
      if (name === "get_photo_preview") {
        const previewArgs = args as { photo_id: number | string; size?: number | keyof typeof PREVIEW_SIZES };
        if (typeof previewArgs.size === "string") {
          args = { ...previewArgs, size: PREVIEW_SIZES[previewArgs.size] };
        }
      }
      if (name === "find_duplicate_groups" && !(args as DuplicateGroupArgs).local_focus) {
        return { content: successContent(await findDuplicateGroups(args as DuplicateGroupArgs, options)) };
      }
      if (name === "get_photo_stats") {
        return { content: successContent(await getPhotoStats(deps.dispatcher, args as PhotoStatsArgs, options)) };
      }
      if (name === "compare_edits") {
        const { regions, reference_path, ...request } = args as ComparisonRequest & {
          regions?: PhotoStatsArgs["regions"]; reference_path?: string;
        };
        const reference = reference_path ? measureReference(await readReference(reference_path), regions) : undefined;
        if (options?.signal?.aborted) throw new Error("Request cancelled");
        const params = reference ? { ...request, reference: true } : request;
        const { error, result } = await deps.dispatcher.call(name, params, undefined, options);
        if (error) throw new Error(error);
        const comparison = result as ComparisonResult;
        const { previews, requested_photo_id: _requested, ...report } = comparison;
        if (!previews.length) return { content: successContent(report) };
        const labels = ["Baseline", ...(request.variants ?? []).map(v => v.label)];
        const { remaining_ids: remaining_labels, ...sheet } = contactSheet(
          { previews, complete: report.complete }, labels, { regions, reference },
        );
        const complete = report.complete && sheet.tiles.every(tile => !tile.error);
        const baseline = sheet.tiles[0];
        const proposal = complete && "minus_reference" in baseline && baseline.minus_reference
          ? proposeEdit(baseline.minus_reference.frame, report.baseline_settings ?? {}) : null;
        // Older broker followers forward unknown result fields to clients.
        const frames = options?.includeComparison ? comparisonFrames(request, comparison, sheet.tiles) : undefined;
        return { ...(frames && { comparison: frames }), content: successContent({
          ...report, ...sheet, regions, remaining_labels, complete,
          ...(reference && {
            reference, proposal,
            guidance: "Whole-frame heuristic only. Compare the proposal as a variant. Check clipping and regions. Apply only an approved rendered tile separately with expected_revision.",
          }),
        }) };
      }
      const region = name === "get_photo_preview" ? (args as PreviewArgs).region : undefined;
      // Older plug-ins must see neither items nor photo_id on a checked
      // request, otherwise even a dry run would write the catalog.
      if (name === "set_develop_settings" && checkedDevelopWrite(args as Record<string, unknown>)) {
        const { operation_id, ...checked } = args as Record<string, unknown>;
        args = { operation_id, checked };
      }
      // An older plug-in would ignore the copy guard. Hide both confirm and
      // photo_ids so it refuses the request before touching the catalog.
      if (name === "remove_photos_from_catalog" && (args as Record<string, unknown>).virtual_copies_only === true) {
        args = { checked: args };
      }
      // Older plug-ins ignore extra arguments on writes. Use a distinct wire
      // action so they cannot silently execute an unjournaled batch.
      if ((name === "apply_develop_preset" || name === "copy_develop_settings")
        && typeof args === "object" && args !== null && "idempotency_key" in args) {
        args = { ...args, batch_action: name };
        name = "resume_operation";
      }
      const params = region ? regionRenderArgs(args as PreviewArgs) : args;
      const resp = options
        ? await deps.dispatcher.call(name, params, undefined, options)
        : await deps.dispatcher.call(name, params);
      if (resp.error) {
        return {
          content: [{ type: "text", text: `Error: ${resp.error}` }],
          isError: true,
        };
      }
      if ((region || sheetIds || name === "suggest_corrections") && options?.signal?.aborted) throw new Error("Request cancelled");
      if (name === "suggest_corrections") {
        return { content: successContent(suggestCorrections(resp.result, args as CorrectionRequest)) };
      }
      const rendered = sheetIds ? contactSheet(resp.result, sheetIds)
        : region ? cropPreview(resp.result, region) : resp.result;
      return { content: successContent(saveTo ? await savePreviews(rendered, saveTo) : rendered) };
    } catch (e) {
      return {
        content: [{ type: "text", text: e instanceof Error ? e.message : String(e) }],
        ...(e instanceof UnknownOutcomeError ? { outcomeUnknown: true } : {}),
        isError: true,
      };
    }
  };
}
