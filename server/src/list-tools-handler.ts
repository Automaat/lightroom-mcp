import type { Tool } from "@modelcontextprotocol/server";
import type { Toolset } from "./toolsets.js";
import { TOOL_CONTRACTS } from "./tool-contracts.js";

export function publishedInputSchema(schema: Tool["inputSchema"]): Tool["inputSchema"] {
  const published = { ...schema };
  // Claude Code drops tools with root combinators; private validation keeps them.
  delete published.oneOf;
  delete published.anyOf;
  delete published.allOf;
  return published;
}

export const TOOL_DEFINITIONS: Tool[] = TOOL_CONTRACTS.map(
  ({ name, title, annotations, description, inputSchema, alwaysLoad }) => ({
    name,
    title,
    annotations,
    description,
    inputSchema: publishedInputSchema(inputSchema),
    ...(alwaysLoad ? { _meta: { "anthropic/alwaysLoad": true } } : {}),
  }),
);

// Arguments of read tools that write files or History; LIGHTROOM_MCP_READ_ONLY
// refuses them, so its tool list leaves them out.
export const READ_ONLY_REFUSED_ARGUMENTS: Readonly<Record<string, readonly string[]>> = {
  get_photo_preview: ["render", "save_to"],
  get_photo_previews: ["save_to"],
};

function withoutArguments(tool: Tool, refused?: readonly string[]): Tool {
  if (!refused) return tool;
  const properties = { ...tool.inputSchema.properties };
  for (const key of refused) delete properties[key];
  return { ...tool, inputSchema: { ...tool.inputSchema, properties } };
}

export function listToolsHandler(toolsets: ReadonlySet<Toolset> = new Set(["core"]), readOnly = false): { tools: Tool[] } {
  const tools = TOOL_DEFINITIONS.filter((_tool, index) => {
    const contract = TOOL_CONTRACTS[index];
    return toolsets.has(contract.toolset) && (!readOnly || contract.annotations.readOnlyHint === true);
  });
  return { tools: tools.map(tool => {
    if (tool.name === "find_duplicate_groups" && !toolsets.has("analysis")) return withoutArguments(tool, ["local_focus"]);
    return readOnly ? withoutArguments(tool, READ_ONLY_REFUSED_ARGUMENTS[tool.name]) : tool;
  }) };
}
