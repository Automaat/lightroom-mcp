import { spawnSync } from "node:child_process";
import { accessSync, closeSync, constants, fstatSync, lstatSync, openSync, readSync, statSync } from "node:fs";
import { delimiter, isAbsolute, join, parse } from "node:path";
import { performance } from "node:perf_hooks";

type Fields = Record<string, unknown>;
type Expected = {
  width?: number;
  height?: number;
  profile?: boolean | string;
  rights?: boolean | string;
  gps?: boolean;
};

function object(value: unknown): value is Fields {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function positive(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}

function expectations(value: unknown): Expected {
  if (value === undefined) return {};
  if (object(value) && Object.entries(value).every(([key, v]) => {
    switch (key) {
      case "gps": return typeof v === "boolean";
      case "rights":
      case "profile": return typeof v === "boolean" || (typeof v === "string" && v.trim() !== "");
      case "width":
      case "height": return positive(v);
      default: return false;
    }
  })) return value;
  throw new Error("Invalid expectations");
}

function withFile<T>(path: string, read: (fd: number, size: number) => T): T {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile()) throw new Error("Expected regular file");
    // Windows has no O_NOFOLLOW. Check the directory entry against the
    // already-open file before passing that descriptor on.
    if (!constants.O_NOFOLLOW) {
      const entry = lstatSync(path);
      if (!entry.isFile() || entry.dev !== stat.dev || entry.ino !== stat.ino) {
        throw new Error("File changed");
      }
    }
    return read(fd, stat.size);
  } finally {
    closeSync(fd);
  }
}

function readManifest(path: string) {
  const input: unknown = withFile(path, (fd, size) => {
    if (size > 1024 * 1024) throw new Error("Manifest too large");
    const buffer = Buffer.alloc(size);
    if (readSync(fd, buffer) !== size) throw new Error("Incomplete manifest");
    return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(buffer)) as unknown;
  });
  if (!object(input) || !Array.isArray(input.manifest) || input.manifest.length < 1 ||
      input.manifest.length > 100 || !input.manifest.every(object)) {
    throw new Error("Invalid manifest");
  }
  return { rows: input.manifest, expected: expectations(input.expect) };
}

// A bare executable name on Windows searches the working directory first.
function findExifTool(): string | undefined {
  for (const dir of (process.env.PATH ?? "").split(delimiter)) {
    if (!isAbsolute(dir) || (process.platform === "win32" && parse(dir).root.length === 1)) continue;
    const executable = join(dir, process.platform === "win32" ? "exiftool.exe" : "exiftool");
    try {
      accessSync(executable, constants.X_OK);
      if (statSync(executable).isFile()) return executable;
    } catch {
      // Skip missing or inaccessible PATH entries.
    }
  }
}

// Only the CLI runs this synchronous scan. The child inherits one read-only
// descriptor as stdin. Even wildcard filenames never reach ExifTool's parser.
function runExifTool(executable: string, fd: number, timeout: number) {
  return spawnSync(executable, [
    "-config", "", "-j", "-G1:4", "-a", "-n",
    "-FileType", "-ImageWidth", "-ImageHeight", "-ProfileDescription",
    "-Copyright", "-CopyrightNotice", "-Rights*", "-*GPS*", "-GPS:all",
    "-Warning", "-Error", "-",
  ], {
    stdio: [fd, "pipe", "pipe"], shell: false, windowsHide: true,
    encoding: "utf8", timeout, killSignal: "SIGKILL", maxBuffer: 256 * 1024,
  });
}

function matches(values: unknown[], expected: boolean | string | undefined) {
  if (typeof expected === "boolean") return (values.length > 0) === expected;
  return expected === undefined || (values.length > 0 && values.every(v =>
    (typeof v === "number" || typeof v === "boolean" ? String(v) : v) === expected));
}

// Original exports keep the filename extension in the manifest.
function matchesFormat(extension: unknown, type: string) {
  if (extension === "hif" || extension === "heif") return type === "heic" || type === "heif";
  if (extension === "jpe") return type === "jpeg";
  return extension === type;
}

const DIMENSION_GROUPS = new Map([
  ["tiff", "IFD0"], ["png", "PNG"], ["psd", "Photoshop"], ["psb", "Photoshop"],
]);

