import { createHash, createHmac, randomBytes } from "node:crypto";
import { Server } from "@modelcontextprotocol/server";
import type { ToolCaller } from "./broker.js";
import { createCallToolHandler, SAVE_TO_TOOLS, type ToolHandlerDeps } from "./tool-handler.js";
import { checkedDevelopWrite, TOOL_CONTRACTS, TRACKED_WRITES } from "./tool-contracts.js";
import { parseToolsets, type Toolset } from "./toolsets.js";
import { listToolsHandler, READ_ONLY_REFUSED_ARGUMENTS } from "./list-tools-handler.js";
import { VERSION } from "./version.js";
import { registerApps } from "./mcp-apps.js";
import { BatchReviews } from "./batch-review.js";
import { getSkillPrompt, SKILL_PROMPTS } from "./skill-prompt.js";
import { SERVER_INSTRUCTIONS } from "./server-instructions.js";
import { parseReadOnly } from "./read-only.js";
import { visualIndex } from "./visual-index.js";
import { immichSearch } from "./immich.js";
import { focusFinder } from "./duplicate-groups.js";
import { ALLOWED_CATALOGS_ENV, parseAllowedCatalogs, refuseOutsideAllowedCatalogs, type CatalogGuard } from "./catalog-guard.js";

export type ServerDeps = ToolHandlerDeps | { callTool: ToolCaller };

export interface ServerOptions {
  receiptSecret?: string;
  toolsets?: readonly Toolset[];
  readOnly?: boolean;
  allowedCatalogs?: CatalogGuard | null;
}

