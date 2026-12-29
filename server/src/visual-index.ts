import { createHash, randomUUID } from "node:crypto";
import { mkdir, lstat, open, rename, stat, unlink } from "node:fs/promises";
import { constants, mkdirSync, rmdirSync } from "node:fs";
import { join } from "node:path";
import type { ToolCaller } from "./broker.js";
import type { CallOptions } from "./dispatcher.js";
import { inferClip, localPath } from "./local-inference.js";
import { PhotoSuggestions, SuggestionError, type PreviewRequest, type Approval } from "./photo-suggestions.js";
import type { ToolResponse } from "./tool-handler.js";
import { validateToolArgs } from "./validate-args.js";

interface Config {
  directory: string;
  vision: string;
  text: string;
  tokenizer: string;
}

interface Photo {
  uuid: string;
  id: number;
  lastEditTime?: number;
  editCount?: number;
  missing?: boolean;
}

interface Page {
  catalog_id: string;
  photos: Photo[];
  count: number;
  has_more: boolean;
}

interface Entry {
  version: string;
  revision: string;
  vector: number[];
}

type Update = { catalog_id: string; action: "refresh" | "delete"; uuids: string[]; force?: boolean };
type Search = { catalog_id: string; text?: string; reference_uuid?: string; top_k?: number; offset?: number };

const SETUP_GUIDE = "Setup: https://github.com/Automaat/lightroom-mcp#local-visual-search";

const SETUP_HINTS: Record<string, string> = {
  runtime_unavailable: "Check the Python path in LIGHTROOM_MCP_INFERENCE_PYTHON and its installed packages.",
  model_unavailable: "Check that vision.onnx, text.onnx and tokenizer.json are in the LIGHTROOM_MCP_CLIP directory.",
  integrity_mismatch: "A model file does not match its SHA-256 value in LIGHTROOM_MCP_CLIP.",
  invalid_model: "The model files do not have the expected CLIP inputs and outputs.",
};

class IndexError extends Error {}
class PhotoError extends IndexError {}

function lockWriter(directory: string) {
  const lock = join(directory, ".writing");
  // Followers have no instance-lock signal handlers. Node's default signal
  // termination skips "exit", so install handlers before creating the lock.
  const terminate = () => process.exit(143);
  const interrupt = () => process.exit(130);
  const detach = () => {
    process.off("SIGTERM", terminate);
    process.off("SIGINT", interrupt);
  };
  process.once("SIGTERM", terminate);
  process.once("SIGINT", interrupt);
  try {
    mkdirSync(lock);
  } catch {
    detach();
    throw new IndexError("Cannot lock visual index. Check for an active writer.");
  }
  const release = () => {
    process.off("exit", release);
    try {
      rmdirSync(lock);
    } finally {
      detach();
    }
  };
  process.once("exit", release);
  return release;
}

function config(raw: string | undefined) {
  if (!raw?.trim()) {
    throw new IndexError("Local visual search is not set up. Configure LIGHTROOM_MCP_CLIP " +
      "(CLIP model settings in Claude Desktop) with a local directory and pinned hashes first. " + SETUP_GUIDE);
  }
  try {
    const { directory, vision, text, tokenizer } = JSON.parse(raw) as Config;
    if (localPath(directory) && [vision, text, tokenizer].every(pin =>
      typeof pin === "string" && /^[a-f0-9]{64}$/.test(pin))) {
      return { directory, vision, text, tokenizer,
        version: hash(["clip-224-v1", vision, text, tokenizer].join(":")) };
    }
  } catch { /* Fail closed without echoing paths. */ }
  throw new IndexError("LIGHTROOM_MCP_CLIP is invalid. Use JSON with an absolute directory and lowercase SHA-256 " +
    "values for vision, text and tokenizer. " + SETUP_GUIDE);
}

function hash(value: string) {
  return createHash("sha256").update(value).digest("hex");
}

function revision(photo: Photo) {
  if (!Number.isFinite(photo.lastEditTime) && !Number.isFinite(photo.editCount)) return null;
  return JSON.stringify([photo.lastEditTime, photo.editCount]);
}

function unit(vector: number[]) {
  if (!Array.isArray(vector) || vector.length > 4096 || !vector.every(Number.isFinite)) {
    throw new IndexError("Invalid CLIP embedding.");
  }
  const norm = Math.hypot(...vector);
  if (!norm || !Number.isFinite(norm)) throw new IndexError("Invalid CLIP embedding.");
  return vector.map(x => x / norm);
}

