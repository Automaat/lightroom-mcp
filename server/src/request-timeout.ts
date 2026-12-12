/** Default time to wait for the Lightroom plug-in to answer a tool call. */
export const DEFAULT_REQUEST_TIMEOUT_MS = 30_000;
const MIN_REQUEST_TIMEOUT_MS = 5_000;
const MAX_REQUEST_TIMEOUT_MS = 30 * 60_000;

/**
 * Parses LIGHTROOM_MCP_TIMEOUT_MS. Unset or empty means the default. Large
 * catalogs on slow disks, or "Automatically write changes into XMP" on raw
 * files, can need longer than 30 s for bulk reads and writes.
 */
export function parseRequestTimeout(raw?: string): number {
  const value = raw?.trim() ?? "";
  if (value === "") return DEFAULT_REQUEST_TIMEOUT_MS;
  const ms = Number(value);
  if (!/^\d+$/.test(value) || ms < MIN_REQUEST_TIMEOUT_MS || ms > MAX_REQUEST_TIMEOUT_MS) {
    throw new Error(
      `LIGHTROOM_MCP_TIMEOUT_MS has invalid value "${value}". Give whole milliseconds between ` +
      `${MIN_REQUEST_TIMEOUT_MS} and ${MAX_REQUEST_TIMEOUT_MS}; unset or empty means ${DEFAULT_REQUEST_TIMEOUT_MS}.`,
    );
  }
  return ms;
}