export function createMcpServer(deps: ServerDeps, options: ServerOptions = {}): Server {
  const enabledToolsets = new Set<Toolset>(["core", ...(options.toolsets ?? parseToolsets())]);
  const readOnly = options.readOnly ?? parseReadOnly(process.env.LIGHTROOM_MCP_READ_ONLY);
  const allowedCatalogs = options.allowedCatalogs === undefined
    ? parseAllowedCatalogs(process.env[ALLOWED_CATALOGS_ENV])
    : options.allowedCatalogs;
  const writeTools = new Set(TOOL_CONTRACTS.filter((tool) => !tool.annotations.readOnlyHint).map((tool) => tool.name));
  const writes = (name: string, args: unknown): boolean => writeTools.has(name)
    || (typeof args === "object" && args !== null
      && (READ_ONLY_REFUSED_ARGUMENTS[name] ?? []).some((key) => key in args));
  const tools = listToolsHandler(enabledToolsets, readOnly);
  const allowedTools = new Set(tools.tools.map((tool) => tool.name));
  const knownTools = new Set(TOOL_CONTRACTS.map((tool) => tool.name));
  const hiddenTools = new Map(TOOL_CONTRACTS.filter((tool) => !enabledToolsets.has(tool.toolset))
    .map((tool) => [tool.name, tool.toolset]));
  const server = new Server(
    { name: "lightroom-mcp-server", version: VERSION },
    { capabilities: { tools: {}, prompts: {}, resources: {} }, instructions: SERVER_INSTRUCTIONS },
  );

  const supportsApps = registerApps(server, tools.tools);
  const batches = new BatchReviews();
  server.setRequestHandler("prompts/list", async () => ({ prompts: SKILL_PROMPTS }));
  server.setRequestHandler("prompts/get", async (request) => getSkillPrompt(request.params.name));

  const callTool = "callTool" in deps ? deps.callTool : createCallToolHandler(deps);
  // Keep the index, runtime and processing consent local to this stdio client.
  const visual = visualIndex(callTool, process.env, undefined, allowedTools.has("apply_photo_suggestions"));
  const immich = immichSearch(callTool);
  const focus = focusFinder(callTool);
  // The key stays with this stdio caller across broker elections. Even a
  // public ID copied from another caller maps to a different plug-in entry.
  const operationSecret = randomBytes(32);
  const receiptSecret = options.receiptSecret ?? process.env.LIGHTROOM_MCP_RECEIPT_SECRET;
  server.setRequestHandler("tools/call", async (request, ctx) => {
    const { name, arguments: args } = request.params;
    if (readOnly && !allowedTools.has(name)) {
      return { isError: true, content: [{ type: "text", text: `Tool "${name}" is unavailable in read-only mode (LIGHTROOM_MCP_READ_ONLY or --read-only) with the selected toolsets. Only listed read tools can be called. Change the settings and restart the server to enable other tools.` }] };
    }
    if (readOnly && SAVE_TO_TOOLS.has(name) && typeof args === "object" && args !== null && "save_to" in args) {
      return { isError: true, content: [{ type: "text", text: "save_to writes files, which read-only mode does not allow; call without save_to to get the image." }] };
    }
    if (readOnly && name === "get_photo_preview" && typeof args === "object" && args !== null && "render" in args) {
      return { isError: true, content: [{ type: "text", text: "render \"export\" adds an export to the photo's History, which read-only mode does not allow." }] };
    }
    if (!knownTools.has(name)) {
      return { isError: true, content: [{ type: "text", text: `Unknown tool "${name}".` }] };
    }
    const toolset = hiddenTools.get(name);
    if (toolset) {
      return { isError: true, content: [{ type: "text", text: `Tool "${name}" is disabled. Enable "${toolset}" in LIGHTROOM_MCP_TOOLSETS or --toolsets and restart the server.` }] };
    }
    const lookup = name === "get_operation_status";
    if (allowedCatalogs && (lookup || writes(name, args))) {
      const refused = await refuseOutsideAllowedCatalogs(allowedCatalogs, callTool, name, ctx.mcpReq.signal);
      if (refused) return refused;
    }
    const progressToken = request.params._meta?.progressToken;
    let params = args ?? {};
    if (name === "find_duplicate_groups" && "local_focus" in params && !enabledToolsets.has("analysis")) {
      return { isError: true, content: [{ type: "text", text: "Enable the analysis toolset for local_focus." }] };
    }
    if (name === "approve_batch") {
      try {
        const approval = batches.consume(params);
        if (!approval) {
          const cancelled = { cancelled: true, applied: 0 };
          return { content: [{ type: "text", text: JSON.stringify(cancelled) }],
            ...((server.getNegotiatedProtocolVersion() ?? "") >= "2025-06-18" ? { structuredContent: cancelled } : {}) };
        }
        params = approval;
      } catch (error) {
        return { isError: true, content: [{ type: "text", text: (error as Error).message }] };
      }
    }
    if (name === "resume_operation" || ((name === "apply_develop_preset" || name === "copy_develop_settings")
      && ("idempotency_key" in params || "catalog_id" in params || "pre_edit_snapshot" in params))) {
      const key = params.idempotency_key;
      if (typeof key !== "string" || !/^[0-9a-f]{64}$/.test(key) || !params.catalog_id || params.dry_run) {
        return { isError: true, content: [{ type: "text", text: "Require idempotency_key (64 lowercase hex digits) and catalog_id for a resumable write. Omit receipt options for dry_run." }] };
      }
      if (!receiptSecret || !/^[0-9a-f]{64}$/.test(receiptSecret)) {
        return { isError: true, content: [{ type: "text", text: "Configure LIGHTROOM_MCP_RECEIPT_SECRET with 64 random lowercase hex digits unique to this client. Keep it across restarts." }] };
      }
      // Separate lookup from ownership. A different caller reusing a public key
      // must hit the existing receipt and be refused before starting another edit.
      const lookupId = createHash("sha256").update(key).digest("hex").slice(0, 32);
      const owner = createHmac("sha256", receiptSecret).update(key).digest("hex").slice(0, 32);
      params = { ...params, idempotency_key: lookupId + owner };
    }
    let operationId: string | undefined;
    if (lookup || TRACKED_WRITES.has(name)
      || (name === "set_develop_settings" && ("operation_id" in params || checkedDevelopWrite(params)))) {
      const supplied = params.operation_id;
      const id = supplied === undefined && !lookup ? randomBytes(16).toString("hex") : supplied;
      if (typeof id !== "string" || !/^[0-9a-f]{32}$/.test(id)) {
        return { isError: true, content: [{ type: "text", text: "operation_id must be 32 lowercase hex digits" }] };
      }
      const key = createHmac("sha256", operationSecret).update(id).digest("hex").slice(0, 32);
      params = { ...params, operation_id: key };
      if (!lookup) {
        operationId = id;
        if (progressToken !== undefined) {
          await ctx.mcpReq.notify({ method: "notifications/progress", params: {
            progressToken, progress: 0, message: `operation_id=${id}`,
          } }).catch(() => {});
        }
      }
    }
    const invoke = name === "search_immich" ? immich
      : ["search_visual_index", "update_visual_index", "suggest_photo_metadata", "apply_photo_suggestions"].includes(name) ? visual
      : name === "find_duplicate_groups" && "local_focus" in params ? focus : callTool;
    const includeComparison = name === "compare_edits" && supportsApps();
    const { outcomeUnknown, comparison, ...result } = await invoke(name, params, {
      signal: ctx.mcpReq.signal,
      ...(includeComparison && { includeComparison }),
      onProgress: progressToken === undefined ? undefined : (progress) => {
        if (operationId && progress.progress <= 0) return;
        void ctx.mcpReq.notify({ method: "notifications/progress", params: { progressToken, ...progress } }).catch(() => {});
      },
    });
    if (includeComparison && !result.isError && comparison) {
      result._meta = { comparison, canApprove: allowedTools.has("set_develop_settings") };
    }
    if (name === "preview_batch" && !result.isError) {
      try {
        const preview = batches.preview(result.content[0].text, params, allowedTools.has("approve_batch"));
        result.content[0].text = JSON.stringify(preview);
        if (supportsApps()) result._meta = { canApprove: !!preview.proposal_id };
      } catch (error) {
        return { isError: true, content: [{ type: "text", text: (error as Error).message }] };
      }
    }
    if (name === "get_culling_board" && !result.isError && supportsApps()) {
      result._meta = { canFlag: allowedTools.has("set_rating_and_flag") };
    }
    if (operationId && outcomeUnknown) {
      return { ...result, content: [{ type: "text", text: `${result.content[0].text} Check get_operation_status with operation_id=${operationId} before retrying.` }] };
    }
    // Expand only at the client boundary. The broker has a 16 MiB frame limit,
    // and the first block already excludes preview bytes and indexes the images.
    const version = server.getNegotiatedProtocolVersion();
    if (result.isError || !version || version < "2025-06-18") return result;
    const text = result.content[0].text;
    if (!text.startsWith("{")) return result;
    try {
      return { ...result, structuredContent: JSON.parse(text) as Record<string, unknown> };
    } catch {
      // Preserve a non-JSON reply from a different bridge version.
      return result;
    }
  });

  return server;
}
