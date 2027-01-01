import { Ajv, type ValidateFunction } from "ajv";
import type { PreviewArgs } from "./preview-region.js";
import type { PhotoStatsArgs } from "./photo-stats.js";
import {
  deleteMasksValidationSchema,
  developSettingKeysValidationSchema,
  developSettingsValidationSchema,
  exportSettingsValidationSchema,
  POINT_CURVE_SETTING_KEYS,
  TOOL_CONTRACTS,
} from "./tool-contracts.js";
import { PREVIEW_SIZE_ERROR } from "./preview-sizes.js";

/**
 * The tool contracts publish a JSON Schema per tool, but nothing enforced it:
 * malformed arguments travelled to Lightroom and came back as raw Lua errors
 * ("attempt to concatenate field 'photo_id'"), and a typo'd filter name was
 * accepted in silence, quietly turning a filtered search into a full-catalog
 * scan. Validate here so a bad call fails immediately, with a message naming
 * the offending field.
 */
// strictNumbers refuses NaN and Infinity (JSON 1e400 parses to Infinity) in
// every number field, so no schema needs a Number.MAX_VALUE maximum for it.
const ajv = new Ajv({ strict: false, strictNumbers: true, allErrors: true });

const lookup = ajv.compile({
  type: "object", additionalProperties: false, required: ["catalog_id", "paths"],
  properties: {
    catalog_id: { type: "string", pattern: "^[0-9a-f]{64}$" },
    paths: { type: "array", maxItems: 100, items: { type: "string", minLength: 1, maxLength: 4096 } },
  },
});

export function validateImmichLookup(args: unknown): string | null {
  return lookup(args) ? null : "Invalid local Immich lookup";
}

const validators = new Map<string, ValidateFunction>(
  TOOL_CONTRACTS.map((contract) => {
    // Published schemas share values; dispatch still enforces each key's type.
    const settings = contract.name === "set_develop_settings"
      ? developSettingsValidationSchema
      : ["copy_develop_settings", "create_develop_preset"].includes(contract.name)
        ? { ...(contract.inputSchema.properties?.settings as object), ...developSettingKeysValidationSchema }
        : contract.name === "export_photos"
          ? exportSettingsValidationSchema
          : null;
    const properties: Record<string, object> = { ...contract.inputSchema.properties, ...(settings ? { settings } : {}) };
    if (contract.name === "create_develop_preset") properties.values = developSettingsValidationSchema;
    if (contract.name === "set_develop_settings" || contract.name === "preview_batch" || contract.name === "compare_edits") {
      const key = contract.name === "compare_edits" ? "variants" : "items";
      const items = properties[key] as { items: { properties: object } };
      properties[key] = {
        ...items,
        items: { ...items.items, properties: { ...items.items.properties, settings: developSettingsValidationSchema } },
      };
    }
    const schema = contract.name === "delete_masks"
      ? { ...contract.inputSchema, ...deleteMasksValidationSchema }
      : settings || contract.name === "preview_batch" || contract.name === "compare_edits"
        ? { ...contract.inputSchema, properties }
        : contract.inputSchema;
    return [contract.name, ajv.compile(schema)];
  }),
);

type Problem = { field: string; what: string };