async function readEntry(file: string): Promise<Entry | undefined> {
  try {
    const handle = await open(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      const info = await handle.stat();
      if (!info.isFile() || info.size > 128 * 1024) return;
      const entry = JSON.parse(await handle.readFile("utf8")) as Entry | null;
      if (!entry || typeof entry.revision !== "string" || typeof entry.version !== "string") return;
      return { ...entry, vector: unit(entry.vector) };
    } finally {
      await handle.close();
    }
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT" || e instanceof SyntaxError || e instanceof IndexError) return;
    throw e;
  }
}

async function commit(file: string, entry: Entry, signal: AbortSignal) {
  const temp = file + "." + randomUUID();
  const handle = await open(temp, "wx", 0o600);
  try {
    try {
      await handle.writeFile(JSON.stringify(entry));
    } finally {
      await handle.close();
    }
    signal.throwIfAborted();
    await rename(temp, file);
  } finally {
    await unlink(temp).catch(() => {});
  }
}

function payload<T extends { catalog_id: string }>(reply: ToolResponse, catalog: string): T {
  if (reply.isError) throw new IndexError("Lightroom request failed. Check the catalog, plug-in and preview.");
  const data = JSON.parse(reply.content[0].text) as T;
  if (data.catalog_id !== catalog) throw new IndexError("Catalog mismatch.");
  return data;
}

