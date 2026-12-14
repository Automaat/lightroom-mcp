import { homedir } from "node:os";
import path from "node:path";
import type { ToolCaller } from "./broker.js";
import type { ToolResponse } from "./tool-handler.js";

export const ALLOWED_CATALOGS_ENV = "LIGHTROOM_MCP_ALLOWED_CATALOGS";

export interface CatalogGuard {
  platform: NodeJS.Platform;
  rules: ReadonlyArray<(normalizedPath: string) => boolean>;
}

function pathApi(platform: NodeJS.Platform): typeof path.posix {
  return platform === "win32" ? path.win32 : path.posix;
}

// macOS and Windows volumes are case-insensitive by default, and Lightroom
// hands back macOS paths in NFD while users type NFC.
export function normalizeCatalogPath(raw: string, platform: NodeJS.Platform = process.platform): string {
  let normalized = pathApi(platform).normalize(raw.normalize("NFC"));
  if (platform === "win32") normalized = normalized.replaceAll("\\", "/");
  if (platform === "win32" || platform === "darwin") normalized = normalized.toLowerCase();
  while (normalized.length > 1 && normalized.endsWith("/")) normalized = normalized.slice(0, -1);
  return normalized;
}

function globMatcher(pattern: string): (candidate: string) => boolean {
  const source = [...pattern].map((char) => {
    if (char === "*") return "[^/]*";
    if (char === "?") return "[^/]";
    return char.replace(/[\\^$.|+()[\]{}]/g, "\\$&");
  }).join("");
  const regex = new RegExp(`^${source}$`, "u");
  return (candidate) => regex.test(candidate);
}

function catalogAndFolders(normalizedPath: string): string[] {
  const candidates = [normalizedPath];
  let current = normalizedPath;
  for (;;) {
    const slash = current.lastIndexOf("/");
    if (slash < 0) break;
    const parent = slash === 0 ? "/" : current.slice(0, slash);
    if (parent === current) break;
    candidates.push(parent);
    current = parent;
  }
  return candidates;
}

function expandHome(entry: string, platform: NodeJS.Platform): string {
  if (entry === "~") return homedir();
  if (entry.startsWith("~/") || entry.startsWith("~\\")) return pathApi(platform).join(homedir(), entry.slice(2));
  return entry;
}

/**
 * Parses LIGHTROOM_MCP_ALLOWED_CATALOGS: catalog files, folders or `*`/`?`
 * patterns separated by `;` or new lines. An entry matches the catalog file
 * or any folder above it. Returns null when unset or empty, which leaves
 * writes unguarded.
 */
export function parseAllowedCatalogs(raw?: string, platform: NodeJS.Platform = process.platform): CatalogGuard | null {
  const entries = (raw ?? "").split(/[;\r\n]/).map((entry) => entry.trim()).filter((entry) => entry !== "");
  if (entries.length === 0) return null;
  const rules = entries.map((entry) => {
    const expanded = expandHome(entry, platform);
    if (!pathApi(platform).isAbsolute(expanded)) {
      throw new Error(`${ALLOWED_CATALOGS_ENV} entry "${entry}" is not an absolute path. Use full catalog file or folder paths, optionally with * or ?, separated by ; or new lines.`);
    }
    const normalized = normalizeCatalogPath(expanded, platform);
    const test = /[*?]/.test(normalized) ? globMatcher(normalized) : (candidate: string) => candidate === normalized;
    return (catalogPath: string) => catalogAndFolders(catalogPath).some(test);
  });
  return { platform, rules };
}

export function catalogAllowed(guard: CatalogGuard, catalogPath: string): boolean {
  const normalized = normalizeCatalogPath(catalogPath, guard.platform);
  return guard.rules.some((rule) => rule(normalized));
}

function parsedPath(text: string): unknown {
  try {
    const info: unknown = JSON.parse(text);
    return typeof info === "object" && info !== null && "path" in info ? info.path : undefined;
  } catch {
    return undefined;
  }
}

function refusal(text: string): ToolResponse {
  return { isError: true, content: [{ type: "text", text }] };
}

/**
 * Reads the open catalog through get_catalog_info and returns a refusal
 * unless it matches the guard. Nothing is cached: the user can open another
 * catalog between any two calls.
 */
export async function refuseOutsideAllowedCatalogs(
  guard: CatalogGuard, callTool: ToolCaller, name: string, signal?: AbortSignal,
): Promise<ToolResponse | null> {
  let detail: string;
  let catalogPath: unknown;
  try {
    const info = await callTool("get_catalog_info", {}, { signal });
    detail = info.content[0].text;
    if (!info.isError) catalogPath = parsedPath(detail);
  } catch (e) {
    detail = e instanceof Error ? e.message : String(e);
  }
  if (typeof catalogPath !== "string" || catalogPath === "") {
    return refusal(`Tool "${name}" was not run: ${ALLOWED_CATALOGS_ENV} is set and the open catalog could not be read (${detail}).`);
  }
  if (!catalogAllowed(guard, catalogPath)) {
    return refusal(`Tool "${name}" was not run: the open catalog ${catalogPath} is not allowed by ${ALLOWED_CATALOGS_ENV}. Open an allowed catalog in Lightroom, or change the setting and restart the server.`);
  }
  return null;
}
