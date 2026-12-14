import { probePlugin, type HeartbeatDispatcher } from "./heartbeat.js";
import type { PingVerdict, PluginLiveness } from "./plugin-liveness.js";

/** What the bridge itself is waiting on from the plugin. */
export interface LivenessDispatcher extends HeartbeatDispatcher {
  /** Non-ping requests awaiting a reply, including those forwarded by followers. */
  pendingActions(): string[];
  /** The newest request that timed out without a reply yet. */
  latestTimedOut(): { action: string; timedOutAt: number } | undefined;
}

export interface LivenessReporter {
  report(): void;
  clear(): void;
}

export interface LivenessMonitorOptions {
  dispatcher: LivenessDispatcher;
  liveness: PluginLiveness;
  reporter: LivenessReporter;
  socketsConnected: () => boolean;
  probeTimeoutMs: number;
  recoveryIntervalMs: number;
  /** How long after a request timed out the plugin counts as still running it. */
  busyGraceMs: number;
  now?: () => number;
  log?: (msg: string) => void;
}

const seconds = (ms: number) => Math.max(0, Math.round(ms / 1000));

/**
 * Turns ping results (connect probe, recovery probe, heartbeat) into the
 * liveness verdict that gates tool calls.
 *
 * A missed ping alone does not mean another client holds the plugin: while a
 * long handler runs, Lightroom does not answer the ping either. It counts as
 * unresponsive only when this bridge waits on nothing of its own.
 */
export class LivenessMonitor {
  private recoveryTimer: NodeJS.Timeout | null = null;
  private readonly now: () => number;
  private readonly log: (msg: string) => void;

  constructor(private readonly opts: LivenessMonitorOptions) {
    this.now = opts.now ?? Date.now;
    this.log = opts.log ?? ((msg: string) => console.error(msg));
  }

  /** Pings once, e.g. on a fresh connection. A no-op while a probe runs. */
  probe(): void {
    const { liveness, dispatcher, probeTimeoutMs } = this.opts;
    const token = liveness.beginProbe();
    if (token === null) return;
    void probePlugin(dispatcher, probeTimeoutMs).then((answered) => {
      const verdict = answered ? "responsive" : this.missedPingVerdict();
      if (!liveness.settleProbe(token, verdict)) return;
      this.follow(verdict);
    });
  }

  heartbeatAnswered(): void {
    this.opts.liveness.markResponsive();
    this.follow("responsive");
  }

  /**
   * A ping that fails while the sockets are down is an ordinary disconnect,
   * not a second bridge holding the plugin, so it only resets liveness;
   * otherwise a stopped plugin gets blamed on a process that does not exist.
   */
  heartbeatFailed(err: Error): void {
    this.log(`[heartbeat] ping failed: ${err.message}`);
    if (!this.opts.socketsConnected()) {
      this.opts.liveness.reset();
      return;
    }
    const verdict = this.missedPingVerdict();
    if (verdict === "busy") {
      this.opts.liveness.markBusy();
    } else {
      this.opts.liveness.markUnresponsive();
    }
    this.follow(verdict);
  }

  stop(): void {
    this.stopRecovery();
  }

  private missedPingVerdict(): PingVerdict {
    const inFlight = this.opts.dispatcher.pendingActions();
    if (inFlight.length > 0) {
      this.log(
        `[plugin] ping timed out while ${inFlight.length} request(s) are still in flight (${inFlight.join(", ")}); ` +
          "treating the plug-in as busy, not unresponsive",
      );
      return "busy";
    }
    const timedOut = this.opts.dispatcher.latestTimedOut();
    if (timedOut && this.now() - timedOut.timedOutAt < this.opts.busyGraceMs) {
      this.log(
        `[plugin] ping timed out ${seconds(this.now() - timedOut.timedOutAt)}s after ${timedOut.action} timed out; ` +
          "Lightroom may still be running it, so treating the plug-in as busy, not unresponsive",
      );
      return "busy";
    }
    return "unresponsive";
  }

  /**
   * An unresponsive verdict starts re-probing faster than the 30 s heartbeat,
   * so a wrong verdict, or one whose cause went away, settles in seconds.
   */
  private follow(verdict: PingVerdict): void {
    if (verdict !== "unresponsive") {
      this.opts.reporter.clear();
      this.stopRecovery();
      return;
    }
    this.opts.reporter.report();
    this.recoveryTimer ??= setInterval(() => this.probe(), this.opts.recoveryIntervalMs);
  }

  private stopRecovery(): void {
    if (!this.recoveryTimer) return;
    clearInterval(this.recoveryTimer);
    this.recoveryTimer = null;
  }
}