export function visualIndex(call: ToolCaller, env: NodeJS.ProcessEnv = process.env, infer = inferClip, writable = true): ToolCaller {
  const suggestions = new PhotoSuggestions();
  let busy = false;
  return async (name, args, options: CallOptions = {}) => {
    const signal = options.signal ?? new AbortController().signal;
    const failure = (text: string): ToolResponse => ({ isError: true, content: [{ type: "text", text }] });
    const invalid = validateToolArgs(name, args);
    if (invalid) return failure(invalid);
    if (busy) return failure("Visual index busy. Retry when the current request finishes.");
    busy = true;
    try {
      signal.throwIfAborted();
      const model = config(env.LIGHTROOM_MCP_CLIP);
      if (name === "apply_photo_suggestions") {
        suggestions.consume(args as Approval, model.version);
        return await call(name, args, options);
      }
      if (!(await stat(model.directory).catch(() => null))?.isDirectory()) {
        throw new IndexError("The directory in LIGHTROOM_MCP_CLIP does not exist. " + SETUP_GUIDE);
      }
      const catalog = (args as Update | Search).catalog_id;
      const directory = join(model.directory, "visual-index-" + catalog);
      const file = (uuid: string) => join(directory, hash(uuid) + ".json");
      const python = env.LIGHTROOM_MCP_INFERENCE_PYTHON;
      const embed = async (input: { jpeg: string } | { text: string }) => {
        if (!python || !localPath(python)) throw new IndexError("Configure LIGHTROOM_MCP_INFERENCE_PYTHON (Inference Python in Claude Desktop) with an absolute path. " + SETUP_GUIDE);
        const kind = "jpeg" in input ? "vision" : "text";
        const result = await infer(python, join(model.directory, kind + ".onnx"), model[kind],
          "jpeg" in input ? input : { ...input, tokenizer: join(model.directory, "tokenizer.json"), pin: model.tokenizer }, signal);
        if (!result.ok) {
          if ("jpeg" in input && ["invalid_image", "inference_failed", "timeout"].includes(result.error)) {
            throw new PhotoError(result.error);
          }
          const hint = SETUP_HINTS[result.error];
          throw new IndexError("CLIP: " + result.error + (hint ? `. ${hint} ${SETUP_GUIDE}` : ""));
        }
        return unit(result.values);
      };
      const resolve = async (uuids: string[], preview?: PreviewRequest) => {
        const reply = preview ? await call("suggest_photo_metadata", preview, { signal })
          : await call("resolve_photo_uuids", { catalog_id: catalog, uuids }, { signal });
        if (preview?.species && reply.isError) {
          throw new IndexError("Check the open catalog and exact existing species paths, including case.");
        }
        const { photos, paths_checked } = payload<Page & { paths_checked?: boolean }>(reply, catalog);
        if (preview?.species && paths_checked !== true) {
          throw new IndexError("Update the plug-in to verify species keyword paths.");
        }
        if (photos.length !== uuids.length || uuids.some((uuid, i) => photos[i].uuid !== uuid)) {
          throw new IndexError("Photo identity mismatch.");
        }
        return photos;
      };
      const current = async (photo: Photo) => {
        const entry = await readEntry(file(photo.uuid));
        if (!entry) return "missing";
        if (entry.version !== model.version) return "other_model";
        if (!revision(photo) || entry.revision !== revision(photo)) return "stale";
        return entry.vector;
      };

      async function update(request: Update) {
        const { uuids, action, force } = request;
        const photos = await resolve(uuids);
        signal.throwIfAborted();
        await mkdir(directory, { mode: 0o700, recursive: true });
        if (!(await lstat(directory)).isDirectory()) throw new IndexError("Expected a private index directory.");
        const rows: { uuid: string; status: string }[] = [];
        async function processPhoto(photo: Photo) {
          const { uuid } = photo;
          if (action === "delete") {
            try {
              await unlink(file(uuid));
              return "deleted";
            } catch (e) {
              if ((e as NodeJS.ErrnoException).code === "ENOENT") return "absent";
              throw e;
            }
          }
          if (photo.missing) return "missing_photo";
          const stamp = revision(photo);
          if (!stamp) return "unknown_revision";
          if (!force && Array.isArray(await current(photo))) return "unchanged";
          signal.throwIfAborted();
          const reply = await call("update_visual_index", { catalog_id: catalog, action, uuids: [uuid], allow_processing: true }, { signal });
          if (reply.isError) return "preview_unavailable";
          const identity = payload<{ catalog_id: string; uuid: string; photo_id: number }>(reply, catalog);
          const image = reply.content[1];
          if (identity.uuid !== uuid || identity.photo_id !== photo.id || image?.type !== "image" ||
            image.mimeType !== "image/jpeg" || image.data.length > 5 * 1024 * 1024) {
            throw new IndexError("Preview identity or format mismatch.");
          }
          const vector = await embed({ jpeg: image.data.replace(/\s/g, "") });
          signal.throwIfAborted();
          const [latest] = await resolve([uuid]);
          if (latest.missing || latest.id !== photo.id || revision(latest) !== stamp) return "changed";
          await commit(file(uuid), { version: model.version, revision: stamp, vector }, signal);
          return "indexed";
        }
        const release = lockWriter(directory);
        try {
          const progress = () => options.onProgress?.({ progress: rows.length, total: photos.length });
          progress();
          for (const photo of photos) {
            signal.throwIfAborted();
            try {
              rows.push({ uuid: photo.uuid, status: await processPhoto(photo) });
            } catch (e) {
              signal.throwIfAborted();
              if (!(e instanceof PhotoError)) throw e;
              rows.push({ uuid: photo.uuid, status: e.message });
            }
            progress();
          }
          return { rows };
        } finally {
          release();
        }
      }

      async function checkDirectory() {
        const info = await lstat(directory).catch((e: NodeJS.ErrnoException) => {
          if (e.code !== "ENOENT") throw e;
        });
        if (info && !info.isDirectory()) throw new IndexError("Expected a private index directory.");
      }

      async function search(request: Search) {
        const page = payload<Page>(await call("search_visual_index", request, { signal }), catalog);
        if (!Array.isArray(page.photos) || page.photos.length > 500) throw new IndexError("Invalid Library page.");
        let query: number[];
        if (request.reference_uuid) {
          const [reference] = await resolve([request.reference_uuid]);
          const vector = reference.missing ? "missing" : await current(reference);
          if (!Array.isArray(vector)) throw new IndexError("Refresh the reference photo first: " + vector);
          query = vector;
        } else {
          query = await embed({ text: request.text! });
        }
        const coverage = { indexed: 0, missing: 0, stale: 0, other_model: 0 };
        const results = [];
        for (const photo of page.photos) {
          signal.throwIfAborted();
          if (!photo.uuid) { coverage.missing++; continue; }
          const vector = await current(photo);
          if (!Array.isArray(vector)) { coverage[vector]++; continue; }
          if (vector.length !== query.length) throw new IndexError("CLIP dimension mismatch.");
          coverage.indexed++;
          if (photo.uuid === request.reference_uuid) continue;
          const score = query.reduce((sum, x, i) => sum + x * vector[i], 0);
          results.push({ id: photo.id, uuid: photo.uuid, score });
        }
        results.sort((a, b) => b.score - a.score || a.id - b.id);
        return { results: results.slice(0, request.top_k ?? 10), coverage, total_matches: page.count,
          scanned: page.photos.length, next_offset: page.has_more ? (request.offset ?? 0) + page.photos.length : null };
      }

      async function suggest(request: PreviewRequest) {
        return suggestions.preview(request, env.LIGHTROOM_MCP_CLIP!, model.version, writable,
          text => embed({ text }), () => resolve(request.uuids, request), current, signal);
      }

      if (name !== "update_visual_index") await checkDirectory();
      const result = name === "update_visual_index" ? await update(args as Update)
        : name === "suggest_photo_metadata" ? await suggest(args as PreviewRequest) : await search(args as Search);
      return { content: [{ type: "text", text: JSON.stringify({ catalog_id: catalog, model_version: model.version, ...result }) }] };
    } catch (e) {
      return failure(signal.aborted ? "Visual index cancelled. Completed entries are retained."
        : e instanceof IndexError || e instanceof SuggestionError ? e.message : "Visual index unavailable. Check the private index directory and model.");
    } finally {
      busy = false;
    }
  };
}
