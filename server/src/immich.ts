import { isAbsolute, normalize, sep } from "node:path";
import type { ToolCaller } from "./broker.js";
import { validateToolArgs } from "./validate-args.js";

interface Config {
  origin: string;
  api_key: string;
  catalog_id: string;
  immich_root: string;
  local_root: string;
}

interface Asset {
  id: string;
  originalPath?: string;
  isOffline?: boolean;
}

interface Results {
  items: Asset[];
  nextCursor?: string | null;
  nextPage?: string | null;
}

class SearchError extends Error {}

function safeParts(path: string) {
  return path.split("/").every(part => part && part !== "." && part !== ".."
    && !/[\\:\x00-\x1f]/.test(part) && !(sep === "\\" && /[. ]$/.test(part)));
}

function config(raw: string | undefined, catalog: string): Config {
  try {
    const value = JSON.parse(raw ?? "") as Config;
    const url = new URL(value.origin);
    if (url.origin === value.origin && (url.protocol === "https:"
      || (url.protocol === "http:" && url.hostname === "127.0.0.1"))
      && value.catalog_id === catalog && typeof value.api_key === "string" && /^[!-~]{1,512}$/.test(value.api_key)
      && value.immich_root.startsWith("/") && safeParts(value.immich_root.slice(1))
      && isAbsolute(value.local_root) && normalize(value.local_root) === value.local_root
      && (sep !== "\\" || /^[a-z]:\\/i.test(value.local_root))
      && !value.local_root.endsWith(sep)) return value;
  } catch {
    // Parse errors may include the credential or URL.
  }
  throw new SearchError("Configure LIGHTROOM_MCP_IMMICH for this catalog with a trusted origin, key and folder mapping.");
}

async function page(settings: Config, body: object, signal: AbortSignal): Promise<Results> {
  const response = await fetch(settings.origin + "/api/search/smart", {
    method: "POST", redirect: "error", signal,
    headers: { "content-type": "application/json", "x-api-key": settings.api_key },
    body: JSON.stringify(body),
  });
  if (!response.ok || !response.body) {
    await response.body?.cancel();
    if (response.status === 401 || response.status === 403) throw new SearchError("Immich authentication or permission denied.");
    throw new SearchError("Immich search failed.");
  }
  const chunks: Uint8Array[] = [];
  let length = 0;
  for await (const chunk of response.body) {
    length += chunk.byteLength;
    if (length > 2 * 1024 * 1024) throw new SearchError("Immich page too large.");
    chunks.push(chunk);
  }
  const { assets } = JSON.parse(Buffer.concat(chunks).toString("utf8")) as { assets: Results };
  if (!Array.isArray(assets.items) || assets.items.length > 25) throw new SearchError("Invalid Immich page.");
  return assets;
}

async function search(settings: Config, query: string, limit: number, signal: AbortSignal) {
  const assets: Asset[] = [];
  let position: { cursor?: string; page?: number } = {};
  const size = Math.min(25, limit);
  for (let i = 0; i < 10; i++) {
    const { items, nextCursor, nextPage } = await page(settings, { query, size, withExif: false, ...position }, signal);
    for (const asset of items) {
      if (typeof asset.id !== "string" || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(asset.id)
        || asset.id.includes(settings.api_key)) throw new SearchError("Invalid Immich asset.");
    }
    const remaining = limit - assets.length;
    assets.push(...items.slice(0, remaining));
    const more = nextCursor != null || nextPage != null;
    if (!more || assets.length === limit) return { assets, truncated: more || items.length > remaining };
    if (typeof nextCursor === "string" && nextCursor.length > 0 && nextCursor.length <= 4096 && nextCursor !== position.cursor) {
      position = { cursor: nextCursor };
    } else if (nextCursor == null && nextPage === String(i + 2)) {
      position = { page: i + 2 };
    } else {
      throw new SearchError("Invalid Immich pagination.");
    }
  }
  return { assets, truncated: true };
}

function localPath(settings: Config, asset: Asset) {
  if (typeof asset.originalPath !== "string") return;
  const prefix = settings.immich_root.normalize("NFC") + "/";
  const original = asset.originalPath.normalize("NFC");
  if (!original.startsWith(prefix)) return;
  const relative = original.slice(prefix.length);
  if (!safeParts(relative) || relative.includes(settings.api_key)) return;
  const path = settings.local_root + sep + relative.split("/").join(sep);
  if (path.length <= 4096) return path;
}

export function immichSearch(call: ToolCaller, raw = process.env.LIGHTROOM_MCP_IMMICH, timeoutMs = 10_000): ToolCaller {
  return async (_name, args, options) => {
    const timeout = AbortSignal.timeout(timeoutMs);
    const signal = options?.signal ? AbortSignal.any([options.signal, timeout]) : timeout;
    try {
      if (validateToolArgs("search_immich", args)) throw new SearchError("Supply catalog_id, query, allow_remote:true and optional limit (1–100).");
      const { catalog_id, query, limit = 25 } = args as { catalog_id: string; query: string; limit?: number };
      const settings = config(raw, catalog_id);
      async function lookup(paths: string[]) {
        signal.throwIfAborted();
        const reply = await call("search_immich", { catalog_id, paths }, { signal });
        signal.throwIfAborted();
        if (reply.isError) throw new SearchError("Check the Lightroom connection, plug-in version and open catalog.");
        const data = JSON.parse(reply.content[0].text) as { catalog_id: string; rows: object[] };
        if (data.catalog_id !== catalog_id || !Array.isArray(data.rows) || data.rows.length !== paths.length) {
          throw new SearchError("Invalid Lightroom catalog or match response.");
        }
        return data.rows;
      }
      await lookup([]);
      const { assets, truncated } = await search(settings, query, limit, signal);
      const paths = assets.map(asset => localPath(settings, asset));
      const matches = await lookup(paths.filter(path => path !== undefined));
      let index = 0;
      const rows = assets.map((asset, i) => ({
        asset_id: asset.id, immich_offline: asset.isOffline === true,
        ...(paths[i] ? matches[index++] : {
          status: typeof asset.originalPath === "string" && asset.originalPath ? "out_of_scope" : "no_original_path",
        }),
      }));
      const result = { catalog_id, rows, truncated, approval_required: true };
      return { content: [{ type: "text", text: JSON.stringify(result) }] };
    } catch (error) {
      const text = options?.signal?.aborted ? "Immich search cancelled."
        : timeout.aborted ? "Immich search timed out."
        : error instanceof SearchError ? error.message : "Immich search unavailable or invalid response.";
      return { isError: true, content: [{ type: "text", text }] };
    }
  };
}