function compare(tags: Fields, row: Fields, expected: Expected, bytes: number) {
  const mismatches: string[] = [];
  if (row.bytes !== undefined && bytes !== row.bytes) mismatches.push("bytes");
  const type = tags["File:FileType"];
  if (typeof type !== "string") return { status: "invalid_metadata" };
  const format = type.toLowerCase();
  if (row.format !== undefined && !matchesFormat(row.format, format)) mismatches.push("format");

  // IFD1 and embedded previews may describe a different image.
  const group = DIMENSION_GROUPS.get(format) ?? "File";
  const width = tags[group + ":ImageWidth"];
  const height = tags[group + ":ImageHeight"];
  for (const [key, actual] of [["width", width], ["height", height]] as const) {
    if (actual === undefined && row[key] === undefined && expected[key] === undefined) continue;
    if (!positive(actual) || (row[key] !== undefined && row[key] !== actual) ||
        (expected[key] !== undefined && expected[key] !== actual)) mismatches.push(key);
  }

  const profiles: unknown[] = [];
  const rights: unknown[] = [];
  let gps = false;
  for (const [key, value] of Object.entries(tags)) {
    if (key === "SourceFile") continue;
    if (!key.includes(":") || /:(Error|Warning)$/.test(key)) return { status: "invalid_metadata" };
    if (/gps/i.test(key)) gps = true;
    if (value === null || value === "") continue;
    if (/^ICC_Profile:.*ProfileDescription$/.test(key)) profiles.push(value);
    if (/:(Copyright|CopyrightNotice|Rights)(-.*)?$/.test(key)) rights.push(value);
  }
  if (!matches(profiles, expected.profile)) mismatches.push("profile");
  if (!matches(rights, expected.rights)) mismatches.push("rights");
  if (gps !== (expected.gps ?? false)) mismatches.push("gps");
  return {
    status: mismatches.length ? "mismatch" : "checked",
    mismatches, bytes, width: positive(width) ? width : null, height: positive(height) ? height : null,
    profile: profiles.length > 0, rights: rights.length > 0, gps,
  };
}

const UNDELIVERED = new Set(["missing", "skipped", "failed", "uncertain", "not_attempted"]);

type Inspector = (fd: number, timeout: number) => Pick<ReturnType<typeof runExifTool>, "stdout" | "stderr" | "status" | "error">;

export function verifyExport(path: string, run?: Inspector) {
  const { rows, expected } = readManifest(path);
  const deadline = performance.now() + 30_000;
  const executable = run ? undefined : findExifTool();
  const inspect = run ?? (executable && runExifTool.bind(null, executable));

  function verify(row: Fields) {
    if (typeof row.status === "string" && UNDELIVERED.has(row.status)) {
      return { status: "not_checked", reason: row.status };
    }
    if (row.status !== "exported" || typeof row.uuid !== "string" || !row.uuid ||
        typeof row.path !== "string" || !isAbsolute(row.path) || row.path.includes("\0") ||
        Buffer.byteLength(row.path) > 4096) return { status: "invalid_row" };
    try {
      return withFile(row.path, (fd, size) => {
        const timeout = Math.min(5000, Math.floor(deadline - performance.now()));
        if (timeout <= 0) return { status: "timeout" };
        if (!inspect) return { status: "exiftool_unavailable" };
        const result = inspect(fd, timeout);
        const code = (result.error as NodeJS.ErrnoException | undefined)?.code;
        if (code === "ENOENT") return { status: "exiftool_unavailable" };
        if (code === "ETIMEDOUT") return { status: "timeout" };
        if (result.error || result.status !== 0 || result.stderr || !result.stdout) return { status: "exiftool_error" };
        try {
          const data: unknown = JSON.parse(result.stdout);
          if (Array.isArray(data) && data.length === 1 && object(data[0])) {
            return compare(data[0], row, expected, size);
          }
        } catch {
          // ExifTool diagnostics and parse errors can include private values.
        }
        return { status: "invalid_metadata" };
      });
    } catch (error) {
      return { status: (error as NodeJS.ErrnoException).code === "ENOENT" ? "missing_file" : "unreadable_file" };
    }
  }

  const results = rows.map((row, i) => ({ row: i + 1, ...verify(row) }));
  return { ok: results.every(r => r.status === "checked"), results };
}
