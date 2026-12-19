import { TOOLSET_NAMES } from "./toolsets.js";

export interface StdioFlags {
  toolsets?: string;
  readOnly?: string;
}

export type ParsedCli =
  | { command: "stdio" | "install-plugin" | "help" | "version"; flags: StdioFlags }
  | { command: "infer-image"; model: string; sha256: string; image: string; flags: StdioFlags }
  | { command: "verify-export"; manifest: string; flags: StdioFlags };

const HELP = `lightroom-mcp — MCP bridge to Adobe Lightroom Classic

USAGE
  lightroom-mcp [stdio] [options]  Run MCP over stdio (default)
  lightroom-mcp install-plugin     Install bundled .lrplugin into Lightroom Modules folder
  lightroom-mcp verify-export FILE Check a saved export manifest locally with ExifTool
  lightroom-mcp infer-image --allow-processing MODEL SHA256 JPEG
                                  Run a trusted local ONNX model once (absolute paths)
  lightroom-mcp --help | --version

OPTIONS (override the matching env var)
  --toolsets <list>            Comma-separated: ${TOOLSET_NAMES.join(", ")}, all
  --read-only[=<value>]        hide and refuse writes; value true/1 or false/0 (default true)

ENV
  LIGHTROOM_MCP_INFERENCE_PYTHON  absolute Python path for local inference
  LIGHTROOM_MCP_CLIP              optional local CLIP directory and SHA-256 pins (JSON)
  LIGHTROOM_MCP_IMMICH            optional private Immich connection and path mapping (JSON)
  LIGHTROOM_MCP_FOCUS             optional local focus detector path and SHA-256 pin (JSON)
  LIGHTROOM_MCP_REQUEST_PORT   plugin request port  (default 58763)
  LIGHTROOM_MCP_RESPONSE_PORT  plugin response port (default 58764)
  LIGHTROOM_MCP_TOOLSETS       same as --toolsets (default core, always included)
  LIGHTROOM_MCP_READ_ONLY      hide and refuse writes: true/1 or false/0 (default false)
  LIGHTROOM_MCP_ALLOWED_CATALOGS
                               refuse writes unless the open catalog matches a
                               file, folder or */? pattern; list split by ; or
                               newline (default unset: any catalog)
  LIGHTROOM_MCP_TIMEOUT_MS     tool call timeout, 5000-1800000 ms (default 30000)
  LIGHTROOM_MCP_TOKEN_PATH     auth token file      (default ~/.config/lightroom-mcp/token)

The server logs the toolsets, read-only state and ports it uses to stderr at startup.
`;

export function parseCli(argv: string[]): ParsedCli {
  const args = argv.slice(2);
  const first = args[0];
  if (first === "infer-image") {
    if (args.length !== 5 || args[1] !== "--allow-processing") {
      throw usageError("infer-image requires --allow-processing MODEL SHA256 JPEG.");
    }
    return { command: first, model: args[2], sha256: args[3], image: args[4], flags: {} };
  }
  if (first === "verify-export") {
    if (args.length !== 2 || !args[1]) throw usageError("verify-export needs one manifest file.");
    return { command: first, manifest: args[1], flags: {} };
  }
  if (first === "install-plugin") return { command: "install-plugin", flags: {} };
  return parseStdio(first === "stdio" ? args.slice(1) : args);
}

function parseStdio(args: string[]): ParsedCli {
  const flags: StdioFlags = {};
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === "--help" || arg === "-h") return { command: "help", flags: {} };
    if (arg === "--version" || arg === "-v") return { command: "version", flags: {} };
    const eq = arg.startsWith("--") ? arg.indexOf("=") : -1;
    const name = eq === -1 ? arg : arg.slice(0, eq);
    const inline = eq === -1 ? undefined : arg.slice(eq + 1);
    if (name === "--toolsets") {
      if (flags.toolsets !== undefined) throw usageError("--toolsets is given more than once.");
      const value = inline ?? args[++i];
      if (value === undefined || value.startsWith("-") || value.trim() === "") {
        throw usageError("--toolsets needs a value, for example --toolsets core,develop,masks.");
      }
      flags.toolsets = value;
    } else if (name === "--read-only") {
      if (flags.readOnly !== undefined) throw usageError("--read-only is given more than once.");
      flags.readOnly = inline ?? "true";
    } else {
      throw usageError(`Unknown ${arg.startsWith("-") ? "option" : "command"}: ${arg}`);
    }
  }
  return { command: "stdio", flags };
}

function usageError(message: string): Error {
  return new Error(`${message}\n\n${HELP}`);
}

export function helpText(): string {
  return HELP;
}
