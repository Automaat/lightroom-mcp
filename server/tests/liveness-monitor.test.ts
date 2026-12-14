import { describe, it, expect, beforeEach, afterEach, jest } from '@jest/globals';
import { LivenessMonitor, type LivenessDispatcher } from '../src/liveness-monitor.js';
import { PluginLiveness } from '../src/plugin-liveness.js';
import { Dispatcher } from '../src/dispatcher.js';

const PROBE_TIMEOUT_MS = 5_000;
const RECOVERY_INTERVAL_MS = 5_000;
const BUSY_GRACE_MS = 60_000;

interface Activity {
  pending: string[];
  timedOut?: { action: string; timedOutAt: number };
  pingAnswers: boolean;
}

const flush = async () => {
  for (let i = 0; i < 5; i += 1) await Promise.resolve();
};

describe('LivenessMonitor', () => {
  let clock: number;
  let connected: boolean;
  let activity: Activity;
  let dispatcher: LivenessDispatcher & { call: jest.Mock<LivenessDispatcher['call']> };
  let liveness: PluginLiveness;
  let reporter: { report: jest.Mock<() => void>; clear: jest.Mock<() => void> };
  let logs: string[];
  let monitor: LivenessMonitor;

  const timeout = () => new Error('Plugin response timeout (10s)');

  beforeEach(() => {
    jest.useFakeTimers();
    clock = 100_000;
    connected = true;
    activity = { pending: [], pingAnswers: false };
    dispatcher = {
      call: jest.fn<LivenessDispatcher['call']>(() =>
        activity.pingAnswers ? Promise.resolve({ pong: true }) : Promise.reject(timeout()),
      ),
      pendingActions: () => activity.pending,
      latestTimedOut: () => activity.timedOut,
    };
    liveness = new PluginLiveness();
    reporter = { report: jest.fn(), clear: jest.fn() };
    logs = [];
    monitor = new LivenessMonitor({
      dispatcher,
      liveness,
      reporter,
      socketsConnected: () => connected,
      probeTimeoutMs: PROBE_TIMEOUT_MS,
      recoveryIntervalMs: RECOVERY_INTERVAL_MS,
      busyGraceMs: BUSY_GRACE_MS,
      now: () => clock,
      log: (msg) => logs.push(msg),
    });
  });

  afterEach(() => {
    monitor.stop();
    jest.useRealTimers();
  });

  it('treats a missed heartbeat as busy while a request is in flight', () => {
    activity.pending = ['apply_develop_preset'];

    monitor.heartbeatFailed(timeout());

    expect(liveness.current()).toBe('busy');
    expect(liveness.isUsable()).toBe(true);
    expect(reporter.report).not.toHaveBeenCalled();
    expect(logs).toContain(
      '[plugin] ping timed out while 1 request(s) are still in flight (apply_develop_preset); ' +
        'treating the plug-in as busy, not unresponsive',
    );
  });

  it('treats a missed heartbeat as busy within the grace after a request timed out', () => {
    activity.timedOut = { action: 'apply_develop_preset', timedOutAt: clock - BUSY_GRACE_MS + 1 };

    monitor.heartbeatFailed(timeout());

    expect(liveness.current()).toBe('busy');
    expect(reporter.report).not.toHaveBeenCalled();
    expect(logs.at(-1)).toContain('after apply_develop_preset timed out');
  });

  it('gates calls once the grace after a timed-out request has passed', () => {
    activity.timedOut = { action: 'apply_develop_preset', timedOutAt: clock - BUSY_GRACE_MS };

    monitor.heartbeatFailed(timeout());

    expect(liveness.current()).toBe('unresponsive');
    expect(reporter.report).toHaveBeenCalledTimes(1);
  });

  it('gates calls when the plugin misses a ping with nothing in flight', () => {
    monitor.heartbeatFailed(timeout());

    expect(liveness.current()).toBe('unresponsive');
    expect(liveness.isUsable()).toBe(false);
    expect(reporter.report).toHaveBeenCalledTimes(1);
  });

  it('only resets liveness when the ping failed because the sockets are down', () => {
    connected = false;
    liveness.markResponsive();

    monitor.heartbeatFailed(new Error('Failed to send request to plugin (socket dropped)'));

    expect(liveness.current()).toBe('unknown');
    expect(reporter.report).not.toHaveBeenCalled();
    jest.advanceTimersByTime(RECOVERY_INTERVAL_MS);
    expect(dispatcher.call).not.toHaveBeenCalled();
  });

  it('re-probes after a failed heartbeat and recovers within seconds', async () => {
    monitor.heartbeatFailed(timeout());
    expect(liveness.isUsable()).toBe(false);

    activity.pingAnswers = true;
    jest.advanceTimersByTime(RECOVERY_INTERVAL_MS);
    await flush();

    expect(dispatcher.call).toHaveBeenCalledWith('ping', {}, PROBE_TIMEOUT_MS);
    expect(liveness.current()).toBe('responsive');
    expect(reporter.clear).toHaveBeenCalled();

    dispatcher.call.mockClear();
    jest.advanceTimersByTime(RECOVERY_INTERVAL_MS * 3);
    expect(dispatcher.call).not.toHaveBeenCalled();
  });

  it('keeps re-probing while the plugin stays silent', async () => {
    monitor.heartbeatFailed(timeout());

    jest.advanceTimersByTime(RECOVERY_INTERVAL_MS);
    await flush();
    jest.advanceTimersByTime(RECOVERY_INTERVAL_MS);
    await flush();

    expect(dispatcher.call).toHaveBeenCalledTimes(2);
    expect(liveness.current()).toBe('unresponsive');
  });

  it('stops re-probing when a heartbeat answers', () => {
    monitor.heartbeatFailed(timeout());

    monitor.heartbeatAnswered();
    jest.advanceTimersByTime(RECOVERY_INTERVAL_MS * 3);

    expect(liveness.current()).toBe('responsive');
    expect(dispatcher.call).not.toHaveBeenCalled();
  });

  it('settles a connect probe that misses its ping during a request as busy', async () => {
    activity.pending = ['export_photos'];

    monitor.probe();
    await flush();

    expect(liveness.current()).toBe('busy');
    expect(reporter.report).not.toHaveBeenCalled();
    jest.advanceTimersByTime(RECOVERY_INTERVAL_MS);
    expect(dispatcher.call).toHaveBeenCalledTimes(1);
  });

  it('counts a request in the real dispatcher, as the leader holds for its followers', () => {
    const real = new Dispatcher({ send: () => true, getToken: () => 'token', timeoutMs: 600_000 });
    const realMonitor = new LivenessMonitor({
      dispatcher: real,
      liveness,
      reporter,
      socketsConnected: () => true,
      probeTimeoutMs: PROBE_TIMEOUT_MS,
      recoveryIntervalMs: RECOVERY_INTERVAL_MS,
      busyGraceMs: BUSY_GRACE_MS,
      log: (msg) => logs.push(msg),
    });
    void real.call('apply_develop_preset', {}).catch(() => {});

    realMonitor.heartbeatFailed(timeout());

    expect(liveness.current()).toBe('busy');
    real.rejectPending('test done');
    realMonitor.stop();
  });
});
