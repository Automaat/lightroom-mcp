import { TOOL_CONTRACTS } from "./tool-contracts.js";
import { BULK_WRITE_FLOOR_MS } from "./action-timeouts.js";

export interface ToolProgress {
  progress: number;
  total?: number;
  message?: string;
}

export interface CallOptions {
  signal?: AbortSignal;
  onProgress?: (progress: ToolProgress) => void;
  includeComparison?: boolean;
}

export interface PluginResponse {
  id: string;
  result?: unknown;
  error?: string;
}

/** The request went out, but the caller never received its result. */
export class UnknownOutcomeError extends Error {}

interface PendingResponse {
  action: string;
  startedAt: number;
  resolve: (resp: PluginResponse) => void;
  reject: (err: Error) => void;
  timer: NodeJS.Timeout;
  onProgress?: (progress: ToolProgress) => void;
  cleanup: () => void;
}

export interface DispatcherOptions {
  send: (line: string) => boolean;
  getToken: () => string;
  timeoutMs?: number;
  /**
   * Per-action timeout overrides (ms), keyed by action name. Long-running
   * actions like batch export/import need far more than the default before a
   * healthy plugin can reply; with too short a timeout the call reports a
   * false failure, and the plugin's eventual (correct) response arrives after
   * the pending entry is gone, so it is dropped as an unknown id. Actions
   * absent here -- or mapped to a non-positive value -- use `timeoutMs`.
   */
  actionTimeoutsMs?: Record<string, number>;
  /**
   * Whether an action writes to the catalog. While a write that already
   * timed out is still running in Lightroom, further writes are refused at
   * once with a "Lightroom is busy" error instead of being queued behind it.
   * Absent: no action counts as a write and nothing is refused.
   */
  isWriteAction?: (action: string) => boolean;
  /**
   * Whether the plug-in stops an action on cancel without losing its result,
   * so a timed-out request is worth cancelling. Others (an export that
   * returns remaining ids, a single transaction) are left to finish.
   * Absent: nothing is cancelled on timeout.
   */
  cancelsOnTimeout?: (action: string) => boolean;
  /**
   * How long a timed-out request is remembered while waiting for its late
   * reply. After this the plug-in is assumed to have dropped it.
   */
  lingerMs?: number;
  now?: () => number;
  log?: (msg: string) => void;
}

/** A request the server gave up on that Lightroom has not answered yet. */
interface LingeringRequest {
  action: string;
  startedAt: number;
  timedOutAt: number;
}

const DEFAULT_LINGER_MS = 5 * 60_000;

const seconds = (ms: number) => Math.max(0, Math.round(ms / 1000));

export const BUSY_HINT =
  "Lightroom is probably busy: a catalog write is in progress, or Lightroom is saving metadata (XMP) to files. " +
  "With \"Automatically write changes into XMP\" on, every write queues sidecar writes that can hold the catalog for minutes.";

// Lightroom's own alerts ("No sky detected", AI Updates) block every later
// Develop call, and the plug-in cannot close them.
export const DIALOG_HINT =
  "Lightroom may be showing a dialog (for example \"No sky detected\"); close it with OK in Lightroom before the next Develop call.";
const DIALOG_HINT_ACTIONS = new Set(
  TOOL_CONTRACTS.filter((tool) => tool.toolset === "develop" || tool.toolset === "masks").map((tool) => tool.name),
);

// Not cancelled on timeout: a stop between chunks skips the AI-mask
// recompute for photos already written, and the late reply naming them is
// dropped. Letting the batch finish keeps the photos consistent, but a retry
// adds the masks a second time.
export const STACKED_MASKS_HINT =
  "Applying it again stacks AI masks on photos that already got them; check the photos before retrying.";
const STACKED_MASKS_ACTIONS = new Set(["apply_develop_preset", "copy_develop_settings"]);

export class Dispatcher {
  private pending = new Map<string, PendingResponse>();
  private lingering = new Map<string, LingeringRequest>();
  private idCounter = 0;
  private readonly timeoutMs: number;
  private readonly actionTimeoutsMs: Record<string, number>;
  private readonly isWriteAction: (action: string) => boolean;
  private readonly cancelsOnTimeout: (action: string) => boolean;
  private readonly lingerMs: number;
  private readonly now: () => number;
  private readonly send: (line: string) => boolean;
  private readonly getToken: () => string;
  private readonly log: (msg: string) => void;

