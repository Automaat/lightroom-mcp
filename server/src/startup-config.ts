import { ALLOWED_CATALOGS_ENV, type CatalogGuard } from "./catalog-guard.js";
import type { StdioFlags } from "./cli.js";
import { DEFAULT_REQUEST_PORT, DEFAULT_RESPONSE_PORT, parsePort } from "./ports.js";
import { parseReadOnly } from "./read-only.js";
import { parseToolsets, type Toolset } from "./toolsets.js";

export type SettingSource = "flag" | "env" | "default";

export interface Setting<T> {
  value: T;
  source: SettingSource;
}

export interface StartupConfig {
  toolsets: Setting<readonly Toolset[]>;
  readOnly: Setting<boolean>;
  requestPort: Setting<number>;
  responsePort: Setting<number>;
}

const TOOLSETS_ENV = "LIGHTROOM_MCP_TOOLSETS";
const READ_ONLY_ENV = "LIGHTROOM_MCP_READ_ONLY";
const REQUEST_PORT_ENV = "LIGHTROOM_MCP_REQUEST_PORT";
const RESPONSE_PORT_ENV = "LIGHTROOM_MCP_RESPONSE_PORT";

function envSource(raw: string | undefined): SettingSource {
  return raw === undefined || raw.trim() === "" ? "default" : "env";
}

// A flag wins over its env var, and the env var is then not parsed, so a
// client that cannot change its env can still start with a stale one.
export function resolveStartupConfig(flags: StdioFlags, env: NodeJS.ProcessEnv = process.env): StartupConfig {
  const toolsets: Setting<readonly Toolset[]> = flags.toolsets !== undefined
    ? { value: parseToolsets(flags.toolsets, "--toolsets"), source: "flag" }
    : { value: parseToolsets(env[TOOLSETS_ENV]), source: envSource(env[TOOLSETS_ENV]) };
  const readOnly: Setting<boolean> = flags.readOnly !== undefined
    ? { value: parseReadOnly(flags.readOnly, "--read-only"), source: "flag" }
    : { value: parseReadOnly(env[READ_ONLY_ENV]), source: envSource(env[READ_ONLY_ENV]) };
  return {
    toolsets,
    readOnly,
    requestPort: {
      value: parsePort(env[REQUEST_PORT_ENV], DEFAULT_REQUEST_PORT, REQUEST_PORT_ENV),
      source: envSource(env[REQUEST_PORT_ENV]),
    },
    responsePort: {
      value: parsePort(env[RESPONSE_PORT_ENV], DEFAULT_RESPONSE_PORT, RESPONSE_PORT_ENV),
      source: envSource(env[RESPONSE_PORT_ENV]),
    },
  };
}

function origin(source: SettingSource, flag: string | null, envName: string): string {
  if (source === "flag" && flag !== null) return `flag ${flag}`;
  if (source === "env") return `env ${envName}`;
  return "default";
}

function describeAllowedCatalogs(guard: CatalogGuard | null): string {
  if (guard === null) return "writes in any catalog (default)";
  const entries = guard.rules.length === 1 ? "1 entry" : `${guard.rules.length} entries`;
  return `writes only in catalogs matching ${entries} (env ${ALLOWED_CATALOGS_ENV})`;
}

export function describeStartupConfig(config: StartupConfig, allowedCatalogs: CatalogGuard | null = null): string {
  return [
    `toolsets ${config.toolsets.value.join(",")} (${origin(config.toolsets.source, "--toolsets", TOOLSETS_ENV)})`,
    `read-only ${String(config.readOnly.value)} (${origin(config.readOnly.source, "--read-only", READ_ONLY_ENV)})`,
    describeAllowedCatalogs(allowedCatalogs),
    `request port ${config.requestPort.value} (${origin(config.requestPort.source, null, REQUEST_PORT_ENV)})`,
    `response port ${config.responsePort.value} (${origin(config.responsePort.source, null, RESPONSE_PORT_ENV)})`,
  ].join("; ");
}
