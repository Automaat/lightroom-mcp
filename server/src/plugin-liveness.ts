/**
 * Whether the plugin is actually answering, as opposed to merely accepting TCP
 * connections.
 *
 * The plugin serves one client per port. A second bridge still connects
 * successfully -- the kernel accepts, the plugin never reads -- so socket state
 * alone reports "ready" while every request sits unanswered until it times out
 * (issue 215). Pings settle that question, so readiness follows the pings:
 *
 *   unknown      no ping has settled yet. A tool call waits for the in-flight
 *                probe rather than racing it, so no call is ever dispatched
 *                into a connection nobody is reading.
 *   responsive   a ping came back.
 *   busy         a ping timed out while the plugin was still working on a
 *                request of this bridge. Lightroom runs handlers on one task,
 *                so a long write or export delays the ping; calls still go
 *                through (issue 500).
 *   unresponsive a ping timed out with nothing of this bridge in flight. Tool
 *                calls fail immediately with an explanation instead of
 *                burning the full request timeout each.
 */
export type PluginLivenessState = "unknown" | "responsive" | "busy" | "unresponsive";

/** What a settled ping says about the plugin. */
export type PingVerdict = Exclude<PluginLivenessState, "unknown">;

export const SHADOW_BRIDGE_MESSAGE =
  "Plugin ports connected but unresponsive; another bridge may hold the client slot. Restart the plug-in in Lightroom's Plug-in Manager.";

export const SHADOW_BRIDGE_DETAILS =
  "Connected to the Lightroom plugin's ports, but it is not answering. " +
  "The plugin serves one client at a time, so another lightroom-mcp process " +
  "is most likely holding the connection. Quit any other MCP client or stale " +
  "bridge process (pgrep -fl lightroom-mcp), or restart the plugin from " +
  "Lightroom's Plug-in Manager.";

export class PluginLiveness {
  private state: PluginLivenessState = "unknown";
  private pending: Promise<void> | null = null;
  private resolvePending: (() => void) | null = null;
  private generation = 0;

  markResponsive(): void {
    this.state = "responsive";
    this.release();
  }

  markBusy(): void {
    this.state = "busy";
    this.release();
  }

  markUnresponsive(): void {
    this.state = "unresponsive";
    this.release();
  }

  reset(): void {
    this.state = "unknown";
    this.generation += 1;
    this.release();
  }

  /**
   * Claims the right to probe. Returns a token to hand back to settleProbe, or
   * null when a probe is already running: without this the recovery interval
   * could stack probes whose verdicts then land in arbitrary order, letting a
   * slow timeout overwrite a fast success.
   */
  beginProbe(): number | null {
    if (this.pending) return null;
    this.pending = new Promise<void>((resolve) => {
      this.resolvePending = resolve;
    });
    return this.generation;
  }

  /**
   * Records a probe verdict, ignoring one that belongs to a connection already
   * torn down (reset bumps the generation). Returns whether it was applied.
   */
  settleProbe(token: number, verdict: PingVerdict): boolean {
    if (token !== this.generation) return false;
    this.state = verdict;
    this.release();
    return true;
  }

  /**
   * Resolves once the current probe has settled. Returns immediately when the
   * state is already known or no probe is running.
   */
  async settled(): Promise<void> {
    if (this.state !== "unknown" || !this.pending) return;
    await this.pending;
  }

  connectionGeneration(): number {
    return this.generation;
  }

  current(): PluginLivenessState {
    return this.state;
  }

  isUsable(): boolean {
    return this.state !== "unresponsive";
  }

  private release(): void {
    const resolve = this.resolvePending;
    this.pending = null;
    this.resolvePending = null;
    resolve?.();
  }
}