  constructor(opts: DispatcherOptions) {
    this.send = opts.send;
    this.getToken = opts.getToken;
    this.timeoutMs = opts.timeoutMs ?? 30_000;
    this.actionTimeoutsMs = opts.actionTimeoutsMs ?? {};
    this.isWriteAction = opts.isWriteAction ?? (() => false);
    this.cancelsOnTimeout = opts.cancelsOnTimeout ?? (() => false);
    this.lingerMs = opts.lingerMs ?? DEFAULT_LINGER_MS;
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? ((msg: string) => console.error(msg));
  }

  handleResponseLine(line: string): void {
    let resp: PluginResponse;
    try {
      resp = JSON.parse(line) as PluginResponse;
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : String(err);
      this.log(`Bad JSON from plugin (${msg}): ${line}`);
      return;
    }
    if (typeof resp !== "object" || resp === null || Array.isArray(resp)) {
      this.log(`Non-object JSON from plugin: ${line}`);
      return;
    }
    const event = resp as unknown as { progressFor?: string; progress?: ToolProgress };
    if (event.progressFor && event.progress) {
      this.pending.get(event.progressFor)?.onProgress?.(event.progress);
      return;
    }
    const p = this.pending.get(resp.id);
    if (!p) {
      const late = this.lingering.get(resp.id);
      if (late) {
        this.lingering.delete(resp.id);
        this.log(`Late response for ${late.action} (${resp.id}) ${seconds(this.now() - late.startedAt)}s after it was sent, ` +
          `${seconds(this.now() - late.timedOutAt)}s after it timed out; dropped${resp.error ? `: ${resp.error}` : ""}`);
        return;
      }
      this.log(`Response for unknown id: ${resp.id}`);
      return;
    }
    clearTimeout(p.timer);
    p.cleanup();
    this.pending.delete(resp.id);
    p.resolve(resp);
  }

  async call(action: string, params: unknown, timeoutOverrideMs?: number, options?: CallOptions): Promise<PluginResponse> {
    const id = `req_${Date.now()}_${this.idCounter++}`;
    // A non-positive override means "no override": `0` would otherwise arm a
    // 0 ms timer that rejects on the next tick.
    // Only the checked envelope runs a cancellable transaction per photo.
    const checked = action === "set_develop_settings" && typeof params === "object"
      && params !== null && "checked" in params;
    const cancelOnTimeout = checked || this.cancelsOnTimeout(action);
    const override = timeoutOverrideMs ?? (checked
      ? Math.max(this.timeoutMs, BULK_WRITE_FLOOR_MS) : this.actionTimeoutsMs[action]);
    const timeoutMs = override !== undefined && override > 0 ? override : this.timeoutMs;

    if (options?.signal?.aborted) throw new Error("Request cancelled");
    if (this.isWriteAction(action)) {
      const blocking = this.oldestLingering((entry) => this.isWriteAction(entry.action));
      if (blocking) {
        throw new Error(
          `Lightroom is busy: an earlier ${blocking.action} call timed out ${seconds(this.now() - blocking.timedOutAt)}s ago ` +
          `and Lightroom has not finished it yet, so ${action} was not sent (it would queue behind it). ` +
          `${BUSY_HINT} Retry after Lightroom answers that call or ${seconds(this.lingerMs)}s after it timed out; ` +
          `a prompt answer to a read does not mean the write has finished.`,
        );
      }
    }
    const cancel = () => {
      if (this.pending.has(id)) this.sendCancel(id);
    };
    const responsePromise = new Promise<PluginResponse>((resolve, reject) => {
      const timer = setTimeout(() => {
        options?.signal?.removeEventListener("abort", cancel);
        const entry = this.pending.get(id);
        this.pending.delete(id);
        reject(new UnknownOutcomeError(this.timeoutMessage(action, timeoutMs, cancelOnTimeout)));
        if (action === "ping") return;
        const now = this.now();
        this.lingering.set(id, { action, startedAt: entry?.startedAt ?? now, timedOutAt: now });
        // Chunked writes stop at the next chunk instead of holding the catalog
        // for the rest of a batch nobody is waiting for.
        if (cancelOnTimeout) this.sendCancel(id);
      }, timeoutMs);
      this.pending.set(id, { action, startedAt: this.now(), resolve, reject, timer, onProgress: options?.onProgress,
        cleanup: () => options?.signal?.removeEventListener("abort", cancel) });
      options?.signal?.addEventListener("abort", cancel, { once: true });
    });

    const cleanup = () => {
      const p = this.pending.get(id);
      if (p) { clearTimeout(p.timer); p.cleanup(); }
      this.pending.delete(id);
    };

    let payload: string;
    try {
      payload = JSON.stringify({ hello: this.getToken(), id, action, params: params ?? {}, reportProgress: Boolean(options?.onProgress) });
    } catch (err) {
      cleanup();
      throw err;
    }

    if (!this.send(payload)) {
      cleanup();
      throw new Error("Failed to send request to plugin (socket dropped)");
    }

    return responsePromise;
  }

