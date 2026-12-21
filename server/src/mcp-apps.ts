import type { Server, Tool } from "@modelcontextprotocol/server";
import { cullingBoard } from "./culling-board.js";
import { batchApp } from "./batch-app.js";
import { comparisonApp } from "./comparison-app.js";
import { LIBRARY_WRITES } from "./skill-content.js";

const checklist = {
  name: "Library write checklist",
  uri: "lightroom://skills/library-writes",
  mimeType: "text/markdown",
};
const mimeType = "text/html;profile=mcp-app";
const ui = { csp: { connectDomains: [], resourceDomains: [] } };
const apps = [
  { tool: "get_culling_board", uri: "ui://lightroom/culling-board-v1.html", name: "Lightroom culling board", text: cullingBoard },
  { tool: "preview_batch", uri: "ui://lightroom/batch-review-v1.html", name: "Lightroom batch review", text: batchApp },
  { tool: "compare_edits", uri: "ui://lightroom/comparison-v1.html", name: "Compare Develop edits", text: comparisonApp },
];

export function registerApps(server: Server, tools: Tool[]) {
  const available = apps.filter(app => tools.some(tool => app.tool === tool.name));
  function supported() {
    const extension = server.getClientCapabilities()?.extensions?.["io.modelcontextprotocol/ui"];
    return typeof extension === "object" && extension !== null && "mimeTypes" in extension
      && Array.isArray(extension.mimeTypes) && extension.mimeTypes.includes(mimeType);
  }

  server.setRequestHandler("tools/list", async () => ({
    tools: supported() ? tools.map(tool => {
      const app = available.find(item => item.tool === tool.name);
      return app ? { ...tool, _meta: { ui: { resourceUri: app.uri } } } : tool;
    }) : tools,
  }));
  server.setRequestHandler("resources/list", async () => ({
    resources: [
      checklist,
      ...(supported() ? available.map(({ name, uri }) => ({ name, uri, mimeType, _meta: { ui } })) : []),
    ],
  }));
  server.setRequestHandler("resources/read", async ({ params }) => {
    if (params.uri === checklist.uri) {
      return { contents: [{ uri: checklist.uri, mimeType: checklist.mimeType, text: LIBRARY_WRITES }] };
    }
    const app = available.find(item => item.uri === params.uri);
    if (!supported() || !app) throw new Error("Unknown UI resource");
    return { contents: [{ uri: app.uri, mimeType, text: app.text, _meta: { ui } }] };
  });
  return supported;
}