function problemOf(error: { instancePath?: string; message?: string; params?: unknown }): Problem {
  const field = error.instancePath ? error.instancePath.replace(/^\//, "").replace(/\//g, ".") : "";
  const params = error.params as { additionalProperty?: string; type?: string[] } | undefined;
  const extra = params?.additionalProperty;
  if (extra) return { field, what: field ? `has unknown property "${extra}"` : `unknown property "${extra}"` };
  const what = Array.isArray(params?.type)
    ? `must be ${params.type.join(" or ")}`
    : error.message ?? "is invalid";
  return { field, what };
}

const POINT_CURVE_KEYS = new Set<string>(POINT_CURVE_SETTING_KEYS);
const ODD_CURVE = "must hold an even number of values (x, y pairs)";

function valueAt(args: unknown, instancePath: string): unknown {
  let value = args;
  for (const segment of instancePath.split("/").slice(1)) {
    if (!value || typeof value !== "object") return undefined;
    value = (value as Record<string, unknown>)[segment];
  }
  return value;
}

// An odd-length point curve fails every even-length alternative of the
// validation schema, one "must NOT have fewer than N items" per pair count.
function isOddPointCurve(args: unknown, instancePath: string): boolean {
  const key = instancePath.slice(instancePath.lastIndexOf("/") + 1);
  if (!POINT_CURVE_KEYS.has(key)) return false;
  const value = valueAt(args, instancePath);
  return Array.isArray(value) && value.length % 2 === 1;
}

const textOf = (field: string, what: string) => (field ? `${field} ${what}` : what);

// One problem repeated across array items (1,000 brush points given in pixels
// instead of 0 to 1) used to yield one message per item, tens of thousands of
// characters. Every distinct problem is still listed; one repeated in more
// than LISTED_REPEATS items is named once with its count and first fields.
const LISTED_REPEATS = 3;

function summarize(problems: Problem[]): string[] {
  const groups = new Map<string, { pattern: string; what: string; fields: Set<string> }>();
  for (const { field, what } of problems) {
    const pattern = field.replace(/(^|\.)\d+(?=\.|$)/g, "$1*");
    const key = `${pattern}\u0000${what}`;
    const group = groups.get(key) ?? { pattern, what, fields: new Set<string>() };
    group.fields.add(field);
    groups.set(key, group);
  }
  return [...groups.values()].flatMap(({ pattern, what, fields }) => {
    const listed = [...fields];
    if (listed.length <= LISTED_REPEATS) return listed.map(field => textOf(field, what));
    const first = listed.slice(0, LISTED_REPEATS).join(", ");
    return [`${textOf(pattern, what)} in ${listed.length} items (first: ${first})`];
  });
}

function maskSelectorProblem(args: unknown): string | null {
  if (!args || typeof args !== "object" || Array.isArray(args)) return null;
  const values = args as Record<string, unknown>;
  for (const [field, type] of [["parts", "people"], ["combine_parts", "people"], ["categories", "landscape"]]) {
    if (values[field] !== undefined && values.type !== type) return `${field} requires type ${type}`;
  }
  if (values.type === "people" || values.type === "landscape") {
    if (values.adjustments !== undefined) return "adjustments is not supported for people or landscape";
    const field = values.type === "people" ? "parts" : "categories";
    if (values[field] === undefined) return `${field} is required for type ${values.type}`;
  }
  return null;
}

/**
 * Returns null for valid arguments, or a message naming invalid fields.
 * Unknown tool names pass through so the dispatcher keeps reporting them.
 */
export function validateToolArgs(name: string, args: unknown): string | null {
  const validate = validators.get(name);
  if (!validate) return null;
  const selectorProblem = name === "create_mask" ? maskSelectorProblem(args) : null;
  if (selectorProblem) return `Invalid arguments for ${name}: ${selectorProblem}`;
  if (validate(args ?? {})) {
    const params = (args ?? {}) as Record<string, unknown>;
    // Keep root schemas compatible with Claude Code; enforce relations here.
    if (name === "preview_favorites" && !params.manifest && !params.folder_path) {
      return "Invalid arguments for preview_favorites: supply a manifest or folder_path";
    }
    if (name === "export_photos" && params.include_manifest === true
      && Array.isArray(params.photo_ids) && params.photo_ids.length > 100) {
      return "Invalid arguments for export_photos: include_manifest accepts at most 100 photo_ids";
    }
    if (name === "set_lens_blur" && !Object.keys(params).some((key) => key !== "photo_id" && key !== "operation_id")) {
      return "Invalid arguments for set_lens_blur: provide at least one Lens Blur value";
    }
    if (name === "get_publish_status" && params.collection_id !== undefined && params.service_id === undefined) {
      return "Invalid arguments for get_publish_status: collection_id requires service_id";
    }
    if (name === "set_rating_and_flag" && params.rating === undefined && params.flag === undefined) {
      return `Invalid arguments for ${name}: rating or flag is required`;
    }
    if (name === "remove_photos_from_catalog") {
      if (params.expected_master_id !== undefined && params.virtual_copies_only !== true) {
        return `Invalid arguments for ${name}: expected_master_id requires virtual_copies_only: true`;
      }
      if (params.virtual_copies_only === true
        && !(params.photo_ids as unknown[]).every(id => typeof id === "number" && Number.isSafeInteger(id) && id > 0)) {
        return `Invalid arguments for ${name}: virtual_copies_only requires positive integer photo_ids`;
      }
    }
    if (name === "set_develop_settings"
      && (params.items !== undefined) === (params.photo_id !== undefined || params.settings !== undefined)) {
      return `Invalid arguments for ${name}: provide photo_id and settings, or items, not both`;
    }
    if (name === "set_develop_settings" && params.items !== undefined && params.expected_revision !== undefined) {
      return "Invalid arguments for set_develop_settings: put expected_revision on each item";
    }
    if (name === "set_develop_settings" && params.items === undefined
      && (params.photo_id === undefined || params.settings === undefined)) {
      return `Invalid arguments for ${name}: photo_id and settings are both required without items`;
    }
    if (name === "create_develop_preset") {
      if (params.values !== undefined && (params.photo_id !== undefined || params.settings !== undefined)) {
        return `Invalid arguments for ${name}: provide photo_id and settings, or values, not both`;
      }
      if (params.values === undefined && (params.photo_id === undefined || params.settings === undefined)) {
        return `Invalid arguments for ${name}: photo_id and settings are both required without values`;
      }
    }
    if (name === "set_upright_guides") {
      const single = params.photo_id !== undefined || params.guides !== undefined;
      if (single === (params.items !== undefined)) {
        return `Invalid arguments for ${name}: provide photo_id and guides, or items, not both`;
      }
      if (single && (params.photo_id === undefined || params.guides === undefined)) {
        return `Invalid arguments for ${name}: photo_id and guides are both required without items`;
      }
    }
    if ((name === "get_photo_metadata" || name === "update_ai_settings")
      && (params.photo_id !== undefined) === (params.photo_ids !== undefined)) {
      return `Invalid arguments for ${name}: provide exactly one of photo_id or photo_ids`;
    }
    if (["create_gradient_mask", "create_brush_mask", "create_range_mask"].includes(name)
      && params.mask_id !== undefined && params.adjustments !== undefined) {
      return `Invalid arguments for ${name}: adjustments cannot be used with mask_id`;
    }
    if (name === "compare_edits") {
      const labels = ((params.variants ?? []) as { label: string }[]).map(v => v.label.trim().toLowerCase());
      if (new Set(["baseline", ...labels]).size !== labels.length + 1) {
        return "Invalid arguments for compare_edits: labels must be unique and cannot be Baseline";
      }
    }
    if (name === "get_photo_stats" || name === "compare_edits") {
      const { regions = [] } = args as PhotoStatsArgs;
      if (new Set(regions.map(region => region.name.trim())).size !== regions.length) {
        return `Invalid arguments for ${name}: region names must be unique`;
      }
      if (regions.some(region => region.x + region.width > 1 || region.y + region.height > 1)) {
        return `Invalid arguments for ${name}: regions must fit within the rendered frame`;
      }
    }
    if (name === "get_photo_preview") {
      const region = (args as PreviewArgs).region;
      if (region && (region.x + region.width > 1 || region.y + region.height > 1)) {
        return "Invalid arguments for get_photo_preview: region must fit within the rendered frame";
      }
    }
    return null;
  }

  const problems = (validate.errors ?? []).map(error =>
    name === "get_photo_preview" && error.instancePath === "/size"
      ? { field: "", what: PREVIEW_SIZE_ERROR }
      : isOddPointCurve(args, error.instancePath)
        ? { field: problemOf(error).field, what: ODD_CURVE }
        : problemOf(error));
  return `Invalid arguments for ${name}: ${summarize(problems).join("; ")}`;
}
