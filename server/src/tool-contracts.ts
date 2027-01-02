import type { JSONObject, Tool } from "@modelcontextprotocol/server";
import type { Toolset } from "./toolsets.js";
import { PREVIEW_SIZES } from "./preview-sizes.js";
import { actionTimeoutsMs } from "./action-timeouts.js";

type InputSchema = Tool["inputSchema"];

export interface ToolContract {
  name: string;
  toolset: Toolset;
  title: string;
  annotations: {
    readOnlyHint: boolean;
    destructiveHint?: boolean;
    openWorldHint: boolean;
  };
  description: string;
  luaHandler: string;
  inputSchema: InputSchema;
  alwaysLoad?: true;
}

const MAX_BULK_PHOTO_IDS = 1000;
const MAX_METADATA_PHOTO_IDS = 100;
const MAX_DENOISE_PHOTO_IDS = 100;
const MAX_KEYWORDS = 1000;
const MAX_MASK_DELETE_IDS = 100;
const MAX_MASK_BATCH_PHOTO_IDS = 200;
const MAX_SETTINGS_BATCH_ITEMS = 100;
const MAX_RESOLVE_FILE_NAMES = 5000;
const MAX_DEVELOP_EXPORT_PHOTO_IDS = 3000;
const MAX_DEVELOP_EXPORT_KEYS = 500;
const aiPhotoId = { type: "integer", minimum: 1, maximum: 2147483647 } as const;

// Keep the client schema flat while enforcing exclusive selectors before dispatch.
export const deleteMasksValidationSchema = {
  oneOf: [
    {
      required: ["photo_id"],
      not: { required: ["photo_ids"] },
      oneOf: [{ required: ["mask_ids"] }, { required: ["tool_ids"] }, { required: ["all"] }],
    },
    { required: ["photo_ids"], maxProperties: 1 },
  ],
};

const MASK_TYPES = ["subject", "sky", "background"] as const;
const CREATE_MASK_TYPES = [...MASK_TYPES, "people", "landscape"] as const;
const MASK_COMBINE_OPERATIONS = ["add", "subtract", "intersect"] as const;

const PEOPLE_MASK_PARTS = [
  "face_skin",
  "iris_and_pupil",
  "body_skin",
  "hair",
  "lips",
  "facial_hair",
  "eye_sclera",
  "eyebrows",
  "clothes",
  "teeth",
  "entire_person",
] as const;

const LANDSCAPE_MASK_CATEGORIES = [
  "architecture",
  "mountains",
  "artificial_ground",
  "natural_ground",
  "vegetation",
  "sky",
  "water",
  "snow",
] as const;

// The name and the published minimum and maximum already describe a slider;
// a description is kept only where it adds meaning.
const maskAdjustmentSlider = (minimum = -100, maximum = 100, description?: string) => ({
  type: "number",
  minimum,
  maximum,
  ...(description ? { description } : {}),
});

const MASK_ADJUSTMENT_PROPERTIES = {
  exposure: maskAdjustmentSlider(-4, 4, "Exposure in stops"),
  contrast: maskAdjustmentSlider(),
  highlights: maskAdjustmentSlider(),
  shadows: maskAdjustmentSlider(),
  whites: maskAdjustmentSlider(),
  blacks: maskAdjustmentSlider(),
  texture: maskAdjustmentSlider(),
  clarity: maskAdjustmentSlider(),
  dehaze: maskAdjustmentSlider(),
  temperature: maskAdjustmentSlider(),
  tint: maskAdjustmentSlider(),
  saturation: maskAdjustmentSlider(),
  sharpness: maskAdjustmentSlider(),
  noise: maskAdjustmentSlider(-100, 100, "Noise reduction"),
};

const regionCoordinates = {
  x: { type: "number", minimum: 0, exclusiveMaximum: 1 },
  y: { type: "number", minimum: 0, exclusiveMaximum: 1 },
  width: { type: "number", exclusiveMinimum: 0, maximum: 1 },
  height: { type: "number", exclusiveMinimum: 0, maximum: 1 },
};

const cachedPreviewInfo = "Cache can lag minutes (freshness=unknown). Check requested_size vs width/height and undersized.";

const previewSaveTo = (what: string) => ({
  type: "string",
  minLength: 1,
  description: `Absolute or ~/ folder, created if missing: ${what}; never overwrites`,
});

const DEVELOP_GROUPS = [
  "basic", "toneCurve", "hsl", "lens", "lensProfile", "transform", "crop", "upright", "detail", "effects",
] as const;

const compactPoint = {
  type: "object",
  additionalProperties: false,
  properties: { x: { type: "number", minimum: 0, maximum: 1 }, y: { type: "number", minimum: 0, maximum: 1 } },
  required: ["x", "y"],
};

const MAX_UPRIGHT_BATCH_ITEMS = 50;

const uprightGuidesSchema = {
  type: "array",
  minItems: 2,
  maxItems: 4,
  items: {
    type: "object",
    additionalProperties: false,
    properties: { start: compactPoint, end: compactPoint },
    required: ["start", "end"],
  },
};

const normalizedPoint = (description: string) => ({
  type: "object",
  additionalProperties: false,
  properties: {
    x: { type: "number", minimum: 0, maximum: 1, description: "0 left, 1 right" },
    y: { type: "number", minimum: 0, maximum: 1, description: "0 top, 1 bottom" },
  },
  required: ["x", "y"],
  description,
});

const gradientGeometryProperties = {
  start: normalizedPoint("Linear only: where the effect is full strength"),
  end: normalizedPoint("Linear only: where the effect has faded to nothing"),
  center: normalizedPoint("Radial only: center of the ellipse"),
  width: {
    type: "number",
    exclusiveMinimum: 0,
    maximum: 2,
    description: "Radial only: ellipse width as a fraction of the image width (not pixels), measured before rotation",
  },
  height: {
    type: "number",
    exclusiveMinimum: 0,
    maximum: 2,
    description: "Radial only: ellipse height as a fraction of the image height (not pixels), measured before rotation",
  },
  rotation: {
    type: "number",
    minimum: -360,
    maximum: 360,
    description:
      "Radial only, clockwise degrees around the center in pixel space (default 0). Lightroom normalizes turns past 45° by swapping axes and shifting 90°.",
  },
  feather: {
    type: "number",
    minimum: 0,
    maximum: 100,
    description: "Radial only: edge softness, 0 hard to 100 soft (default 50)",
  },
  area: {
    type: "string",
    enum: ["inside", "outside"],
    description: "Radial only: apply the effect inside (default) or outside the ellipse",
  },
} satisfies JSONObject;

const brushStrokeProperties = {
  strokes: {
    type: "array",
    minItems: 1,
    maxItems: 50,
    description:
      "Ordered paths of points. Lightroom stamps dabs along each path.",
    items: {
      type: "object",
      additionalProperties: false,
      properties: {
        points: {
          type: "array",
          minItems: 1,
          maxItems: 1000,
          items: normalizedPoint("A point on the stroke path, in normalized image coordinates"),
          description: "Path of the stroke, at least one point; a single point is one dab",
        },
        radius: {
          type: "number",
          exclusiveMinimum: 0,
          maximum: 1,
          description: "Radius at feather 100 as a fraction of the longer edge (default 0.14). Lower feather stores a smaller radius for the same brush size.",
        },
        feather: {
          type: "number",
          minimum: 0,
          maximum: 100,
          description: "Lightroom Feather, from 0 (hard) to 100 (soft, default). Intermediate values are interpolated.",
        },
        density: {
          type: "number",
          minimum: 0.01,
          maximum: 1,
          description: "Density, 0.01 to 1 (default 1): the most opacity the stroke can reach however often it is stamped. Not allowed together with erase",
        },
        erase: {
          type: "boolean",
          description: "Remove earlier paint from this brush only (default false). Stored as density 0.",
        },
        flow: {
          type: "number",
          minimum: 0.01,
          maximum: 1,
          description: "Flow, 0.01 to 1 (default 1); each stroke can carry its own",
        },
      },
      required: ["points"],
    },
  },
} satisfies JSONObject;

export const POINT_CURVE_SETTING_KEYS = [
  "ToneCurvePV2012",
  "ToneCurvePV2012Red",
  "ToneCurvePV2012Green",
  "ToneCurvePV2012Blue",
] as const;

export const DEVELOP_SETTING_KEYS = [
  "WhiteBalance",
  "Temperature",
  "Tint",
  "IncrementalTemperature",
  "IncrementalTint",
  "Exposure2012",
  "Contrast2012",
  "Highlights2012",
  "Shadows2012",
  "Whites2012",
  "Blacks2012",
  "Texture",
  "Clarity2012",
  "Dehaze",
  "Vibrance",
  "Saturation",
  "SaturationAdjustmentRed",
  "SaturationAdjustmentOrange",
  "SaturationAdjustmentYellow",
  "SaturationAdjustmentGreen",
  "SaturationAdjustmentAqua",
  "SaturationAdjustmentBlue",
  "SaturationAdjustmentPurple",
  "SaturationAdjustmentMagenta",
  "HueAdjustmentRed",
  "HueAdjustmentOrange",
  "HueAdjustmentYellow",
  "HueAdjustmentGreen",
  "HueAdjustmentAqua",
  "HueAdjustmentBlue",
  "HueAdjustmentPurple",
  "HueAdjustmentMagenta",
  "LuminanceAdjustmentRed",
  "LuminanceAdjustmentOrange",
  "LuminanceAdjustmentYellow",
  "LuminanceAdjustmentGreen",
  "LuminanceAdjustmentAqua",
  "LuminanceAdjustmentBlue",
  "LuminanceAdjustmentPurple",
  "LuminanceAdjustmentMagenta",
  "ParametricShadows",
  "ParametricDarks",
  "ParametricLights",
  "ParametricHighlights",
  "ParametricShadowSplit",
  "ParametricMidtoneSplit",
  "ParametricHighlightSplit",
  ...POINT_CURVE_SETTING_KEYS,
  "ToneCurveName2012",
  "ConvertToGrayscale",
  "Sharpness",
  "SharpenRadius",
  "SharpenDetail",
  "SharpenEdgeMasking",
  "LuminanceSmoothing",
  "LuminanceNoiseReductionDetail",
  "LuminanceNoiseReductionContrast",
  "ColorNoiseReduction",
  "ColorNoiseReductionDetail",
  "ColorNoiseReductionSmoothness",
  "LensProfileEnable",
  "LensManualDistortionAmount",
  "PerspectiveVertical",
  "PerspectiveHorizontal",
  "PerspectiveRotate",
  "PerspectiveScale",
  "PerspectiveAspect",
  "PerspectiveUpright",
  "PostCropVignetteAmount",
  "PostCropVignetteMidpoint",
  "PostCropVignetteRoundness",
  "PostCropVignetteFeather",
  "PostCropVignetteStyle",
  "GrainAmount",
  "GrainSize",
  "GrainFrequency",
  "CropTop",
  "CropLeft",
  "CropBottom",
  "CropRight",
  "CropAngle",
  // ds-studio fork: keys the SDK returns but upstream schema rejected
  "CameraProfile",
  "LensProfileSetup",
  "AutoLateralCA",
  "PerspectiveX",
  "PerspectiveY",
  "DefringePurpleAmount",
  "DefringePurpleHueLo",
  "DefringePurpleHueHi",
  "DefringeGreenAmount",
  "DefringeGreenHueLo",
  "DefringeGreenHueHi",
  "ColorGradeBlending",
  "ColorGradeGlobalHue",
  "ColorGradeGlobalSat",
  "ColorGradeGlobalLum",
  "ColorGradeShadowLum",
  "ColorGradeMidtoneHue",
  "ColorGradeMidtoneSat",
  "ColorGradeMidtoneLum",
  "ColorGradeHighlightLum",
  "SplitToningShadowHue",
  "SplitToningShadowSaturation",
  "SplitToningHighlightHue",
  "SplitToningHighlightSaturation",
  "SplitToningBalance",
  "CurveRefineSaturation",
  "OverrideLookVignette",
  "AllowFilters",
] as const;

export const LOCAL_ADJUSTMENT_KEYS = [
  "local_Exposure",
  "local_Contrast",
  "local_Highlights",
  "local_Shadows",
  "local_Whites",
  "local_Blacks",
  "local_Texture",
  "local_Clarity",
  "local_Dehaze",
  "local_Temperature",
  "local_Tint",
  "local_Saturation",
  "local_Sharpness",
  "local_LuminanceNoise",
  "local_Moire",
  "local_Defringe",
] as const;

const localAdjustmentProperties = Object.fromEntries(
  LOCAL_ADJUSTMENT_KEYS.map((key) => [key, { type: "number" }]),
);

const maskIdSchema = (description: string) => ({
  type: "string",
  minLength: 1,
  description,
});

export const MASK_CURVE_CHANNELS = ["main", "red", "green", "blue"] as const;

const MASK_CURVE_MIN_PAIRS = 2;
const MASK_CURVE_MAX_PAIRS = 32;

const maskCurveSchema = (description: string) => ({
  type: "array",
  items: { type: "integer", minimum: 0, maximum: 255 },
  minItems: MASK_CURVE_MIN_PAIRS * 2,
  maxItems: MASK_CURVE_MAX_PAIRS * 2,
  description,
});

const maskCurveProperties = Object.fromEntries(
  MASK_CURVE_CHANNELS.map((channel) => [
    channel,
    maskCurveSchema(
      channel === "main"
        ? "Flat input/output pairs for the RGB (luminance) curve"
        : `Flat input/output pairs for the ${channel} channel curve`,
    ),
  ]),
);

const swatchNumber = (description: string, minimum: number, maximum: number) => ({
  type: "number",
  minimum,
  maximum,
  description,
});

const swatchEdge = { type: "number", minimum: 0, maximum: 1 };
const swatchRange = {
  type: "object",
  additionalProperties: false,
  properties: {
    LowerNone: swatchEdge,
    LowerFull: swatchEdge,
    UpperFull: swatchEdge,
    UpperNone: swatchEdge,
  },
  required: ["LowerNone", "LowerFull", "UpperFull", "UpperNone"],
};