  /** Best effort: runs from timers and abort listeners, where a throw would kill the process. */
  private sendCancel(id: string): void {
    try {
      this.send(JSON.stringify({ hello: this.getToken(), action: "cancel", params: { request_id: id } }));
    } catch (err) {
      this.log(`Could not send cancel for ${id}: ${(err as Error).message}`);
    }
  }

  private oldestLingering(match: (entry: LingeringRequest) => boolean): LingeringRequest | undefined {
    const now = this.now();
    let oldest: LingeringRequest | undefined;
    for (const [id, entry] of this.lingering) {
      if (now - entry.timedOutAt > this.lingerMs) {
        this.lingering.delete(id);
        continue;
      }
      if (match(entry) && (!oldest || entry.startedAt < oldest.startedAt)) oldest = entry;
    }
    return oldest;
  }

  private timeoutMessage(action: string, timeoutMs: number, cancelOnTimeout: boolean): string {
    const head = `Plugin response timeout (${timeoutMs / 1000}s)`;
    if (action === "ping") return head;
    const earlier = this.oldestLingering(() => true);
    const backlog = earlier
      ? ` An earlier ${earlier.action} call that timed out ${seconds(this.now() - earlier.timedOutAt)}s ago has not finished either.`
      : "";
    const write = !this.isWriteAction(action)
      ? ""
      : cancelOnTimeout
        ? " The plug-in was asked to stop at the next chunk; some photos may already have been changed, so check before retrying, and retry with fewer photos."
        : " Lightroom may still finish it, and some photos may already have been changed, so check before retrying.";
    const stacked = STACKED_MASKS_ACTIONS.has(action) ? ` ${STACKED_MASKS_HINT}` : "";
    const dialog = DIALOG_HINT_ACTIONS.has(action) ? ` ${DIALOG_HINT}` : "";
    return `${head}: Lightroom did not answer ${action} in time. ${BUSY_HINT}${backlog}${write}${stacked}${dialog}`;
  }

  /** Requests that timed out and have not been answered yet (for diagnostics). */
  lingeringCount(): number {
    this.oldestLingering(() => false);
    return this.lingering.size;
  }

  /** Actions of requests still awaiting a reply, pings excluded. */
  pendingActions(): string[] {
    const actions: string[] = [];
    for (const p of this.pending.values()) {
      if (p.action !== "ping") actions.push(p.action);
    }
    return actions;
  }

  /**
   * The most recent request that timed out and has not been answered: the
   * plug-in may still be running it.
   */
  latestTimedOut(): { action: string; timedOutAt: number } | undefined {
    this.oldestLingering(() => false);
    let latest: LingeringRequest | undefined;
    for (const entry of this.lingering.values()) {
      if (!latest || entry.timedOutAt > latest.timedOutAt) latest = entry;
    }
    return latest && { action: latest.action, timedOutAt: latest.timedOutAt };
  }

  rejectPending(reason: string): void {
    // Called when the plug-in restarted or the connection dropped: nothing it
    // was still working on will answer now.
    this.lingering.clear();
    for (const [id, p] of this.pending) {
      clearTimeout(p.timer);
      p.cleanup();
      this.pending.delete(id);
      p.reject(new UnknownOutcomeError(reason));
    }
  }

  pendingCount(): number {
    return this.pending.size;
  }
}