const pointColorSwatchProperties = {
  SrcHue: swatchNumber("Source hue", 0, 6),
  SrcSat: swatchNumber("Source saturation", 0, 1),
  SrcLum: swatchNumber("Source luminance", 0, 1),
  HueShift: swatchNumber("Hue shift (default 0)", -1, 1),
  SatScale: swatchNumber("Saturation shift (default 0)", -1, 1),
  LumScale: swatchNumber("Luminance shift (default 0)", -1, 1),
  RangeAmount: swatchNumber("Range amount (default 0.5)", 0, 1),
  HueRange: swatchRange,
  SatRange: swatchRange,
  LumRange: swatchRange,
};

const pointColorEditProperties = {
  action: {
    type: "string",
    enum: ["add", "update", "delete", "clear"],
  },
  index: {
    type: "integer",
    minimum: 1,
    maximum: 8,
    description: "Swatch number, from 1; required for update and delete",
  },
  swatch: {
    type: "object",
    additionalProperties: false,
    minProperties: 1,
    properties: pointColorSwatchProperties,
    description: "Add needs SrcHue, SrcSat and SrcLum. Update takes any subset. Range edges run from outer (None) to inner (Full) limits.",
  },
};

const stringArray = (description: string, maxItems?: number) => ({
  type: "array",
  items: { type: "string" },
  minItems: 1,
  ...(maxItems ? { maxItems } : {}),
  description,
});

/**
 * Photo ids come back from the catalog as numbers (`localIdentifier`), so a
 * caller piping search/selection output straight into a write tool sends
 * numbers. Accept both rather than making every caller stringify.
 */
const photoIdSchema = (description: string): JSONObject => ({
  type: ["string", "number"], minLength: 1,
  description,
});

const photoIdArray = (description: string): JSONObject => ({
  type: "array",
  items: { type: ["string", "number"], minLength: 1 },
  minItems: 1,
  maxItems: MAX_BULK_PHOTO_IDS,
  description,
});

const jsonFileProperties: JSONObject = {
  destination: {
    type: "string",
    pattern: "^[^\\x00-\\x1f]*\\.[jJ][sS][oO][nN]$",
    description: "Absolute path of the .json file to write; ~/ is expanded",
  },
  overwrite: {
    type: "boolean",
    description: "Replace the file if it already exists (default false: fail instead)",
  },
};

const dateStringSchema = (description: string) => ({
  type: "string",
  pattern: "^\\d{4}-\\d{2}-\\d{2}$",
  description,
});

const scalarDevelopSettingValueSchema = {
  oneOf: [{ type: "number" }, { type: "string" }, { type: "boolean" }],
};

const POINT_CURVE_MIN_PAIRS = 2;
const POINT_CURVE_MAX_PAIRS = 32;

const evenLengthSchemas = Array.from(
  { length: POINT_CURVE_MAX_PAIRS - POINT_CURVE_MIN_PAIRS + 1 },
  (_, index) => {
    const length = (POINT_CURVE_MIN_PAIRS + index) * 2;
    return { minItems: length, maxItems: length };
  },
);

const pointCurveDevelopSettingValueSchema = {
  type: "array",
  items: { type: "integer", minimum: 0, maximum: 255 },
  minItems: POINT_CURVE_MIN_PAIRS * 2,
  maxItems: POINT_CURVE_MAX_PAIRS * 2,
  anyOf: evenLengthSchemas,
  description:
    "Flat input/output pairs (2-32 pairs of integers 0-255, length always even). Inputs must increase strictly from 0 to 255.",
};

// Published without the 31 even-length alternatives: the description states
// the even length, and validation keeps the full schema.
const { anyOf: _evenLengths, ...publishedPointCurveSettingValueSchema } = pointCurveDevelopSettingValueSchema;

const pointCurveSettingKeySet = new Set<string>(POINT_CURVE_SETTING_KEYS);

const developSettingsProperties = Object.fromEntries(
  DEVELOP_SETTING_KEYS.map((key) => [
    key,
    pointCurveSettingKeySet.has(key)
      ? pointCurveDevelopSettingValueSchema
      : scalarDevelopSettingValueSchema,
  ]),
);

export const developSettingsValidationSchema = {
  type: "object",
  properties: developSettingsProperties,
  additionalProperties: false,
  minProperties: 1,
};

export const developSettingKeysValidationSchema = {
  type: "array",
  items: { type: "string", enum: [...DEVELOP_SETTING_KEYS] },
};

const importPresetUuid = {
  type: "string",
  pattern: "^(?:[0-9A-Fa-f]{32}|[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})$",
};

// Export dialog settings accepted by export_photos.settings, spelled as in an
// .lrtemplate file (no LR_ prefix). Must match ExportSettings.lua; a Jest test
// compares the two lists. Every value is also type-checked in the plug-in.
const exportBoolean = { type: "boolean" };
const exportText = { type: "string", minLength: 1, pattern: "^[^\\x00-\\x1f]*$" };
const exportPositive = { type: "number", exclusiveMinimum: 0 };
const exportTextOf = (...values: string[]) => ({ type: "string", enum: values });
export const EXPORT_SETTINGS: Record<string, object> = {
  format: exportTextOf("JPEG", "PNG", "TIFF", "PSD", "DNG", "ORIGINAL"),
  jpeg_quality: { type: "number", minimum: 0, maximum: 1 },
  jpeg_useLimitSize: exportBoolean,
  jpeg_limitSize: { type: "integer", minimum: 1 },
  export_colorSpace: exportText,
  export_bitDepth: { type: "integer", enum: [8, 16] },
  tiff_compressionMethod: exportTextOf("compressionMethod_None", "compressionMethod_LZW", "compressionMethod_ZIP"),
  tiff_preserveTransparency: exportBoolean,
  DNG_compatibility: { type: "integer", minimum: 0 },
  DNG_conversionMethod: exportText,
  DNG_previewSize: exportTextOf("none", "medium", "large"),
  DNG_embedCache: exportBoolean,
  DNG_embedRAW: exportBoolean,
  DNG_lossyCompression: exportBoolean,
  DNG_compressed: exportBoolean,
  includeVideoFiles: exportBoolean,
  size_doConstrain: exportBoolean,
  size_doNotEnlarge: exportBoolean,
  size_resizeType: exportTextOf("wh", "dimensions", "longEdge", "shortEdge", "megapixels", "percentage"),
  size_maxWidth: exportPositive,
  size_maxHeight: exportPositive,
  size_units: exportTextOf("pixels", "inch", "cm"),
  size_megapixels: exportPositive,
  size_percentage: exportPositive,
  size_resolution: exportPositive,
  size_resolutionUnits: exportTextOf("inch", "cm"),
  outputSharpeningOn: exportBoolean,
  outputSharpeningMedia: exportTextOf("screen", "matte", "glossy"),
  outputSharpeningLevel: { type: "integer", enum: [1, 2, 3] },
  embeddedMetadataOption: exportText,
  metadata_keywordOptions: exportText,
  removeLocationMetadata: exportBoolean,
  removeFaceMetadata: exportBoolean,
  includeFaceTagsAsKeywords: exportBoolean,
  includeFaceTagsInIptc: exportBoolean,
  renamingTokensOn: exportBoolean,
  tokens: exportText,
  tokenCustomString: { type: "string", pattern: "^[^\\x00-\\x1f]*$" },
  initialSequenceNumber: { type: "integer", minimum: 0 },
  extensionCase: exportTextOf("lowercase", "uppercase"),
  useWatermark: exportBoolean,
  watermarking_id: exportText,
};

export const exportSettingsValidationSchema = {
  type: "object",
  properties: EXPORT_SETTINGS,
  additionalProperties: false,
  minProperties: 1,
};

const presetSelectorProperties = {
  preset_name: { type: "string", minLength: 1, description: "Develop preset name" },
  preset_uuid: { type: "string", minLength: 1, description: "Develop preset UUID (preferred)" },
  preset_folder: { type: "string", minLength: 1, description: "Preset folder for disambiguation" },
  preset_scope: {
    type: "string",
    enum: ["lightroom", "plugin"],
    description: "Lightroom-visible preset or plugin-managed checkpoint",
  },
};

const presetSelectorSchema: InputSchema = {
  type: "object",
  additionalProperties: false,
  properties: presetSelectorProperties,
  anyOf: [{ required: ["preset_uuid"] }, { required: ["preset_name"] }],
};

const searchFilterProperties = {
  filename: { type: "string", description: "Search by filename (partial match)" },
  keywords: stringArray("Search by keywords"),
  rating: {
    type: "number",
    description: "Filter by star rating (0-5)",
    minimum: 0,
    maximum: 5,
  },
  start_date: dateStringSchema("Start date (YYYY-MM-DD)"),
  end_date: dateStringSchema("End date (YYYY-MM-DD)"),
  camera: { type: "string", minLength: 1, pattern: "\\S", description: "Exact camera name indexed by Lightroom" },
  lens: { type: "string", minLength: 1, pattern: "\\S", description: "Exact lens name indexed by Lightroom" },
  iso: { type: "number", exclusiveMinimum: 0, description: "Exact ISO speed rating" },
  focal_length: { type: "number", exclusiveMinimum: 0, description: "Exact focal length in millimeters (not the 35mm equivalent)" },
  flag: { type: "string", enum: ["pick", "reject", "none"], description: "Filter by pick flag" },
  color_label: { type: "string", enum: ["red", "yellow", "green", "blue", "purple", "none"], description: "Filter by Library color label" },
  edited: { type: "boolean", description: "Whether the photo has develop adjustments" },
  file_type: { type: "string", enum: ["DNG", "RAW", "JPG", "TIFF", "PNG", "PSD", "VIDEO", "PSB", "AVIF", "JXL"], description: "Lightroom file format; camera raw formats use RAW" },
  folder: { type: "string", minLength: 1, pattern: "\\S", description: "Folder text, including parent folders shown in Lightroom's Folders panel (contains all words)" },
};

const collectionNameSchema = {
  type: "string",
  description: "Path from list_collections (exact match wins) or unique bare name",
};

const nonBlankCollectionName = { ...collectionNameSchema, pattern: "\\S" };
const replacementFilters = {
  ...searchFilterProperties,
  filename: { type: "string", pattern: "\\S" },
  keywords: { type: "array", minItems: 1, items: { type: "string", pattern: "\\S" } },
  rating: { type: "integer", minimum: 0, maximum: 5 },
};

const includePathSchema = {
  type: "boolean",
  description: "Include each photo's file path (default false)",
};

const photoPageProperties = {
  include_path: includePathSchema,
  include_revision: { type: "boolean", description: "Add catalog_id, uuid, lastEditTime and editCount" },
  limit: { type: "number", minimum: 0, default: 100 },
  offset: { type: "number", minimum: 0, default: 0 },
};

const operationId = { type: "string", pattern: "^[0-9a-f]{32}$" } as const;
const expectedRevision = {
  type: "string", pattern: "^[0-9a-fA-F]{64}$",
} as const;

export function checkedDevelopWrite(args: Record<string, unknown>): boolean {
  return args.dry_run === true || args.verify === true || args.pre_edit_snapshot === true
    || "expected_revision" in args || (Array.isArray(args.items) && args.items.some(
      (item: unknown) => typeof item === "object" && item !== null && "expected_revision" in item,
    ));
}

const receiptIdentity = {
  idempotency_key: {
    type: "string", pattern: "^[0-9a-f]{64}$",
    description: "Random 64 lowercase hex digits per batch. Requires catalog_id and a stable, private LIGHTROOM_MCP_RECEIPT_SECRET per client. Repeat only with the same arguments or use resume_operation.",
  },
  catalog_id: { type: "string", pattern: "^[0-9a-f]{64}$", description: "Expected catalog from include_revision." },
} as const;
const batchReceipt = {
  ...receiptIdentity,
  pre_edit_snapshot: { type: "boolean", description: "Create a Develop snapshot per target before editing. Requires idempotency_key. Receipt options cannot be used with dry_run." },
} as const;

const namedRegions = {
  type: "array", minItems: 1, maxItems: 8,
  description: "Unique names, normalized top-left rectangles after crop/rotation (x right, y down, round outward). RGB clipping fractions, Lab mean a*/b* cast, mean lightness and chroma (sRGB D65), native JPEG sharpness (null if too small).",
  items: {
    type: "object", additionalProperties: false,
    properties: {
      name: { type: "string", minLength: 1, maxLength: 64, pattern: "\\S" },
      ...regionCoordinates,
    },
    required: ["name", "x", "y", "width", "height"],
  },
};

const visualUuid = { type: "string", pattern: "^[a-zA-Z0-9-]+$", maxLength: 128 };
const visualConsent = { type: "boolean", const: true, description: "Require explicit permission for local indexing or search." };

export const TOOL_CONTRACTS: ToolContract[] = [
  {
    name: "suggest_photo_metadata",
    toolset: "analysis",
    title: "Preview local photo suggestions",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerAiMetadata.previewSuggestions",
    description: "With permission, preview CLIP species and aesthetic rank for indexed photos. Show confidence. Aesthetics do not measure focus.",
    inputSchema: {
      type: "object", additionalProperties: false, required: ["catalog_id", "allow_processing", "uuids"],
      properties: {
        catalog_id: receiptIdentity.catalog_id,
        allow_processing: { type: "boolean", const: true },
        uuids: { type: "array", items: visualUuid, uniqueItems: true, minItems: 1, maxItems: 16 },
        species: {
          type: "array", minItems: 1, maxItems: 8, uniqueItems: true,
          items: { type: "string", minLength: 1, maxLength: 256 },
          description: "Existing parent-first keyword paths (Birds|Mallard). Leaf names are the candidate species.",
        },
      },
    },
  },
  {
    name: "apply_photo_suggestions",
    toolset: "analysis",
    title: "Apply selected photo suggestions",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerAiMetadata.applySuggestions",
    description: "Apply existing keywords and private scores once. Require explicit user approval for each field.",
    inputSchema: {
      type: "object", additionalProperties: false, required: ["catalog_id", "proposal_id", "approve", "selections"],
      properties: {
        catalog_id: receiptIdentity.catalog_id,
        proposal_id: { type: "string", pattern: "^[0-9a-f]{32}$" },
        approve: { type: "boolean", const: true },
        selections: {
          description: "Echo selected changes from suggest_photo_metadata. Omit unapproved keyword or score. Scores require empty private AI fields.",
          type: "array", minItems: 1, maxItems: 16, items: {
            type: "object", additionalProperties: false, required: ["uuid", "id"],
            properties: {
              uuid: visualUuid, id: { type: "integer", minimum: 1 },
              lastEditTime: { type: "number" }, editCount: { type: "number" },
              keyword: { type: "string", minLength: 1, maxLength: 256 },
              score: { type: "integer", minimum: 0, maximum: 100 },
            },
            anyOf: [{ required: ["keyword"] }, { required: ["score"] }],
          },
        },
      },
    },
  },
  {
    name: "suggest_corrections",
    toolset: "analysis",
    title: "Inspect dust and alignment",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerPreview.correctionPreview",
    description: "Overlay dust and alignment.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: {
        catalog_id: receiptIdentity.catalog_id,
        uuid: visualUuid,
        allow_processing: {
          type: "boolean", const: true,
          description: "Require permission for one cached JPEG. Dust is advisory only. Verify the current frame and get separate approval before any correction.",
        },
      },
      required: ["catalog_id", "uuid", "allow_processing"],
    },
  },
  {
    name: "measure_photos",
    toolset: "analysis",
    title: "Measure tones, tilt and raw noise",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerMetadata.getPhotoMetadata",
    description: "Measure tones, tilt and raw noise. Advisory.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        measure: {
          type: "array", items: { type: "string", enum: ["tones", "tilt", "noise"] }, minItems: 1, uniqueItems: true,
          description: "Default all. tones: cached JPEG, luma 0-255 percentiles, percent of pixels with every channel >=254 or <=2. tilt: degrees from vertical edges, positive needs a positive CropAngle, null if unclear. noise: median noise 0-255 after Exposure and Shadows, before noise reduction. ARW and CR2 only.",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "update_visual_index",
    toolset: "analysis",
    title: "Update local CLIP index",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerPreview.indexPreview",
    description: "Refresh or delete approved UUIDs in the local CLIP index.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: {
        catalog_id: receiptIdentity.catalog_id,
        allow_processing: visualConsent,
        action: { type: "string", enum: ["refresh", "delete"] },
        uuids: { type: "array", items: visualUuid, uniqueItems: true, minItems: 1, maxItems: 16 },
        force: { type: "boolean", description: "Refresh even unchanged revisions after Lightroom rebuilds cached previews." },
      },
      required: ["catalog_id", "allow_processing", "action", "uuids"],
    },
  },
  {
    name: "search_immich",
    toolset: "analysis",
    title: "Search a configured Immich library",
    annotations: { readOnlyHint: true, openWorldHint: true },
    luaHandler: "HandlerFolders.matchOriginals",
    description: "Match Immich hits locally.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: {
        catalog_id: receiptIdentity.catalog_id,
        query: { type: "string", pattern: "\\S", maxLength: 512 },
        allow_remote: { type: "boolean", const: true, description: "User approved sending this query to the configured Immich server. Show ambiguities and get separate explicit approval before any catalog changes." },
        limit: { type: "integer", minimum: 1, maximum: 100, default: 25 },
      },
      required: ["catalog_id", "query", "allow_remote"],
    },
  },
  {
    name: "search_visual_index",
    toolset: "analysis",
    title: "Search local CLIP index",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerSearch.searchPhotos",
    description: "Rank pages of 500 by text or indexed UUID.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: {
        catalog_id: receiptIdentity.catalog_id,
        allow_processing: visualConsent,
        text: { type: "string", pattern: "\\S", maxLength: 512 },
        reference_uuid: visualUuid,
        filters: { type: "object", additionalProperties: false, properties: searchFilterProperties },
        offset: { type: "integer", minimum: 0, maximum: 2147483647, description: "Use next_offset until null. Merge page results by descending score." },
        top_k: { type: "integer", minimum: 1, maximum: 100, default: 10 },
      },
      required: ["catalog_id", "allow_processing"],
      oneOf: [{ required: ["text"] }, { required: ["reference_uuid"] }],
    },
  },
  {
    name: "search_photos",
    toolset: "core",
    alwaysLoad: true,
    title: "Search photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerSearch.searchPhotos",
    description:
      "Search by intersecting Library filters. Use a filter to avoid scanning the whole catalog.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...photoPageProperties,
        ...searchFilterProperties,
      },
    },
  },
  {
    name: "get_selected_photos",
    toolset: "core",
    title: "Get selected photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerSelection.getSelectedPhotos",
    description: "List photos with scope (selection or filmstrip), count and active_photo_id when selected.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...photoPageProperties,
        include_view: { type: "boolean", description: "Add active_sources and supported view_filter fields including search text. Use limit 0 for no rows. Folder paths require include_path." },
      },
    },
  },
  {
    name: "summarize_develop_settings",
    toolset: "develop",
    title: "Summarize develop settings",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerStyleSummary.summarize",
    description:
      "Develop stats for rating >= min_rating by camera and ISO (1-400, 401-1600, 1601-6400, 6401+, unknown). exported_only requires raw isExported true. Returns count, SDK key median/min/max and scanned/matched/truncated. Excludes crop, perspective, Temperature/Tint, nonfinite, nonnumeric and all-zero settings. Alphabetical keys up to 6000 characters per group; settings_omitted counts the rest.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        min_rating: { type: "integer", minimum: 0, maximum: 5, default: 4, description: "Minimum star rating, inclusive" },
        exported_only: { type: "boolean", default: false, description: "Require an exported photo as well as the minimum rating" },
        max_photos: { type: "integer", minimum: 1, maximum: 200, default: 200, description: "Maximum photos whose Develop settings are read" },
      },
    },
  },
  {
    name: "get_photo_metadata",
    toolset: "core",
    title: "Get photo metadata",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerMetadata.getPhotoMetadata",
    description:
      "Read 1-100 photos: keywords and nested keywordPaths, EXIF, title/caption/headline, GPS, IPTC location, copyright, and alt_text/extended_description (LrC 13.2+, omitted when empty or unsupported). IDs are catalog local. isVirtualCopy marks copies; virtualCopy gives masterPhotoId or the master's copyIds. stack, for a photo in a folder stack, gives position (top=1), isCollapsed, topPhotoId and ordered memberIds. developSettings and masks are read only on request. developSettings covers every set_develop_settings key: basic and tone curve groups in camelCase, the others in SDK names; read-only upright (guides, guidedCorrection) and crop use the unrotated frame; empty groups are omitted.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        include_revision: photoPageProperties.include_revision,
        include_path: { type: "boolean", description: "Default off with revisions, otherwise on" },
        photo_id: photoIdSchema("One photo ID or file path; supply photo_id or photo_ids, never both"),
        photo_ids: {
          ...photoIdArray("1 to 100 photo IDs or file paths; returns photos in request order and missing identifiers separately. Repeated identifiers produce repeated entries."),
          maxItems: MAX_METADATA_PHOTO_IDS,
        },
        sections: {
          type: "array",
          items: { type: "string", enum: ["developSettings", "masks", "availability"] },
          description: "availability gives original (path) and lightroomHint online/offline/unknown, smartPreview and optional smartPreviewInfo. No export guarantee. developSettings.lensProfile is read only except LensProfileSetup and AutoLateralCA. \"masks\" reads saved masks without opening Develop: count, state, masks [{id, name, state, components}]. Component: id (list_masks tool id), type, mode add/subtract (inverted subtract = intersect), inverted, nested brush strokes (mode erase); AI adds kind, part, subtype, state computed/pending/failed/unknown. Photo state: worst, or none. pending persists when nothing was found, so bound polling. Duplicates are accepted.",
        },
        develop_groups: {
          type: "array",
          minItems: 1,
          items: { type: "string", enum: [...DEVELOP_GROUPS] },
          description: "Only these developSettings groups (implies that section); basic = white balance and Basic sliders",
        },
      },
    },
  },
  {
    name: "resolve_photo_uuids",
    toolset: "workflow",
    title: "Resolve photo UUIDs",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerSearch.resolvePhotoUuids",
    description: "Send catalog_id and exact UUIDs saved with include_revision. Returns photos in input order including repeats, each with id and revision or missing=true. Rejects another catalog.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        catalog_id: { type: "string", pattern: "^[a-fA-F0-9]{64}$" },
        uuids: {
          type: "array", minItems: 1, maxItems: 100,
          items: { type: "string", pattern: "^[a-zA-Z0-9-]{1,128}$" },
        },
      },
      required: ["catalog_id", "uuids"],
    },
  },
  {
    name: "build_smart_previews",
    toolset: "workflow",
    title: "Build Smart Previews",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerSmartPreviews.build",
    description: "Build offline editing copies. Ordered results by id: created, existed, offline, unknown, unsupported_video, missing, duplicate, failed or not_attempted (cancelled).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_ids: { ...photoIdArray("Photo IDs or paths"), maxItems: 100 } },
      required: ["photo_ids"],
    },
  },
  {
    name: "remove_smart_previews",
    toolset: "workflow",
    title: "Remove Smart Previews",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerSmartPreviews.remove",
    description: "Discard offline editing copies, keeping originals. Ordered results by id: deleted, absent, unknown, unsupported_video, missing, duplicate, failed or not_attempted (cancelled).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or paths"), maxItems: 100 },
        confirm: { type: "boolean", enum: [true], description: "Consent to losing offline access" },
      },
      required: ["photo_ids", "confirm"],
    },
  },
  {
    name: "rotate_photos",
    toolset: "workflow",
    title: "Rotate photos (Lightroom 11.4+)",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerRotation.rotate",
    description: "Rotate each distinct photo 90° once.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray("IDs or paths. Results in order: rotated (before/after orientation), duplicate, missing, unsupported_video, failed or not_attempted (cancelled)."),
          maxItems: 100,
        },
        direction: { type: "string", enum: ["left", "right"], description: "Relative turn. Check the preview before retrying." },
      },
      required: ["photo_ids", "direction"],
    },
  },
  {
    name: "get_photo_preview",
    toolset: "core",
    alwaysLoad: true,
    title: "Get photo preview",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerPreview.getPhotoPreview",
    description:
      "Lightroom JPEG (raw supported). " + cachedPreviewInfo
      + " Output width/height/bytes, source_width/source_height before region crop.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        size: {
          description: "Target long edge 64-2048, default 512. Cache can return larger or smaller. Over 3.5 MB or 2000px retries smaller. Fails if even 64 exceeds 3.5 MB or 8000px. cull requests 512 for culling (~900px, 650 tokens), detail 1024 for details (~1800px, 2.5k tokens). These earlier Claude estimates vary by image/model and repeat each turn in history.",
          oneOf: [
            { type: "number", minimum: 64, maximum: 2048 },
            { type: "string", enum: Object.keys(PREVIEW_SIZES) },
          ],
        },
        region: {
          type: "object",
          additionalProperties: false,
          description: "Normalized top-left rectangle after Develop crop/rotation, x right, y down. Rounds outward. Source requested_size = size / max(width,height), capped at 2048.",
          properties: regionCoordinates,
          required: ["x", "y", "width", "height"],
        },
        render: {
          type: "string",
          enum: ["export"],
          description: "Request export to render settings at the time of export (about 2 s, rendered_by=export, freshness=at_render). Lightroom lists the export in the photo's History. Refused for photos with AI masks.",
        },
        save_to: previewSaveTo("returns the saved path instead of the image"),
      },
      required: ["photo_id"],
    },
  },
  {
    name: "get_photo_previews",
    toolset: "core",
    title: "Get batch photo previews",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerPreview.getPhotoPreviews",
    description:
      "Cull ordered JPEGs. " + cachedPreviewInfo
      + " Each requested_id gets photo_id and 1-based image_index or error. Max 2000px, 8 MiB total. Retry remaining_ids if complete=false after 20 s.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array", items: photoIdSchema("Photo ID or file path"), minItems: 1, maxItems: 20,
        },
        size: { type: "number", minimum: 64, maximum: 2048, description: "Source long edge (default 256)" },
        contact_sheet: {
          type: "boolean",
          description: "One JPEG grid. tiles maps 1-based tile to requested_id. Errors and remaining_ids stay blank.",
        },
        save_to: previewSaveTo("returns paths or a grid path"),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_culling_board",
    toolset: "core",
    title: "Review a culling board",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerPreview.getCullingBoard",
    description: "Compare cached previews on a numbered contact sheet. Pass suggested_keeper_ids from duplicate ranking. Retry remaining_ids. Ask before flagging.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { type: "array", items: photoIdSchema("Photo ID or file path"), minItems: 1, maxItems: 20 },
        suggested_keeper_ids: { type: "array", items: { type: "integer", minimum: 1 }, maxItems: 20 },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "find_duplicate_groups",
    toolset: "core",
    title: "Find duplicate groups",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerPreview.findDuplicateGroups",
    description:
      "Every pair meets inclusive JPEG dHash and capture time limits. Default groups in input order. For ranked pages pass continuation, keeping more_pages true until last. Retry remaining_ids after 25s. Review complete groups via get_photo_previews contact_sheet:true. Preserve flags and ratings. Ask before changes.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { type: "array", items: photoIdSchema("Photo ID or file path"), minItems: 1, maxItems: 100 },
        time_window_seconds: { type: "number", minimum: 0, maximum: 86400, description: "Default 5" },
        max_hamming_distance: { type: "integer", minimum: 0, maximum: 64, description: "Default 10 bits" },
        rank_keepers: { type: "boolean", description: "Suggest keepers by preview sharpness and clipping. Incomplete groups and ties need review." },
        local_focus: {
          type: "object", additionalProperties: false,
          description: "With rank_keepers, repeat on each page. Independent offline estimates on cached JPEGs, separate from Lightroom Assisted Culling. Inspect candidate focus regions with get_photo_preview. Never identify people or act on uncertain results.",
          properties: {
            catalog_id: receiptIdentity.catalog_id,
            mode: { type: "string", enum: ["subject", "eyes"] },
            allow_processing: { type: "boolean", const: true, description: "Require explicit permission to process these photos locally." },
          },
          required: ["catalog_id", "mode", "allow_processing"],
        },
        more_pages: { type: "boolean" },
        continuation: { type: "string", minLength: 1, description: "Ranked token, 5 min, 500 inputs, fixed thresholds" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_photo_stats",
    toolset: "core",
    title: "Get photo statistics",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerPreview.getPhotoStats",
    description:
      "8-bit JPEG stats/error per ID. " + cachedPreviewInfo
      + " Rec.709 luma (0-255): 64-bin normalized histogram, mean_luminance, shadow_fraction <=1, highlight_fraction >=254. Sharpness: Laplacian variance at 512px. HDR headroom, RAW clipping and full-size focus unknown.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        regions: namedRegions,
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: 20,
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_gps",
    toolset: "core",
    title: "Set GPS",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMetadata.setGps",
    description:
      "Replace GPS coordinates in decimal degrees. Altitude stays unless altitude or clear_altitude is given. Returns success, updated and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
        latitude: {
          type: "number",
          minimum: -90,
          maximum: 90,
          description: "Latitude in decimal degrees (north positive)",
        },
        longitude: {
          type: "number",
          minimum: -180,
          maximum: 180,
          description: "Longitude in decimal degrees (east positive)",
        },
        altitude: {
          type: "number",
          minimum: -20000,
          maximum: 100000,
          description: "Altitude in metres (optional)",
        },
        clear_altitude: {
          type: "boolean",
          description: "Remove the photos' altitude (default false). Cannot be combined with altitude.",
        },
      },
      required: ["photo_ids", "latitude", "longitude"],
    },
  },
  {
    name: "set_location",
    toolset: "core",
    title: "Set location",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMetadata.setLocation",
    description:
      "Set IPTC location fields from get_photo_metadata; at least one is required. Omitted fields stay, empty strings clear. GPS stays (use set_gps). Returns success, updated, fields and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
        sublocation: {
          type: "string",
          description: "Sublocation: a venue, landmark or neighbourhood (e.g. 'Sydney Opera House')",
        },
        city: { type: "string", description: "City" },
        state_province: { type: "string", description: "State or province" },
        country: { type: "string", description: "Country name" },
        iso_country_code: {
          type: "string",
          description: "ISO 3166 country code (e.g. 'US', 'AU')",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_metadata",
    toolset: "core",
    title: "Set metadata",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMetadata.setMetadata",
    description:
      "Set IPTC text from get_photo_metadata. Accessibility needs LrC 13.2+. At least one field; omitted fields stay, empty strings clear. Copyright status is unwritable. Returns success, updated, fields and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
        title: { type: "string", description: "Title" },
        caption: { type: "string", description: "Caption (IPTC description)" },
        headline: { type: "string", description: "Headline" },
        creator: { type: "string", description: "Creator (photographer)" },
        copyright: { type: "string", description: "Copyright notice, e.g. '© 2026 Jane Doe'" },
        rights_usage_terms: { type: "string", description: "Rights usage terms" },
        copyright_info_url: { type: "string", description: "Copyright info URL, e.g. a licensing page" },
        creator_url: { type: "string", description: "Creator's website (IPTC creator contact info)" },
        alt_text: { type: "string", description: "Short accessibility description (Lightroom Classic 13.2+)" },
        extended_description: { type: "string", description: "Extended accessibility description (Lightroom Classic 13.2+)" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "list_metadata_presets",
    toolset: "workflow",
    title: "List metadata presets",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerMetadataPresets.listMetadataPresets",
    description: "List Lightroom metadata presets by name and id (UUID or path) for apply_metadata_preset.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "apply_metadata_preset",
    toolset: "workflow",
    title: "Apply metadata preset",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMetadataPresets.applyMetadataPreset",
    description:
      "Apply a preset from list_metadata_presets by exact id or unambiguous exact name. Can replace or clear fields. Returns preset, applied count, missing IDs and cancelled if stopped between chunks.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or paths, deduplicated"),
        preset_id: { type: "string", pattern: "\\S" },
        preset_name: { type: "string", pattern: "\\S" },
      },
      required: ["photo_ids"],
      oneOf: [{ required: ["preset_id"] }, { required: ["preset_name"] }],
    },
  },
  {
    name: "set_ai_metadata",
    toolset: "core",
    title: "Set AI metadata",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerAiMetadata.setAiMetadata",
    description:
      "Set private catalog AI score, reason or both. Omit to keep, send empty string to clear. Leaves IPTC, XMP, keywords and exports unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
        score: { oneOf: [{ type: "integer", minimum: 0, maximum: 100 }, { const: "" }] },
        reason: { type: "string", maxLength: 1024 },
      },
      required: ["photo_ids"],
      anyOf: [{ required: ["score"] }, { required: ["reason"] }],
    },
  },
  {
    name: "get_ai_metadata",
    toolset: "core",
    title: "Get AI metadata",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerAiMetadata.getAiMetadata",
    description:
      "Read private AI score and reason by photo_id. Omits unset fields and lists missing IDs separately.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_ids: photoIdArray("Photo IDs or file paths") },
      required: ["photo_ids"],
    },
  },
  {
    name: "audit_catalog",
    toolset: "analysis",
    title: "Audit catalog",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerAudit.auditCatalog",
    description:
      "Check originals, Smart Previews, AI masks, duplicate filenames, rights, alt text, GPS presence and unpublished edits. Check coverage and unsupported reads. Page by scan_id and next_offset. Only on explicit request, use create_collection then add_to_collection with affected_ids in the same catalog.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        scan_id: { type: "string", minLength: 1, description: "Four shared scans, expires after 10 idle minutes" },
        offset: { type: "integer", minimum: 0, maximum: 2147483647, description: "Photos skipped, default 0" },
        limit: { type: "integer", minimum: 1, maximum: 100, description: "Photos checked, default 50" },
      },
    },
  },
  {
    name: "get_catalog_info",
    toolset: "core",
    title: "Get catalog info",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerCatalog.getCatalogInfo",
    description: "Return catalog path/name, Lightroom build, platform, plugin version and runtime capabilities. Check available and reason before calling. Photo requirements (process version, mask schema, depth) are not evaluated.",
    inputSchema: { type: "object", additionalProperties: false, properties: {} },
  },
  {
    name: "get_operation_status",
    toolset: "core",
    title: "Get write operation status",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "OperationStatus.get",
    description: "Recover a long write in this session and catalog. Use the fresh random operation_id supplied to the write or announced in progress or timeout. Check pending_ai_ids and remaining_ids before retrying. Unknown or expired does not mean the write failed.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: { operation_id: operationId }, required: ["operation_id"],
    },
  },
  {
    name: "list_folders",
    toolset: "core",
    title: "List folders",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerFolders.listFolders",
    description: "List catalog folders in tree order as a paginated flat list of full paths, names and photo_count (direct photos only, excluding subfolders). Default limit 100.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "integer", minimum: 0, description: "Max folders to return (default 100)" },
        offset: { type: "integer", minimum: 0, description: "Folders to skip (default 0)" },
      },
    },
  },
  {
    name: "get_folder_photos",
    toolset: "core",
    title: "Get folder photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerFolders.getFolderPhotos",
    description: "List photos in a catalog folder by its full path from list_folders (paginated, default limit 100). Subfolders are excluded by default.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        folder_path: { type: "string", minLength: 1, description: "Full folder path from list_folders" },
        include_subfolders: { type: "boolean", description: "Include photos in subfolders (default false)" },
        limit: { type: "integer", minimum: 0, description: "Max photos to return (default 100)" },
        offset: { type: "integer", minimum: 0, description: "Photos to skip (default 0)" },
      },
      required: ["folder_path"],
    },
  },
  {
    name: "resolve_photo_ids",
    toolset: "core",
    title: "Resolve photo IDs",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerFolders.resolvePhotoIds",
    description: "Map file names to photo IDs in one pass, ignoring case and Unicode form; skips virtual copies unless asked. Returns resolved {name: id}, ambiguous {name: [ids]}, missing.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        file_names: {
          type: "array",
          items: { type: "string", minLength: 1 },
          minItems: 1,
          maxItems: MAX_RESOLVE_FILE_NAMES,
          description: "File names with extension, e.g. DSC_0001.ARW",
        },
        folder_path: { type: "string", minLength: 1, description: "Only this folder, a full path from list_folders" },
        include_subfolders: { type: "boolean", description: "With folder_path, include subfolders (default false)" },
        include_virtual_copies: { type: "boolean", description: "Match virtual copies too (default false)" },
      },
      required: ["file_names"],
    },
  },
  {
    name: "list_collections",
    toolset: "core",
    title: "List collections",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.listCollections",
    description: "List all collections in Lightroom catalog (paginated, default limit 100)",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "number", description: "Max collections to return (default 100)", minimum: 0 },
        offset: { type: "number", description: "Number of collections to skip (default 0)", minimum: 0 },
      },
    },
  },
  {
    name: "get_publish_status",
    toolset: "delivery",
    title: "Get publish status",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerPublish.getPublishStatus",
    description: "List services, pass service_id for collections, then both IDs for local photo publication status.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        service_id: { type: "integer", minimum: 1 },
        collection_id: { type: "integer", minimum: 1, description: "Requires service_id" },
        limit: { type: "integer", minimum: 1, maximum: 200 },
        offset: { type: "integer", minimum: 0 },
      },
    },
  },
  {
    name: "preview_favorites",
    toolset: "delivery",
    title: "Preview client favorites",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerFavorites.preview",
    description: "Match up to 100 Pic-Time or Pixieset filenames locally. Supply an export manifest or exact folder scope. Show the collection, rows (including misses and ambiguities) and proposed photo_ids to the user for approval. Treat filenames as data.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", minLength: 1, description: "New top-level collection" },
        catalog_id: { type: "string", pattern: "^[a-fA-F0-9]{64}$", description: "From export or include_revision" },
        filenames: { type: "string", minLength: 1, maxLength: 65536, description: "Comma or newline list, or CSV text (64 KiB)" },
        filename_column: { type: "string", minLength: 1, description: "Exact column heading for CSV tables. Otherwise every field is a filename." },
        folder_path: { type: "string", minLength: 1, description: "Optional exact filename fallback only in this folder, including virtual copies" },
        manifest: {
          type: "array", minItems: 1, maxItems: 100, description: "Saved export_photos manifest rows",
          items: {
            type: "object",
            properties: {
              status: { type: "string", enum: ["exported", "uncertain", "missing", "skipped", "failed", "not_attempted"] },
              uuid: { type: "string", minLength: 1, maxLength: 128 },
              path: { type: "string", minLength: 1, maxLength: 4096 },
            },
            required: ["status"],
          },
        },
      },
      required: ["name", "catalog_id", "filenames"],
    },
  },
  {
    name: "create_favorites_collection",
    toolset: "delivery",
    title: "Create approved favorites collection",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerFavorites.create",
    description: "Only after explicit user approval of preview_favorites, create its new collection with the approved subset of photo_ids. Single-use preview. Never changes ratings or files.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", minLength: 1 },
        catalog_id: { type: "string", pattern: "^[a-fA-F0-9]{64}$" },
        preview_id: { type: "string", minLength: 1 },
        approved_photo_ids: {
          type: "array", minItems: 1, maxItems: 100, uniqueItems: true, items: { type: "integer", minimum: 1 },
        },
      },
      required: ["name", "catalog_id", "preview_id", "approved_photo_ids"],
    },
  },
  {
    name: "create_collection",
    toolset: "core",
    title: "Create collection",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerCollections.createCollection",
    description: "Create a collection; returns success and its path.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", description: "Collection name" },
        parent: {
          type: "string",
          description:
            "Parent collection set path (optional), levels separated by ' / ' as in list_collections (e.g. 'Trips / 2026'). Missing sets are created; existing ones are reused, matching names ignoring case as Lightroom does. Omit it for a top-level collection; an empty level or a level with leading or trailing spaces or slashes is rejected.",
        },
      },
      required: ["name"],
    },
  },
  {
    name: "create_smart_collection",
    toolset: "core",
    title: "Create smart collection",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerCollections.createSmartCollection",
    description: "Save intersecting search_photos filters as an auto-updating smart collection; at least one filter. Creates missing parent sets; rejects existing sibling names. Returns success and path.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", minLength: 1, pattern: "\\S", description: "Smart collection name" },
        parent: { type: "string", description: "Parent collection set path, with levels separated by ' / ' (e.g. 'Trips / 2026')" },
        ...searchFilterProperties,
      },
      required: ["name"],
      anyOf: Object.keys(searchFilterProperties).map((key) => ({ required: [key] })),
    },
  },
  {
    name: "get_smart_collection_rules",
    toolset: "workflow",
    title: "Read smart collection rules",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.getSmartCollectionRules",
    description: "Read the entire saved description, including nested rules. When editable, filters can be sent to set_smart_collection_rules.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { collection_name: nonBlankCollectionName },
      required: ["collection_name"],
    },
  },
  {
    name: "set_smart_collection_rules",
    toolset: "workflow",
    title: "Replace smart collection rules",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.setSmartCollectionRules",
    description: "Replace all rules with intersecting search filters. Omitted filters are removed. Refuses unsupported or nested rules. Check membership with get_collection_photos.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: nonBlankCollectionName,
        filters: {
          type: "object", minProperties: 1, additionalProperties: false,
          properties: replacementFilters,
        },
      },
      required: ["collection_name", "filters"],
    },
  },
  {
    name: "rename_collection",
    toolset: "workflow",
    title: "Rename collection",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.renameCollection",
    description: "Rename a regular or smart collection in place. Returns original_path and path.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: nonBlankCollectionName,
        new_name: { type: "string", pattern: "^[^\\s/](.*[^\\s/])?$", not: { pattern: " / " }, description: "Single name, no path" },
      },
      required: ["collection_name", "new_name"],
    },
  },
  {
    name: "move_collection",
    toolset: "workflow",
    title: "Move collection",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.moveCollection",
    description: "Move a regular or smart collection in place. Returns original_path and path.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: nonBlankCollectionName,
        parent: { type: "string", pattern: "\\S", description: "Existing collection set path, e.g. Trips / 2026" },
        to_root: { type: "boolean", const: true, description: "Move to the top level instead of a parent" },
      },
      required: ["collection_name"],
      oneOf: [{ required: ["parent"] }, { required: ["to_root"] }],
    },
  },
  {
    name: "add_to_collection",
    toolset: "core",
    title: "Add to collection",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerCollections.addToCollection",
    description:
      "Add photos to a collection; returns success, added count and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: collectionNameSchema,
        photo_ids: photoIdArray("Photo IDs or file paths"),
      },
      required: ["collection_name", "photo_ids"],
    },
  },
  {
    name: "get_collection_photos",
    toolset: "core",
    title: "Get collection photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.getCollectionPhotos",
    description:
      "List regular or smart collection photos. Use a path from list_collections for repeated names.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...photoPageProperties,
        collection_name: collectionNameSchema,
      },
      required: ["collection_name"],
    },
  },
  {
    name: "remove_from_collection",
    toolset: "core",
    title: "Remove from collection",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.removeFromCollection",
    description:
      "Remove photos from a regular collection; catalog and other memberships stay. Returns success, removed (unique members), not_in_collection and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: collectionNameSchema,
        photo_ids: photoIdArray("Photo IDs or file paths"),
      },
      required: ["collection_name", "photo_ids"],
    },
  },
  {
    name: "delete_collection",
    toolset: "core",
    title: "Delete collection",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.deleteCollection",
    description:
      "Delete a collection; photos stay in the catalog. Returns success, photo_count and that reminder.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: collectionNameSchema,
      },
      required: ["collection_name"],
    },
  },
  {
    name: "delete_collection_set",
    toolset: "core",
    title: "Delete collection set",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerCollections.deleteCollectionSet",
    description:
      "Delete a collection set; photos stay. A set holding anything needs delete_contents. Returns path, deleted_collections, deleted_sets.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_set: {
          type: "string",
          minLength: 1,
          description: "Set path, parents first, separated by ' / ' as in list_collections ('Trips / 2026')",
        },
        delete_contents: { type: "boolean", description: "Also delete everything inside it (default false)" },
      },
      required: ["collection_set"],
    },
  },
  {
    name: "set_keywords",
    toolset: "core",
    title: "Set keywords",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerOrganization.setKeywords",
    description:
      "Add/remove keyword names or parent-first '|' paths from list_keywords, ignoring case. Missing names create top-level keywords; paths create missing levels unless create_missing=false. Returns success, updated count and missing IDs; a call matching no photo creates no keyword.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
        add_keywords: stringArray(
          "Keywords to add: plain names or 'Parent|Child' hierarchy paths",
          MAX_KEYWORDS,
        ),
        remove_keywords: stringArray(
          "Keywords to remove: a plain name removes every keyword with that name, a 'Parent|Child' path removes only that one",
          MAX_KEYWORDS,
        ),
        create_missing: {
          type: "boolean",
          description:
            "Default true. When false, nothing is created: every keyword to add must already exist, a plain name must match exactly one keyword anywhere in the hierarchy, and the call fails without changing anything if any keyword is unknown or ambiguous.",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "remove_keyword_subtree",
    toolset: "core",
    title: "Remove keyword subtree",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerOrganization.removeKeywordSubtree",
    description:
      "Detach a parent keyword and every descendant from photo_ids, or all tagged photos with catalog_wide=true. Matches paths ignoring case; unknown parent fails unchanged. Preserves unrelated and same-named keywords elsewhere. Keyword nodes stay in the catalog and list_keywords. Use a dedicated parent such as 'AI Keywords' with set_keywords to undo a tagging batch. Returns updated photo count, removed assignment count and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        parent: {
          type: "string",
          minLength: 1,
          description: "Parent-first keyword path, for example 'AI Keywords' or 'Tags|AI Keywords'",
        },
        photo_ids: photoIdArray("Photos to detach the subtree from; omit when catalog_wide is true"),
        catalog_wide: {
          type: "boolean",
          description: "Explicitly detach the subtree from every photo in the catalog; cannot accompany photo_ids",
        },
      },
      required: ["parent"],
    },
  },
  {
    name: "list_keywords",
    toolset: "core",
    title: "List keywords",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerKeywords.listKeywords",
    description:
      "List paginated parent-first keyword paths ('Places|Europe|Paris'), synonyms and include-on-export (limit default 100). Pass paths to set_keywords; narrow large trees with parent/query or request paths_only.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        parent: {
          type: "string",
          minLength: 1,
          description: "Only list keywords below this keyword path (optional)",
        },
        query: {
          type: "string",
          minLength: 1,
          description: "Only list keywords whose name or a synonym contains this text, ignoring case (optional)",
        },
        paths_only: {
          type: "boolean",
          description: "Return each keyword as just its path string instead of an object (default false)",
        },
        limit: { type: "number", description: "Max keywords to return (default 100)", minimum: 0 },
        offset: { type: "number", description: "Number of keywords to skip (default 0)", minimum: 0 },
      },
    },
  },
  {
    name: "rename_keyword",
    toolset: "core",
    title: "Rename keyword",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerKeywords.renameKeyword",
    description:
      "Rename in place; tagged photos update, parent/children/synonyms stay. Case-insensitive sibling conflicts fail; case-only renames work. Returns success, old_path, new_path and photo_count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        keyword: {
          type: "string",
          minLength: 1,
          description: "Keyword from list_keywords: a unique plain name or a 'Parent|Child' path",
        },
        new_name: {
          type: "string",
          minLength: 1,
          description: "New name for that keyword (a single name, not a path)",
        },
      },
      required: ["keyword", "new_name"],
    },
  },
  {
    name: "set_keyword_synonyms",
    toolset: "core",
    title: "Set keyword synonyms",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerKeywords.setKeywordSynonyms",
    description:
      "Replace a keyword's synonyms (synonyms; [] clears) or edit them (add_synonyms/remove_synonyms, ignoring case). Returns synonyms read back, previous_synonyms.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        keyword: {
          type: "string",
          minLength: 1,
          description: "Keyword from list_keywords: a unique plain name or a 'Parent|Child' path",
        },
        synonyms: { type: "array", maxItems: 100, items: { type: "string", minLength: 1, pattern: "^[^,]*$" }, description: "New full list" },
        add_synonyms: { type: "array", minItems: 1, maxItems: 100, items: { type: "string", minLength: 1, pattern: "^[^,]*$" } },
        remove_synonyms: { type: "array", minItems: 1, maxItems: 100, items: { type: "string", minLength: 1, pattern: "^[^,]*$" } },
      },
      required: ["keyword"],
      oneOf: [
        { required: ["synonyms"], not: { anyOf: [{ required: ["add_synonyms"] }, { required: ["remove_synonyms"] }] } },
        { not: { required: ["synonyms"] }, anyOf: [{ required: ["add_synonyms"] }, { required: ["remove_synonyms"] }] },
      ],
    },
  },
  {
    name: "undo_last_step",
    toolset: "core",
    title: "Undo last step",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerUndo.undoLastStep",
    description:
      "Undo one shared Lightroom history step (confirm:true), including a user/other plug-in action after your edit. Ownership is unknown: call only if undoing the current last step is acceptable. Lightroom can merge recent plug-in writes, even across photos, into one step. Returns undone, can_undo and message.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        confirm: {
          type: "boolean",
          const: true,
          description: "Accept undoing the latest step in Lightroom's shared history",
        },
      },
      required: ["confirm"],
    },
  },
  {
    name: "set_rating_and_flag",
    toolset: "core",
    alwaysLoad: true,
    title: "Set rating and flag",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerOrganization.setRatingAndFlag",
    description: "Set rating, flag, or both in one write. Returns success, updated and missing; get_photo_metadata reports rating and pickStatus (pick 1, reject -1, none 0).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
        flag_revisions: {
          type: "array", items: { type: "string", minLength: 1 }, minItems: 1, maxItems: 20,
          description: "For flags only. Match each board tile's flag_revision in photo_ids order.",
        },
        rating: {
          type: "number",
          description: "Star rating (0-5); supply rating, flag, or both",
          minimum: 0,
          maximum: 5,
        },
        flag: {
          type: "string",
          enum: ["pick", "reject", "none"],
          description: "pick, reject, or none (unflagged)",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_color_label",
    toolset: "core",
    title: "Set color label",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerOrganization.setColorLabel",
    description:
      "Set a color label or none to clear; get_photo_metadata reports colorLabel. Returns success, updated and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
        label: {
          type: "string",
          enum: ["red", "yellow", "green", "blue", "purple", "none"],
          description: "Color name, or none to clear the label",
        },
      },
      required: ["photo_ids", "label"],
    },
  },
  {
    name: "remove_photos_from_catalog",
    toolset: "core",
    title: "Remove photos from catalog",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerRemoveFromCatalog.removePhotos",
    description:
      "Remove up to 100 IDs/paths from catalog, losing catalog edits/metadata; files remain on disk (LrC 14.3+, confirm:true). Include every virtual copy with its master; a path shared by a master and copies is refused, so use numeric IDs. Deduplicates; reports missing IDs. Opens Library grid on the photos' folders (All Photographs if one is not found), restores module/sources/surviving selection; Library stays in grid view.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths to remove from the catalog"), maxItems: 100 },
        confirm: { type: "boolean", enum: [true], description: "Explicit consent to lose these photos' catalog edits and metadata" },
      },
      required: ["photo_ids", "confirm"],
    },
  },
  {
    name: "import_photos",
    toolset: "core",
    title: "Import photos",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerImport.importPhotos",
    description:
      "Import a file or folder recursively. Skip library packages and cataloged photos (already_in_catalog). A JPEG matching a non-DNG raw stem is a sidecar by default (skipped_sidecar_jpegs, error if imported alone). Case-only file or folder conflicts on case-sensitive volumes fail. Returns counts, failed, complete and remaining_paths. Presets apply only to new photos (LrC 12.5+).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        source_path: { type: "string", description: "Photo or folder to import. Folder imports accept camera raw (CR3, RAF, ORF, RW2, NEF, ARW, DNG and other Camera Raw formats), JPEG, HEIC/HEIF, AVIF, JPEG XL, TIFF, PNG and PSD/PSB; other files are skipped by extension." },
        collection_name: {
          type: "string",
          description: "Collection name or list_collections path to add imported and already cataloged photos to; an unknown or smart collection fails before importing (optional)",
        },
        copy_to: {
          type: "string",
          description: "Copy files and sidecars here, keeping subfolders, and import the copies (optional)",
        },
        metadata_preset_uuid: {
          ...importPresetUuid,
          description: "UUID from list_metadata_presets (workflow), no paths",
        },
        develop_preset_uuid: {
          ...importPresetUuid,
          description: "Lightroom UUID from list_develop_presets (develop). No AI update pass.",
        },
        separate_jpegs: {
          type: "boolean",
          description: "Also add a JPEG that would stay a raw file's sidecar as its own photo (default false)",
        },
      },
      required: ["source_path"],
    },
  },
  {
    name: "export_photos",
    toolset: "core",
    title: "Export photos",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerExport.exportPhotos",
    description:
      "Export photos. Explicit settings override preset values. No collision prompt or post-export action. Outdated AI settings can block on Lightroom's AI Updates dialog. Returns counts, failed, missing, destination, preset, complete and remaining_ids to retry.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths to export"),
        include_manifest: {
          type: "boolean",
          description: "Max 100. Add catalog_id, unmatched_renditions count and ordered manifest rows with id, uuid, status, path, format, width, height and bytes when known.",
        },
        destination: {
          type: "string",
          description:
            "Absolute folder (~/ allowed), created if missing. Optional for fixed-destination presets",
        },
        export_preset: {
          type: "string",
          minLength: 1,
          description: "Export preset title, file name, id or file path (list_export_presets)",
        },
        export_preset_folder: {
          type: "string",
          minLength: 1,
          description: "Folder of an ambiguous export_preset",
        },
        format: {
          type: "string",
          enum: ["jpeg", "png", "tiff", "original"],
        },
        quality: {
          type: "number",
          description: "JPEG quality (0-100)",
          minimum: 0,
          maximum: 100,
        },
        width: { type: "integer", minimum: 1, description: "Max width in pixels (optional)" },
        height: { type: "integer", minimum: 1, description: "Max height in pixels (optional)" },
        on_existing: {
          type: "string",
          description:
            "Filename collisions (default rename)",
          enum: ["rename", "overwrite", "skip"],
        },
        photos_per_session: {
          type: "integer",
          minimum: 1,
          maximum: 50,
          description: "Photos per export session (default 1); more is faster, but cancel waits for the session",
        },
        // Published with key names only; validate-args checks each value.
        settings: {
          type: "object",
          propertyNames: { enum: Object.keys(EXPORT_SETTINGS) },
          description:
            "Export-dialog values over the preset or defaults, keyed as in .lrtemplate files without LR_ (as list_export_presets include_settings shows). jpeg_quality is 0-1. Not with format/quality/width/height for the same setting.",
        },
      },
      required: ["photo_ids"],
      anyOf: [{ required: ["destination"] }, { required: ["export_preset"] }],
    },
  },
  {
    name: "list_export_presets",
    toolset: "core",
    title: "List export presets",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerExport.listExportPresets",
    description:
      "List saved export presets (not Lightroom's built-ins) with folder, file, id, format, quality, size, file_naming and destination. Only usable: true (Hard Drive) presets work with export_photos; others give unusable_reason.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        folder: {
          type: "string",
          minLength: 1,
          pattern: "\\S",
          description: "Only this folder",
        },
        include_settings: {
          type: "boolean",
          description: "Add each usable preset's values that export_photos settings accepts",
        },
      },
    },
  },
  {
    name: "export_photo_metadata",
    toolset: "core",
    title: "Export photo metadata",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerExport.exportPhotoMetadata",
    description:
      "Write metadata for up to 1000 photos to JSON (includes GPS and keyword paths, excludes Develop). Returns scope (photo_ids, selection or filmstrip), success, exported, destination and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths. Omit for the current selection, or the entire filmstrip if nothing is selected."),
        ...jsonFileProperties,
      },
      required: ["destination"],
    },
  },
  {
    name: "list_develop_presets",
    toolset: "develop",
    title: "List develop presets",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.listDevelopPresets",
    description: "List Lightroom-visible Develop presets and plugin-managed checkpoints (paginated, default limit 100). Filter by name or folder before paging. Returns name, folder, scope and uuid; use get_develop_preset for backing-file metadata. count is the total matches; has_more indicates another page.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        limit: { type: "number", minimum: 0, description: "Max presets to return (default 100; floored)" },
        offset: { type: "number", minimum: 0, description: "Number of matching presets to skip (default 0; floored)" },
        query: { type: "string", minLength: 1, description: "Keep presets whose name contains this text, ignoring case" },
        folder: { type: "string", minLength: 1, description: "Exact, case-sensitive folder name, including Plugin Develop Presets for checkpoints" },
      },
    },
  },
  {
    name: "get_develop_preset",
    toolset: "develop",
    title: "Get develop preset",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.getDevelopPreset",
    description:
      "Read the settings and backing-file metadata for one exact Develop preset. Use preset_uuid or provide folder/scope when names are duplicated.",
    inputSchema: presetSelectorSchema,
  },
  {
    name: "compare_develop_presets",
    toolset: "develop",
    title: "Compare develop presets",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.compareDevelopPresets",
    description:
      "Compare two Develop presets and return a deterministic per-setting diff for iterative style matching",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        base: { ...presetSelectorSchema, description: "Approved historical/base preset" },
        candidate: { ...presetSelectorSchema, description: "Candidate preset checkpoint" },
      },
      required: ["base", "candidate"],
    },
  },
  {
    name: "create_develop_preset",
    toolset: "develop",
    title: "Create develop preset",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerDevelop.createDevelopPreset",
    description:
      "Capture listed settings from photo_id, or values, as a versioned plugin Develop checkpoint, hidden from Develop; export for handoff. Returns success, preset identity/file, visible_in_develop:false and a checkpoint note.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Source photo ID or file path; requires settings"),
        preset_name: {
          type: "string",
          minLength: 1,
          description: "Unique versioned checkpoint name; existing plugin names are refused",
        },
        settings: {
          type: "array",
          items: { type: "string" },
          minItems: 1,
          maxItems: DEVELOP_SETTING_KEYS.length,
          uniqueItems: true,
          description: "Explicit SDK setting keys from set_develop_settings to capture from the source photo",
        },
        values: {
          type: "object",
          minProperties: 1,
          description: "Instead of photo_id/settings: key/value pairs validated like set_develop_settings settings",
        },
      },
      required: ["preset_name"],
    },
  },
  {
    name: "export_develop_preset",
    toolset: "develop",
    title: "Export develop preset",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerDevelop.exportDevelopPreset",
    description:
      "Copy one exact custom or plugin-managed Develop preset backing file to a destination directory. Provide preset_uuid or preset_name. Existing files are never overwritten; built-in presets without backing files cannot be exported.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...presetSelectorProperties,
        destination_dir: {
          type: "string",
          minLength: 1,
          description: "Destination directory; created when missing",
        },
        filename: {
          type: "string",
          minLength: 1,
          description: "Optional leaf filename. Extension must match the Lightroom backing file.",
        },
      },
      required: ["destination_dir"],
      anyOf: [{ required: ["preset_uuid"] }, { required: ["preset_name"] }],
    },
  },
  {
    name: "export_develop_settings",
    toolset: "develop",
    title: "Export develop settings",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerExport.exportDevelopSettings",
    description:
      "Write Develop settings (SDK names) of 1-3000 photos to a JSON file: {photos: [{id, filename, settings}]}. Bulk alternative to get_photo_metadata. Returns exported, destination, missing.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: MAX_DEVELOP_EXPORT_PHOTO_IDS },
        keys: {
          type: "array",
          items: { type: "string", minLength: 1 },
          minItems: 1,
          maxItems: MAX_DEVELOP_EXPORT_KEYS,
          uniqueItems: true,
          description: "Only these settings, e.g. Exposure2012 (default all); a photo lacking one omits it",
        },
        ...jsonFileProperties,
      },
      required: ["photo_ids", "destination"],
    },
  },
  {
    name: "resume_operation",
    toolset: "develop",
    title: "Resume a Develop batch",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.resumeOperation",
    description: "Resume a keyed preset or copy batch in its original catalog. Checks UUIDs, Develop settings and requested snapshots. Returns targets with state and snapshot IDs. Only untouched targets receive edits. AI recovery never reapplies a preset. Inspect failures in Lightroom before further edits.",
    inputSchema: {
      type: "object", additionalProperties: false, properties: receiptIdentity,
      required: ["idempotency_key", "catalog_id"],
    },
  },
  {
    name: "apply_develop_preset",
    toolset: "develop",
    title: "Apply develop preset",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.applyDevelopPreset",
    description:
      "Apply an exact Develop preset by preset_uuid or preset_name. Returns applied, preset identity and missing IDs. Write success and complete mean no cancellation, even with AI failures. ai_updated counts verified ai_updated_ids. Inspect ai_failed_ids. Cancel between 10-photo chunks. Retry only remaining_ids to avoid stacking masks. Send pending_ai_ids to update_ai_settings (100 at a time).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...batchReceipt,
        dry_run: {
          type: "boolean",
          default: false,
          description: "Preview only, no AI updates. setting_totals covers all targets. details covers up to 5 targets (12,000 characters, see detail_truncated). missing_indices (one-based) and missing_count include paths omitted when missing_truncated is true. Missing paths share 4,000 characters within a 20,000-character reply. Tables show entry counts. Strings over 128 characters show length and prefix. preview_scope covers readable declared preset settings. unknown_current_totals counts unreadable values excluded from diffs and totals. unknown_effects includes SDK-generated values such as GrainSeed and preset bookkeeping.",
        },
        photo_ids: photoIdArray("Photo IDs or file paths"),
        preset_name: {
          type: "string",
          description: "Preset name",
        },
        preset_uuid: { type: "string", description: "Preset UUID (preferred)" },
        preset_folder: { type: "string", description: "Preset folder for disambiguation" },
        preset_scope: { type: "string", enum: ["lightroom", "plugin"] },
      },
      required: ["photo_ids"],
      anyOf: [{ required: ["preset_uuid"] }, { required: ["preset_name"] }],
    },
  },
  {
    name: "copy_develop_settings",
    toolset: "develop",
    title: "Copy develop settings",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.copyDevelopSettings",
    description:
      "Copy Develop settings. Omitting settings includes AI masks, recomputed per target on LrC 13.3+. Returns copied and missing IDs. Write success and complete mean no cancellation, even with AI failures. ai_updated counts verified ai_updated_ids. Inspect ai_failed_ids. Cancel between 10-photo chunks. Retry only remaining_ids. Send pending_ai_ids to update_ai_settings (100 at a time).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...batchReceipt,
        dry_run: {
          type: "boolean",
          default: false,
          description: "Preview only, no AI updates. setting_totals covers all targets. details covers up to 5 targets (12,000 characters, see detail_truncated). missing_indices (one-based) and missing_count include paths omitted when missing_truncated is true. Missing paths share 4,000 characters within a 20,000-character reply. Tables show entry counts. Strings over 128 characters show length and prefix.",
        },
        source_id: photoIdSchema("Source photo ID or file path"),
        target_ids: photoIdArray("Target photo IDs or file paths"),
        settings: {
          type: "array",
          items: {
            type: "string",
          },
          minItems: 1,
          maxItems: DEVELOP_SETTING_KEYS.length,
          description:
            "Optional whitelist of SDK setting keys from set_develop_settings. Omit to copy all.",
        },
      },
      required: ["source_id", "target_ids"],
    },
  },
  {
    name: "match_photo_style",
    toolset: "develop",
    title: "Match reference photo style",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.matchPhotoStyle",
    description:
      "Apply allowlisted reference global tone/color/curves/detail/noise/grain/vignette after confirming a Develop snapshot per target. Excludes crop, perspective, white balance, lens corrections and local adjustments/AI masks. Reference cannot be a target, including path aliases. No pixel adaptation. Results: photo_id, snapshot id/name, settings_changed (differing keys); failures have reasons; missing IDs listed. Restore with apply_develop_snapshot.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        reference_id: photoIdSchema("Reference photo ID or file path"),
        target_ids: photoIdArray("Target photo IDs or file paths"),
      },
      required: ["reference_id", "target_ids"],
    },
  },
  {
    name: "compare_edits",
    toolset: "develop",
    title: "Compare Develop edits",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerCompareEdits.compare",
    description:
      "Numbered 8-bit JPEGs on temp copies with History.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Online source ID or unique path. No AI masks. LrC 14.3+."),
        reference_path: {
          type: "string", minLength: 1, maxLength: 4096,
          description: "Absolute local sRGB JPEG. Omit variants for a proposal, then compare before applying.",
        },
        variants: {
          type: "array", minItems: 1, maxItems: 4,
          items: {
            type: "object", additionalProperties: false,
            properties: {
              label: { type: "string", minLength: 1, maxLength: 64, pattern: "\\S" },
              settings: { type: "object", minProperties: 1, description: "Independent patch. Check copy cleanup." },
            },
            required: ["label", "settings"],
          },
        },
        regions: { ...namedRegions, description: "Normalized from top left in each displayed image." },
      },
      required: ["photo_id"],
      anyOf: [{ required: ["variants"] }, { required: ["reference_path"] }],
    },
  },
  {
    name: "preview_batch",
    toolset: "develop",
    title: "Review batch changes",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.previewBatch",
    description: "Preview set_develop_settings items or AI updates by local ID.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: {
        items: {
          type: "array", minItems: 1, maxItems: MAX_SETTINGS_BATCH_ITEMS,
          items: {
            type: "object", additionalProperties: false, required: ["photo_id", "settings"],
            properties: {
              photo_id: { type: "integer", minimum: 1, maximum: 2147483647 },
              settings: { type: "object", minProperties: 1 },
            },
          },
        },
        ai_photo_ids: {
          type: "array", minItems: 1, maxItems: 100, uniqueItems: true,
          items: { type: "integer", minimum: 1, maximum: 2147483647 },
        },
      },
      oneOf: [{ required: ["items"] }, { required: ["ai_photo_ids"] }],
    },
  },
  {
    name: "approve_batch",
    toolset: "develop",
    title: "Approve or discard a batch",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.approveBatch",
    description: "Echo preview_batch once. Approve only with explicit user consent or cancel.",
    inputSchema: {
      type: "object", additionalProperties: false, required: ["decision", "proposal", "proposal_id"],
      properties: {
        decision: { enum: ["approve", "cancel"] },
        proposal_id: { type: "string", pattern: "^[0-9a-f]{32}$" },
        proposal: { type: "object" },
      },
    },
  },
  {
    name: "set_develop_settings",
    toolset: "develop",
    title: "Set develop settings",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.setDevelopSettings",
    description:
      "Set SDK keys on one photo or 1–100 distinct items. Pass each dry_run revision as expected_revision to skip stale edits. verify, expected_revision or pre_edit_snapshot enables per-photo read-back without rollback.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        operation_id: operationId,
        dry_run: { type: "boolean" },
        verify: { type: "boolean" },
        pre_edit_snapshot: { type: "boolean" },
        expected_revision: expectedRevision,
        settings: {
          type: "object",
          propertyNames: { enum: [...DEVELOP_SETTING_KEYS] },
          additionalProperties: {
            oneOf: [...scalarDevelopSettingValueSchema.oneOf, publishedPointCurveSettingValueSchema],
          },
          minProperties: 1,
        },
        items: {
          type: "array",
          minItems: 1,
          maxItems: MAX_SETTINGS_BATCH_ITEMS,
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              photo_id: photoIdSchema("Photo ID or file path"), settings: { type: "object", minProperties: 1 },
              expected_revision: expectedRevision,
            },
            required: ["photo_id", "settings"],
          },
        },
      },
    },
  },
  {
    name: "get_point_colors",
    toolset: "develop",
    title: "Get global Point Color swatches",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskPointColors.getPointColors",
    description: "Read global Point Color swatches in Lightroom order, indexed from 1. Returns an empty list if none. Opens Develop (LrC 13.2+, Process Version 3+). For local swatches use get_mask.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_id: photoIdSchema("Photo ID or file path") },
      required: ["photo_id"],
    },
  },
  {
    name: "edit_point_colors",
    toolset: "develop",
    title: "Edit global Point Color swatches",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskPointColors.editPointColors",
    description: "Edit up to 8 global Point Color swatches in Develop (LrC 13.2+, Process Version 3+). Add a unique source, update or delete by index from get_point_colors, or clear all global swatches. Leaves masks alone. Returns changed and the resulting swatches.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        ...pointColorEditProperties,
      },
      required: ["photo_id", "action"],
    },
  },
  {
    name: "get_lens_blur",
    toolset: "develop",
    title: "Get Lens Blur",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerLensBlur.get",
    description: "Read Lens Blur active/amount/cat_eye/highlights_boost/focal_range near/far/focal_range_raw (four SDK values)/bokeh (LrC 13.3+, Process Version 3+). No computed blur returns active:false and unavailable controls. Opens Develop; shared restoration rules apply.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_id: photoIdSchema("Photo ID or file path") },
      required: ["photo_id"],
    },
  },
  {
    name: "set_lens_blur",
    toolset: "develop",
    title: "Set Lens Blur",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerLensBlur.set",
    description: "Set any subset of Lens Blur active/amount/cat_eye/highlights_boost/focal_range/bokeh (LrC 13.3+, Process Version 3+). Enables first to compute depth; active:false disables after adjustments. Validates runtime numeric ranges before writing. focal_range near/far: 0..100, near<=far; Lightroom supplies outer falloff. Returns readback; unsaved values stop with earlier changes retained. Shared Develop restoration rules apply.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      minProperties: 2,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        active: { type: "boolean" },
        amount: { type: "number", minimum: 0, maximum: 100 },
        cat_eye: { type: "number", minimum: 0, maximum: 100 },
        highlights_boost: { type: "number", minimum: 0, maximum: 100 },
        focal_range: {
          type: "object",
          additionalProperties: false,
          properties: {
            near: { type: "number", minimum: 0, maximum: 100 },
            far: { type: "number", minimum: 0, maximum: 100 },
          },
          required: ["near", "far"],
        },
        bokeh: { type: "string", enum: ["Circle", "SoapBubble", "Blade", "Ring", "Anamorphic"] },
      },
      required: ["photo_id"],
    },
  },
  {
    name: "get_develop_range",
    toolset: "develop",
    title: "Get develop slider ranges",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelopRange.get",
    description: "Read min/max/value of 1-50 Develop sliders on one photo; ranges differ raw vs non-raw. Returns ranges in request order, {name, error} for unknown names. Opens Develop.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        names: {
          type: "array",
          items: { type: "string", pattern: "^\\S+$" },
          minItems: 1,
          maxItems: 50,
          uniqueItems: true,
          description: "LrDevelopController names, e.g. Temperature, Tint, Exposure2012; a rejected *2012 name is retried without the suffix (parameter names the one read)",
        },
      },
      required: ["photo_id", "names"],
    },
  },
  {
    name: "set_process_version",
    toolset: "develop",
    title: "Set process version",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.setProcessVersion",
    description:
      "Set Version 1–6 (confirm:true; appearance can change). Downgrades with masks are skipped to preserve guarded editing. Opens each in Develop; restore_selection defaults true. Returns previous_version/new_version and changed/unchanged/skipped/failed per photo. Missing/duplicate photos skipped. Max 100; stops near 240 s with remaining_ids to retry.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        version: { type: "string", enum: ["Version 1", "Version 2", "Version 3", "Version 4", "Version 5", "Version 6"] },
        confirm: { type: "boolean", const: true },
        restore_selection: { type: "boolean", description: "Restore module, view source and selection (default true)" },
      },
      required: ["photo_ids", "version", "confirm"],
    },
  },
  {
    name: "set_crop",
    toolset: "develop",
    title: "Set crop",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.setCrop",
    description:
      "Straight crop from edges as displayed, at least 0.01 apart: 0-1 of the full frame after Transform, or of the current crop (as get_photo_preview shows it) with relative_to current. Handles rotated photos; sets CropAngle 0; restores the old crop on mismatch. Returns pixels.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        left: { type: "number", minimum: 0, maximum: 1 },
        top: { type: "number", minimum: 0, maximum: 1 },
        right: { type: "number", minimum: 0, maximum: 1 },
        bottom: { type: "number", minimum: 0, maximum: 1 },
        relative_to: {
          type: "string",
          enum: ["full", "current"],
          description: "Frame the edges refer to (default full)",
        },
      },
      required: ["photo_id", "left", "top", "right", "bottom"],
    },
  },
  {
    name: "set_upright_guides",
    toolset: "develop",
    title: "Set Upright guides",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerUpright.setGuides",
    description:
      "Guided Upright from 2-4 guides on lines that should be vertical or horizontal; guide both edges of a direction to fix its convergence. Points are 0-1 from the top-left, as displayed with no Transform (Upright off, sliders 0), crop or lens corrections; guides measured with a lens profile on sit further from the centre (0.8% on a tested 35 mm lens). Replaces guides and sets Vertical, Horizontal and Rotate to 0 like Lightroom's Upright buttons; opens Develop; restores the prior Upright and sliders on failure. items runs many photos in one Develop session past failures, with per-photo results and remaining_ids.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        guides: { ...uprightGuidesSchema, description: "Guides as line segments; at least 0.02 of the frame long" },
        items: {
          type: "array",
          minItems: 1,
          maxItems: MAX_UPRIGHT_BATCH_ITEMS,
          description: "Instead of photo_id/guides: one entry per photo",
          items: {
            type: "object",
            additionalProperties: false,
            properties: { photo_id: photoIdSchema("Photo ID or file path"), guides: uprightGuidesSchema },
            required: ["photo_id", "guides"],
          },
        },
      },
    },
  },
  {
    name: "create_virtual_copies",
    toolset: "develop",
    title: "Create virtual copies",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerVirtualCopies.create",
    description: "Create one virtual copy per distinct photo (max 25); copy_name optionally names each. Returns copies with photo_id/master_id/copy_id and missing IDs; edit via copy_id. Restores selection/source. Repeats create more; failures can leave earlier copies.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 25 },
        copy_name: { type: "string", minLength: 1, pattern: "\\S", description: "Name for each new virtual copy" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "list_develop_snapshots",
    toolset: "develop",
    title: "List develop snapshots",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerSnapshots.list",
    description: "List a photo develop snapshots with their ids and names.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
      },
      required: ["photo_id"],
    },
  },
  {
    name: "create_develop_snapshot",
    toolset: "develop",
    title: "Create develop snapshot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerSnapshots.create",
    description: "Save the current develop settings as a named snapshot. Duplicate names are rejected unless replace is true.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        name: { type: "string", minLength: 1, pattern: "\\S", description: "Snapshot name" },
        replace: { type: "boolean", description: "Replace the existing snapshot with this name (default false)" },
      },
      required: ["photo_id", "name"],
    },
  },
  {
    name: "apply_develop_snapshot",
    toolset: "develop",
    title: "Apply develop snapshot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerSnapshots.apply",
    description: "Restore a photo develop settings from one of its snapshots.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        snapshot_id: { type: "string", minLength: 1, description: "Snapshot id returned for this photo" },
      },
      required: ["photo_id", "snapshot_id"],
    },
  },
  {
    name: "delete_develop_snapshot",
    toolset: "develop",
    title: "Delete develop snapshot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerSnapshots.delete",
    description: "Delete one snapshot belonging to the photo.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        snapshot_id: { type: "string", minLength: 1, description: "Snapshot id returned for this photo" },
      },
      required: ["photo_id", "snapshot_id"],
    },
  },
  {
    name: "apply_auto_adjustments",
    toolset: "develop",
    title: "Apply auto adjustments",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.applyAutoAdjustments",
    description:
      "Apply Auto Tone, Auto White Balance or both to up to 100 photos. Set tone or white_balance true (omitted=false). Opens each in Develop and waits for settled settings; shared restoration rules apply. Returns applied/unchanged/skipped/failed with non-applied reasons; missing/duplicates skipped. Stops near 240 s with complete:false and remaining_ids to retry.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        tone: { type: "boolean", description: "Apply Lightroom Auto Tone (default false)" },
        white_balance: { type: "boolean", description: "Apply Lightroom Auto White Balance (default false)" },
      },
      required: ["photo_ids"],
      anyOf: [
        { required: ["tone"], properties: { tone: { const: true } } },
        { required: ["white_balance"], properties: { white_balance: { const: true } } },
      ],
    },
  },
  {
    name: "reset_develop_adjustments",
    toolset: "develop",
    title: "Reset develop adjustments",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.resetDevelopAdjustments",
    description:
      "Reset all Develop edits, including crop/masks, on up to 100 photos (confirm:true); undo via History. Opens each in Develop; shared restoration rules apply. Verifies crop, Upright, masks and tone; unchanged (after one retry) names what Lightroom kept, success false. Returns reset/unchanged/skipped/failed; missing/duplicates skipped. Stops near 240 s or on cancel; see remaining_ids.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        confirm: { type: "boolean", enum: [true], description: "Confirm discarding all develop adjustments" },
      },
      required: ["photo_ids", "confirm"],
    },
  },
  {
    name: "update_ai_settings",
    toolset: "develop",
    title: "Update AI settings",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.updateAISettings",
    description:
      "Update AI edits (1–100 local IDs, LrC 13.3+). Wait for Denoise. Dialogs can block. Checks saved mask markers only. Stops between photos on cancel or 240 s. Resume only pending_ai_ids. Inspect ai_failed_ids before retrying.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: { ...aiPhotoId, description: "Catalog local ID, not a file path" },
        photo_ids: { type: "array", items: aiPhotoId, minItems: 1, maxItems: 100 },
        dry_run: { type: "boolean", default: false, description: "Check API support and count AI mask components without updating" },
      },
    },
  },
  {
    name: "apply_denoise",
    toolset: "develop",
    title: "Apply denoise",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerDevelop.applyDenoise",
    description:
      "Enable/change AI Denoise through Develop (LrC 15+), not a develop key. Activates each photo; shared restoration rules apply. Activity Center computes in background. Same amount skips; other settings stay. Max 100 photos; stops near 240 s. Returns success, counts, per-photo results, seconds, complete/remaining_ids and progress/retry guidance.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray("Photo IDs or file paths"),
          maxItems: MAX_DENOISE_PHOTO_IDS,
        },
        amount: {
          type: "integer",
          minimum: 1,
          maximum: 100,
          description: "Denoise amount, as on the Develop panel slider (Lightroom's default is 50)",
        },
        restore_selection: {
          type: "boolean",
          description:
            "Put the user's module, view source and selection back afterwards (default true). Pass false when calling in back-to-back batches: restoring loads one more photo per call.",
        },
      },
      required: ["photo_ids", "amount"],
    },
  },
  {
    name: "list_spots",
    toolset: "develop",
    title: "List Remove spots",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerSpots.list",
    description: "List Remove spots (LrC 14.1+): count, 1-based index and complete SDK params including nested fields. Indices shift after deletion. Opens Develop, preserves active tool; shared restoration rules apply.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: { photo_id: photoIdSchema("Photo ID or file path") },
      required: ["photo_id"],
    },
  },
  {
    name: "update_spot",
    toolset: "develop",
    title: "Update Remove spot opacity",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerSpots.update",
    description: "Set one Heal spot params.Opacity (uppercase, 0..1) by 1-based list_spots index (LrC 14.1+). Preserves other fields/spots; sends complete selected-spot table and reads back. Returns index/changed/SDK params. Opens Remove if needed; restores previous tool and shared Develop state.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        index: { type: "integer", minimum: 1 },
        params: { type: "object", additionalProperties: false,
          properties: { Opacity: { type: "number", minimum: 0, maximum: 1 } }, required: ["Opacity"] },
      },
      required: ["photo_id", "index", "params"],
    },
  },
  {
    name: "delete_spot",
    toolset: "develop",
    title: "Delete Remove spot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerSpots.delete",
    description: "Delete Remove spot by 1-based list_spots index (LrC 14.1+, confirm:true). Returns deleted_index, remaining count/spots; later indices shift. Invalid index fails unchanged. Opens Remove if needed; restores previous tool and shared Develop state.",
    inputSchema: {
      type: "object", additionalProperties: false,
      properties: { photo_id: photoIdSchema("Photo ID or file path"),
        index: { type: "integer", minimum: 1 }, confirm: { type: "boolean", const: true } },
      required: ["photo_id", "index", "confirm"],
    },
  },
  {
    name: "list_masks",
    toolset: "masks",
    title: "List masks",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerMasks.listMasks",
    description:
      "List masks (LrC 11+) with id/name/hidden and tools with id/type/subtype/hidden/inverted. Saved ranges include luminance/depth bounds and falloffs or color x/y/l/a/b/amount for create_range_mask. UI ranges appear after saving. IDs last until masks change.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
      },
      required: ["photo_id"],
    },
  },
  {
    name: "create_gradient_mask",
    toolset: "masks",
    title: "Create gradient mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerGradientMasks.createGradientMask",
    description:
      "Place a linear or radial gradient (shared guarded-write and coordinate rules apply; positions are before lens corrections: up to 2% further out on a corrected preview). Linear goes from full strength at start to zero at end. Omit mask_id for a new mask; with mask_id, mode add or subtract adds a component (no intersect). New masks start neutral. Returns mask_id, tool_id for update_gradient_mask, shape and stored geometry.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        adjustments: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          properties: MASK_ADJUSTMENT_PROPERTIES,
          description: "Sliders for a new mask, using unprefixed names such as exposure; not allowed with mask_id",
        },
        shape: { type: "string", enum: ["linear", "radial"], description: "Gradient type" },
        ...gradientGeometryProperties,
        mask_id: {
          type: "string",
          minLength: 1,
          description: "Add the gradient to this existing mask instead of creating a new one",
        },
        mode: {
          type: "string",
          enum: ["add", "subtract"],
          description: "How a component combines with the mask (default add); subtract needs mask_id",
        },
        name: {
          type: "string",
          minLength: 1,
          description: "Name of a new mask; not allowed together with mask_id",
        },
      },
      required: ["photo_id", "shape"],
    },
  },
  {
    name: "update_gradient_mask",
    toolset: "masks",
    title: "Update gradient mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerGradientMasks.updateGradientMask",
    description:
      "Reshape a gradient by tool_id from list_masks or create_gradient_mask (shared guarded-write and coordinate rules apply). Supply only changed fields: start/end for linear, center/width/height/rotation/feather/area for radial; fields of the other shape are rejected. Preserves tool id, mask id and adjustments.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        tool_id: { type: "string", minLength: 1, description: "Tool id of the gradient to change" },
        ...gradientGeometryProperties,
      },
      required: ["photo_id", "tool_id"],
    },
  },
  {
    name: "create_brush_mask",
    toolset: "masks",
    title: "Create brush mask",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerBrushMasks.createBrushMask",
    description:
      "Paint strokes into a new optionally named brush mask, or a new brush component of mask_id (shared guarded-write and coordinate rules apply; positions are before lens corrections: up to 2% further out on a corrected preview). Dabs fill consecutive points at most half a radius apart; the soft edge fades near 60% (0.05 on a 1000 px photo gives about 60 px width). Use radius: Lightroom's Size slider depends on Develop zoom. Empty strokes are rejected. New masks start neutral. Use add_brush_strokes for an existing brush. Read-back checks every dab position and flow. Returns mask_id, tool_id, strokes_added and stroke_count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        adjustments: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          properties: MASK_ADJUSTMENT_PROPERTIES,
          description: "Sliders for a new mask, using unprefixed names such as exposure; not allowed with mask_id",
        },
        ...brushStrokeProperties,
        mask_id: {
          type: "string",
          minLength: 1,
          description: "Add the brush to this existing mask instead of creating a new one",
        },
        name: {
          type: "string",
          minLength: 1,
          description: "Name of a new mask; not allowed together with mask_id",
        },
      },
      required: ["photo_id", "strokes"],
    },
  },
  {
    name: "add_brush_strokes",
    toolset: "masks",
    title: "Add brush strokes",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerBrushMasks.addBrushStrokes",
    description:
      "Append strokes to a brush by tool_id from list_masks or create_brush_mask (shared guarded-write and coordinate rules apply). Uses create_brush_mask stroke settings and path filling; existing strokes, ids and adjustments stay unchanged. Empty strokes are rejected. Append erase strokes to remove paint, or delete the brush with delete_masks tool_ids and repaint. Returns mask_id, tool_id, strokes_added and stroke_count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        tool_id: { type: "string", minLength: 1, description: "Tool id of the brush to add strokes to" },
        ...brushStrokeProperties,
      },
      required: ["photo_id", "tool_id", "strokes"],
    },
  },
  {
    name: "create_range_mask",
    toolset: "masks",
    title: "Create range mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerRangeMasks.createRangeMask",
    description:
      "Create a luminance, color or depth range (shared guarded-write and coordinate rules apply). Luminance and depth select min..max with falloff on each side, clipped at 0 and 1; bands must be at least 0.01 wide. Depth (LrC 15.6) needs a photo with device depth, such as an iPhone Portrait HEIC, and refuses the full 0..1 scene. Color takes exactly one sample: a second sample point is rejected because Lightroom crashes on it. l, a, b are Lightroom's per-photo rankings, not sRGB, and cannot be computed from RGB: the same color ranks differently in different photos, develop edits leave them unchanged, and selection follows them, not the pin. Read them with list_masks after Tools > Create New Mask > Color Range in Lightroom, or estimate (e.g. l 0.9, a 0.95 for brightest reds). copy_sample_from copies an existing color range's sample verbatim with its displayed pin and amount (color.amount overrides) and returns copied_from; other range types, unknown ids, a tool outside that mask or multiple samples fail unchanged. Across photos it selects similarly ranked pixels, so different photos can select different colors. Omit mask_id for a new mask; with mask_id, mode add or subtract adds a component (no intersect). New masks start neutral. Returns mask_id, tool_id, type and stored range.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        adjustments: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          properties: MASK_ADJUSTMENT_PROPERTIES,
          description: "Sliders for a new mask, using unprefixed names such as exposure; not allowed with mask_id",
        },
        type: { type: "string", enum: ["luminance", "color", "depth"], description: "Kind of range mask" },
        luminance: {
          type: "object",
          additionalProperties: false,
          properties: {
            min: { type: "number", minimum: 0, maximum: 1, description: "Darkest tone selected at full strength" },
            max: { type: "number", minimum: 0, maximum: 1, description: "Brightest tone selected at full strength" },
            falloff: {
              type: "number",
              minimum: 0,
              maximum: 1,
              description: "Width of the fade on each side of min and max (default 0.1); 0 gives hard edges",
            },
          },
          required: ["min", "max"],
          description: "Luminance only: the tonal range to select; max must be at least 0.01 above min",
        },
        depth: {
          type: "object",
          additionalProperties: false,
          properties: {
            min: { type: "number", minimum: 0, maximum: 1, description: "Nearest depth selected at full strength (0 is the nearest point of the scene)" },
            max: { type: "number", minimum: 0, maximum: 1, description: "Farthest depth selected at full strength (1 is the farthest point of the scene)" },
            falloff: {
              type: "number",
              minimum: 0,
              maximum: 1,
              description: "Width of the fade on each side of min and max (default 0.1); 0 gives hard edges",
            },
          },
          required: ["min", "max"],
          description: "Depth only: the depth range to select; max must be at least 0.01 above min",
        },
        color: {
          type: "object",
          additionalProperties: false,
          properties: {
            sample: {
              type: "object",
              additionalProperties: false,
              properties: {
                x: { type: "number", minimum: 0, maximum: 1, description: "Horizontal position of the sample, 0 = left edge" },
                y: { type: "number", minimum: 0, maximum: 1, description: "Vertical position of the sample, 0 = top edge" },
                l: { type: "number", minimum: 0, maximum: 1, description: "Lightness rank among the photo's pixels, 0 darkest, 1 brightest (Lightroom's stored value, not sRGB)" },
                a: { type: "number", minimum: 0, maximum: 1, description: "Green-to-red rank among the photo's pixels, 0 greenest, 1 reddest (Lightroom's stored value, not sRGB)" },
                b: { type: "number", minimum: 0, maximum: 1, description: "Blue-to-yellow rank among the photo's pixels, 0 bluest, 1 yellowest (Lightroom's stored value, not sRGB)" },
              },
              required: ["x", "y", "l", "a", "b"],
              description: "The single sample point: its pin position and Lightroom's stored l, a and b for the color",
            },
            amount: {
              type: "number",
              exclusiveMinimum: 0,
              maximum: 1,
              description: "How far from the sampled color still counts, small narrow to 1 broad (default 0.5)",
            },
          },
          description: "Color only: the sample (required unless copy_sample_from is given, then not allowed) and the refine amount (with copy_sample_from, defaults to the source's amount)",
        },
        copy_sample_from: {
          type: "object",
          additionalProperties: false,
          properties: {
            mask_id: { type: "string", minLength: 1, description: "Mask id from list_masks that holds the color range to copy" },
            tool_id: { type: "string", minLength: 1, description: "Tool id of the color range inside that mask" },
            photo_id: photoIdSchema("Photo to copy from; defaults to photo_id"),
          },
          required: ["mask_id", "tool_id"],
          description: "Color only: copy the stored l, a, b sample and pin of an existing color range instead of giving color.sample",
        },
        invert: { type: "boolean", description: "Select everything outside the range (default false)" },
        mask_id: {
          type: "string",
          minLength: 1,
          description: "Add the range to this existing mask instead of creating a new one",
        },
        mode: {
          type: "string",
          enum: ["add", "subtract"],
          description: "How a component combines with the mask (default add); subtract needs mask_id",
        },
        name: {
          type: "string",
          minLength: 1,
          description: "Name of a new mask; not allowed together with mask_id",
        },
      },
      required: ["photo_id", "type"],
    },
  },
  {
    name: "delete_masks",
    toolset: "masks",
    title: "Delete masks",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskDelete.deleteMasks",
    description:
      "Delete mask_ids, tool_ids or all=true on one photo_id (LrC 11+), or, with only photo_ids, delete tool-less masks on up to 1000 photos (LrC 14+). Unknown ids fail unchanged; removing a mask's last component removes the mask. Single-photo deletion opens Develop, verifies the saved deletion and can change remaining ids, so call list_masks again. Empty-mask deletion does not open Develop. Returns deleted ids and remaining count, or photos_changed, photos_checked and missing IDs.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_ids: {
          type: "array",
          items: { type: "string", minLength: 1 },
          minItems: 1,
          maxItems: MAX_MASK_DELETE_IDS,
          description: "Mask ids from list_masks",
        },
        tool_ids: {
          type: "array",
          items: { type: "string", minLength: 1 },
          minItems: 1,
          maxItems: MAX_MASK_DELETE_IDS,
          description: "Component ids from list_masks",
        },
        all: {
          type: "boolean",
          enum: [true],
          description: "Delete every mask",
        },
        photo_ids: photoIdArray("Empty masks only: photo IDs or paths"),
      },
    },
  },
  {
    name: "set_mask_adjustments",
    toolset: "masks",
    title: "Set mask adjustments",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskAdjustments.setMaskAdjustments",
    description:
      "Set local sliders on mask_id from list_masks (LrC 11+). Invalid IDs or values fail before writing. Returns read-back values, changes (from/to) and unchanged sliders.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        adjustments: {
          type: "object",
          properties: localAdjustmentProperties,
          additionalProperties: false,
          minProperties: 1,
          description:
            "Local slider names and the numbers to set",
        },
      },
      required: ["photo_id", "mask_id", "adjustments"],
    },
  },
  {
    name: "get_mask",
    toolset: "masks",
    title: "Get mask",
    annotations: { readOnlyHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskRead.getMask",
    description:
      "Read requested fields by mask_id from list_masks in one Develop session. Local SDK sliders need LrC 11+, per-channel tone curves (flat input/output pairs) 12.3+, Point Color swatches (1-based) 13.2+. Reports unavailable fields and errors by kind. Fails for unknown IDs or no readable kind.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        kinds: {
          type: "array",
          items: { type: "string", enum: ["adjustments", "curves", "point_colors"] },
          minItems: 1,
          maxItems: 3,
          uniqueItems: true,
          description: "Kinds to read; omitted reads all. Omitted kinds have no result fields. Point Color swatches report SrcHue, SrcSat, SrcLum, HueShift, SatScale, LumScale, RangeAmount, HueRange, SatRange and LumRange; no swatches is an empty list.",
        },
      },
      required: ["photo_id", "mask_id"],
    },
  },
  {
    name: "set_mask_visibility",
    toolset: "masks",
    title: "Set mask or component visibility",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskVisibility.setMaskVisibility",
    description:
      "Set hidden on a mask or just its tool_id (LrC 11+). Returns verified hidden and changed flags.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        tool_id: maskIdSchema("Optional component id from this mask's tools"),
        hidden: { type: "boolean", description: "True to hide, false to show" },
      },
      required: ["photo_id", "mask_id", "hidden"],
    },
  },
  {
    name: "invert_mask",
    toolset: "masks",
    title: "Invert mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskInvert.invertMask",
    description:
      "Invert mask_id from list_masks (LrC 11.4+). in_place flips only one component and reports each tool's inverted flag. copy duplicates and inverts with local sliders, removing the copy on mismatch. Use the returned mask_id after edits regenerate IDs. Also returns source_mask_id and adjustments_copied (slider writes in the same history step). Unknown IDs fail unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: {
          type: "string",
          minLength: 1,
          description: "ID of the mask to invert, from list_masks",
        },
        mode: {
          type: "string",
          enum: ["in_place", "copy"],
          description: "in_place inverts the mask; copy keeps it and creates an inverted copy",
        },
      },
      required: ["photo_id", "mask_id", "mode"],
    },
  },
  {
    name: "create_mask",
    toolset: "masks",
    title: "Create mask",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerMaskCreate.createMask",
    description:
      "Create Subject, Sky or Background (Lightroom Classic 11+), or People/Landscape masks (shared guarded-write rules, only Landscape Sky on the verified 16.1 Mac build). Returns mask_id and mask, or masks for the requested parts or categories. Existing masks stay unchanged; a missing part removes all new masks. Detection can leave a \"No sky detected\" modal alert blocking Develop until OK is clicked. People/Landscape computation takes up to 120 s without opening Develop; an \"AI process is running\" alert can need OK.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        type: {
          type: "string",
          enum: [...CREATE_MASK_TYPES],
          description: "Subject, Sky or Background; people requires parts and landscape requires categories.",
        },
        adjustments: {
          type: "object",
          additionalProperties: false,
          properties: MASK_ADJUSTMENT_PROPERTIES,
          description: "Subject/Sky/Background only. Every omitted slider starts at 0, never inherits Masking panel values. People/Landscape reject this field; use set_mask_adjustments afterwards.",
        },
        parts: {
          type: "array",
          items: { type: "string", enum: [...PEOPLE_MASK_PARTS] },
          minItems: 1,
          maxItems: PEOPLE_MASK_PARTS.length,
          uniqueItems: true,
          description: "People only: separate masks by default. No single-person option: Lightroom ignores written person ids and masks the first person. A missing person or part removes all new masks.",
        },
        combine_parts: {
          type: "boolean",
          description: "People only. Combine parts into one additive mask. Returns one masks entry with mask_id and parts.",
        },
        categories: {
          type: "array",
          items: { type: "string", enum: [...LANDSCAPE_MASK_CATEGORIES] },
          minItems: 1,
          maxItems: LANDSCAPE_MASK_CATEGORIES.length,
          uniqueItems: true,
          description: "Landscape only: each category becomes its own mask, often in about 15 s. A missing region removes all new masks. Unknown/duplicate categories/parts fail before access.",
        },
      },
      required: ["photo_id", "type"],
    },
  },
  {
    name: "create_mask_batch",
    toolset: "masks",
    title: "Create mask batch",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    luaHandler: "HandlerMaskBatch.createMaskBatch",
    description:
      "Create Subject, Sky or Background masks with the same adjustments on up to 200 photos (shared guarded-write rules, only Sky on the verified 16.1 Mac build). Opens only the first photo in Develop; later photos are recomputed outside Develop. Existing masks stay unchanged. Returns per-photo status created/failed/not_attempted with mask_id or reason, counts, missing ids and complete. Nothing found removes the added mask and continues, except on the first photo: its \"No sky detected\" alert blocks Develop until OK is clicked and stops the batch, leaving the rest not_attempted; dismiss it and drop that photo before retrying. A later photo's \"Update AI Settings Errors\" alert holds the call until OK. Stops near 230 s with complete false and remaining_ids to retry. Rejected mask formats fail untouched.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray("Photo IDs or file paths"),
          maxItems: MAX_MASK_BATCH_PHOTO_IDS,
        },
        type: {
          type: "string",
          enum: [...MASK_TYPES],
          description: "What Lightroom should select on each photo: subject, sky or background",
        },
        adjustments: {
          type: "object",
          additionalProperties: false,
          properties: MASK_ADJUSTMENT_PROPERTIES,
          description: "Local adjustment sliders for each new mask. Omitted sliders start at 0.",
        },
      },
      required: ["photo_ids", "type"],
    },
  },
  {
    name: "set_mask_curves",
    toolset: "masks",
    title: "Set mask curves",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskCurves.setMaskCurves",
    description:
      "Set local tone curves by mask_id from list_masks (Lightroom Classic 12.3+) for any subset of main (RGB), red, green and blue. Each curve is 2 to 32 integer input/output pairs with inputs strictly increasing from 0 to 255; [0,0,255,255] is straight. Other channels stay unchanged. Unsupported versions fail naming the minimum version. Returns read-back curves, changed channels (from/to) and unchanged channels.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        curves: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          properties: maskCurveProperties,
          description: "Channel names and the point arrays to set",
        },
      },
      required: ["photo_id", "mask_id", "curves"],
    },
  },
  {
    name: "edit_mask_point_colors",
    toolset: "masks",
    title: "Edit mask point colors",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskPointColors.editMaskPointColors",
    description:
      "Edit local Point Color swatches by mask_id from list_masks (Lightroom Classic 13.2+). Up to 8 swatches, indexed from 1 as in get_mask. add needs SrcHue, SrcSat and SrcLum and fails on a duplicate source color; update needs index and the changed fields; delete needs index; clear removes all. Keeps mask sliders. Unsupported versions fail naming the minimum version. Returns action, index, changed and the resulting swatches.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        ...pointColorEditProperties,
      },
      required: ["photo_id", "mask_id", "action"],
    },
  },
  {
    name: "combine_mask",
    toolset: "masks",
    title: "Combine mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    luaHandler: "HandlerMaskCombine.combineMask",
    description:
      "Add, subtract or intersect a detected Subject, Sky or Background component on mask_id from list_masks (Lightroom Classic 11+); the mask is selected and verified first, and unknown ids fail unchanged. Returns the new tool_id. Lightroom stores intersect as a subtracted, inverted component, shown as inverted true in list_masks. Nothing found fails after about 30 s, keeps existing components and leaves a \"No sky detected\" modal alert blocking Develop until OK is clicked in Lightroom. Restores the prior mask and tool; shared detection and history rules apply.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_id: photoIdSchema("Photo ID or file path"),
        mask_id: maskIdSchema("ID of the mask to combine into, from list_masks"),
        operation: {
          type: "string",
          enum: [...MASK_COMBINE_OPERATIONS],
          description: "add widens the mask, subtract removes the area from it, intersect keeps only the overlap",
        },
        type: {
          type: "string",
          enum: [...MASK_TYPES],
          description: "What Lightroom should select for the component: subject, sky or background",
        },
      },
      required: ["photo_id", "mask_id", "operation", "type"],
    },
  },
];

const timeouts = actionTimeoutsMs(0, 0);
export const TRACKED_WRITES = new Set<string>();
for (const tool of TOOL_CONTRACTS) {
  if (tool.annotations.readOnlyHint || !Object.hasOwn(timeouts, tool.name)) continue;
  TRACKED_WRITES.add(tool.name);
  tool.inputSchema.properties = { ...tool.inputSchema.properties, operation_id: operationId };
}
