import { describe, it, expect, beforeEach, afterEach, jest } from '@jest/globals';
import { DIALOG_HINT, Dispatcher, STACKED_MASKS_HINT } from '../src/dispatcher.js';

interface SentRequest {
  id: string;
  action: string;
  params: unknown;
}

const parseSent = (line: string): SentRequest => JSON.parse(line) as SentRequest;

describe('Dispatcher', () => {
  let sent: string[];
  let canSend: boolean;
  let dispatcher: Dispatcher;
  let logs: string[];

  beforeEach(() => {
    sent = [];
    canSend = true;
    logs = [];
    dispatcher = new Dispatcher({
      send: (line) => {
        if (!canSend) return false;
        sent.push(line);
        return true;
      },
      getToken: () => 'test-token',
      timeoutMs: 1000,
      log: (msg) => logs.push(msg),
    });
  });

  it.each(['null', '3', '"text"', '[]'])('ignores the non-object JSON line %s', (line) => {
    expect(() => dispatcher.handleResponseLine(line)).not.toThrow();
    expect(logs.at(-1)).toContain('Non-object JSON');
  });

  it('rejects every pending call with the given reason', async () => {
    const first = dispatcher.call('export_photos', {});
    const second = dispatcher.call('ping', {});

    dispatcher.rejectPending('connection lost');

    await expect(first).rejects.toThrow('connection lost');
    await expect(second).rejects.toThrow('connection lost');
    expect(dispatcher.pendingCount()).toBe(0);
  });

  it('progress does not resolve a pending request or consume its final response', async () => {
    const progress: unknown[] = [];
    const pending = dispatcher.call('export_photos', {}, undefined, { onProgress: (value) => progress.push(value) });
    const id = parseSent(sent[0]).id;

    dispatcher.handleResponseLine(JSON.stringify({ progressFor: id, progress: { progress: 1, total: 2, message: 'a.jpg' } }));

    expect(dispatcher.pendingCount()).toBe(1);
    expect(progress).toEqual([{ progress: 1, total: 2, message: 'a.jpg' }]);
    dispatcher.handleResponseLine(JSON.stringify({ id, result: { exported: 2 } }));
    expect((await pending).result).toEqual({ exported: 2 });
  });

  it('cancel names only its active request and ignores cancellation after completion', async () => {
    const controller = new AbortController();
    const pending = dispatcher.call('export_photos', {}, undefined, { signal: controller.signal });
    const id = parseSent(sent[0]).id;

    controller.abort();

    expect(JSON.parse(sent[1])).toEqual({ hello: 'test-token', action: 'cancel', params: { request_id: id } });
    dispatcher.handleResponseLine(JSON.stringify({ id, result: { exported: 1 } }));
    await pending;
    controller.abort();
    expect(sent).toHaveLength(2);
  });

  it('cancel after a finished call sends no control frame', async () => {
    const controller = new AbortController();
    const pending = dispatcher.call('export_photos', {}, undefined, { signal: controller.signal });
    const id = parseSent(sent[0]).id;
    dispatcher.handleResponseLine(JSON.stringify({ id, result: { exported: 1 } }));
    await pending;

    controller.abort();

    expect(sent).toHaveLength(1);
  });

  it('serializes the call as line-delimited JSON with id, action, params', async () => {
    const promise = dispatcher.call('list_collections', { foo: 'bar' });
    expect(sent).toHaveLength(1);
    const sentObj = parseSent(sent[0]);
    expect(sentObj.action).toBe('list_collections');
    expect(sentObj.params).toEqual({ foo: 'bar' });
    expect(typeof sentObj.id).toBe('string');

    dispatcher.handleResponseLine(JSON.stringify({ id: sentObj.id, result: { count: 0 } }));
    const resp = await promise;
    expect(resp).toEqual({ id: sentObj.id, result: { count: 0 } });
  });

  it('routes responses to the correct caller by id', async () => {
    const p1 = dispatcher.call('a', {});
    const p2 = dispatcher.call('b', {});
    const id1 = parseSent(sent[0]).id;
    const id2 = parseSent(sent[1]).id;
    expect(id1).not.toBe(id2);

    // Resolve in reverse order
    dispatcher.handleResponseLine(JSON.stringify({ id: id2, result: 'second' }));
    dispatcher.handleResponseLine(JSON.stringify({ id: id1, result: 'first' }));

    expect((await p1).result).toBe('first');
    expect((await p2).result).toBe('second');
  });

  it('propagates plugin errors through the response', async () => {
    const promise = dispatcher.call('bogus', {});
    const id = parseSent(sent[0]).id;
    dispatcher.handleResponseLine(JSON.stringify({ id, error: 'Unknown action' }));
    const resp = await promise;
    expect(resp.error).toBe('Unknown action');
    expect(resp.result).toBeUndefined();
  });

  it('rejects with timeout if no response arrives within timeoutMs', async () => {
    const promise = dispatcher.call('slow', {});
    await expect(promise).rejects.toThrow(/timeout/i);
    expect(dispatcher.pendingCount()).toBe(0);
  });

  it('throws synchronously if send returns false', async () => {
    canSend = false;
    await expect(dispatcher.call('x', {})).rejects.toThrow(/socket dropped/);
    expect(dispatcher.pendingCount()).toBe(0);
  });

  it('drops responses with unknown id without crashing', () => {
    dispatcher.handleResponseLine(JSON.stringify({ id: 'never-sent', result: 'x' }));
    expect(logs.some((l) => l.includes('unknown id'))).toBe(true);
  });

  it('drops malformed JSON without crashing', () => {
    dispatcher.handleResponseLine('not json {{{');
    expect(logs.some((l) => l.includes('Bad JSON'))).toBe(true);
  });

  it('cleans up pending map after timeout fires', async () => {
    const p = dispatcher.call('x', {});
    expect(dispatcher.pendingCount()).toBe(1);
    await p.catch(() => {});
    expect(dispatcher.pendingCount()).toBe(0);
  });

  it('cleans up pending map after response received', async () => {
    const p = dispatcher.call('x', {});
    const id = parseSent(sent[0]).id;
    expect(dispatcher.pendingCount()).toBe(1);
    dispatcher.handleResponseLine(JSON.stringify({ id, result: 'ok' }));
    await p;
    expect(dispatcher.pendingCount()).toBe(0);
  });

  it('defaults params to empty object when undefined', async () => {
    const p = dispatcher.call('x', undefined);
    const sentObj = parseSent(sent[0]);
    expect(sentObj.params).toEqual({});
    await p.catch(() => {});
  });

  describe('per-action timeout overrides', () => {
    afterEach(() => {
      jest.useRealTimers();
    });

    it('honors a longer timeout for the configured action', async () => {
      jest.useFakeTimers();
      const d = new Dispatcher({
        send: (line) => {
          sent.push(line);
          return true;
        },
        getToken: () => 'test-token',
        timeoutMs: 1000,
        actionTimeoutsMs: { export_photos: 60_000 },
      });

      const p = d.call('export_photos', {});
      let settled = false;
      void p.catch(() => {
        settled = true;
      });

      // Past the default timeout, but the override keeps it pending.
      jest.advanceTimersByTime(1000);
      await Promise.resolve();
      expect(settled).toBe(false);
      expect(d.pendingCount()).toBe(1);

      // Past the override: now it rejects, reporting the override duration.
      jest.advanceTimersByTime(59_000);
      await expect(p).rejects.toThrow(/timeout \(60s\)/);
      expect(d.pendingCount()).toBe(0);
    });

    it('falls back to the default timeout for unlisted actions', async () => {
      jest.useFakeTimers();
      const d = new Dispatcher({
        send: (line) => {
          sent.push(line);
          return true;
        },
        getToken: () => 'test-token',
        timeoutMs: 1000,
        actionTimeoutsMs: { export_photos: 60_000 },
      });

      const p = d.call('list_collections', {});
      jest.advanceTimersByTime(1000);
      await expect(p).rejects.toThrow(/timeout \(1s\)/);
      expect(d.pendingCount()).toBe(0);
    });

    it('falls back to the default when an override is non-positive', async () => {
      jest.useFakeTimers();
      const d = new Dispatcher({
        send: (line) => {
          sent.push(line);
          return true;
        },
        getToken: () => 'test-token',
        timeoutMs: 1000,
        // 0 must mean "no override", not a 0 ms timer that rejects immediately.
        actionTimeoutsMs: { export_photos: 0 },
      });

      const p = d.call('export_photos', {});
      jest.advanceTimersByTime(1000);
      await expect(p).rejects.toThrow(/timeout \(1s\)/);
      expect(d.pendingCount()).toBe(0);
    });
  });
  describe('timed-out requests', () => {
    let clock: number;
    let out: string[];
    let messages: string[];
    let d: Dispatcher;

    beforeEach(() => {
      jest.useFakeTimers();
      clock = 0;
      out = [];
      messages = [];
      d = new Dispatcher({
        send: (line) => {
          out.push(line);
          return true;
        },
        getToken: () => 'test-token',
        timeoutMs: 1000,
        isWriteAction: (action) => action.startsWith('set_'),
        cancelsOnTimeout: (action) => action === 'set_keywords' || action === 'set_location',
        lingerMs: 60_000,
        now: () => clock,
        log: (msg) => messages.push(msg),
      });
    });

    afterEach(() => {
      jest.useRealTimers();
    });

    const expire = async (p: Promise<unknown>, ms = 1000) => {
      const settled = p.catch((err: Error) => err);
      clock += ms;
      jest.advanceTimersByTime(ms);
      return settled;
    };

    it('lists in-flight actions without pings', () => {
      void d.call('apply_develop_preset', {}).catch(() => {});
      void d.call('ping', {}).catch(() => {});
      void d.call('export_photos', {}).catch(() => {});

      expect(d.pendingActions()).toEqual(['apply_develop_preset', 'export_photos']);
    });

    it('remembers the newest unanswered timeout until its late reply arrives', async () => {
      const first = d.call('get_photo_metadata', {});
      await expire(first);
      const second = d.call('set_rating_and_flag', {});
      const secondId = parseSent(out[1]).id;
      await expire(second, 2000);

      expect(d.pendingActions()).toEqual([]);
      expect(d.latestTimedOut()).toEqual({ action: 'set_rating_and_flag', timedOutAt: 3000 });

      d.handleResponseLine(JSON.stringify({ id: secondId, result: {} }));
      expect(d.latestTimedOut()).toEqual({ action: 'get_photo_metadata', timedOutAt: 1000 });
    });

    it('does not remember a timed-out ping', async () => {
      await expire(d.call('ping', {}));

      expect(d.latestTimedOut()).toBeUndefined();
    });

    it('keeps the bare timeout prefix and explains that Lightroom is probably busy', async () => {
      const err = (await expire(d.call('get_photo_metadata', {}))) as Error;
      expect(err.message).toMatch(/^Plugin response timeout \(1s\): Lightroom did not answer get_photo_metadata in time\./);
      expect(err.message).toContain('XMP');
    });

    it.each(['create_mask', 'combine_mask', 'apply_denoise', 'set_develop_settings'])(
      'ends a %s timeout with the dialog hint',
      async (action) => {
        const err = (await expire(d.call(action, {}))) as Error;
        expect(err.message.endsWith(` ${DIALOG_HINT}`)).toBe(true);
      },
    );

    it.each(['apply_develop_preset', 'copy_develop_settings'])(
      'warns that retrying a timed-out %s stacks AI masks and lets it finish',
      async (action) => {
        const err = (await expire(d.call(action, {}))) as Error;
        expect(err.message).toContain(` ${STACKED_MASKS_HINT} `);
        expect(out).toHaveLength(1);
      },
    );

    it.each(['set_develop_settings', 'set_keywords'])('leaves the stacked-masks hint off a %s timeout', async (action) => {
      const err = (await expire(d.call(action, {}))) as Error;
      expect(err.message).not.toContain(STACKED_MASKS_HINT);
    });

    it.each(['get_photo_metadata', 'set_keywords'])('leaves the dialog hint off a core %s timeout', async (action) => {
      const err = (await expire(d.call(action, {}))) as Error;
      expect(err.message).not.toContain('showing a dialog');
    });

    it('asks the plug-in to cancel a request it gave up on', async () => {
      const p = d.call('set_keywords', { photo_ids: [1] });
      const id = parseSent(out[0]).id;
      const err = (await expire(p)) as Error;
      expect(err.message).toContain('asked to stop at the next chunk; some photos may already have been changed');
      const cancel = JSON.parse(out[1]) as { action: string; params: { request_id: string }; hello: string };
      expect(cancel).toEqual({ hello: 'test-token', action: 'cancel', params: { request_id: id } });
    });

    it('gives checked Develop edits the bulk deadline and asks the plug-in to stop on timeout', async () => {
      const request = d.call('set_develop_settings', { checked: { items: [] } });
      jest.advanceTimersByTime(119_999);
      expect(d.pendingCount()).toBe(1);
      const error = await expire(request, 1) as Error;
      expect(error.message).toContain('timeout (120s)');
      expect(error.message).toContain('asked to stop');
      expect(parseSent(out[1])).toMatchObject({ action: 'cancel', params: { request_id: parseSent(out[0]).id } });
    });

    it('preserves the default Develop write timeout without cancellation', async () => {
      const error = await expire(d.call('set_develop_settings', { items: [] })) as Error;
      expect(error.message).toContain('timeout (1s)');
      expect(out).toHaveLength(1);
    });

    it('leaves a timed-out action without chunked cancel to finish', async () => {
      const err = (await expire(d.call('set_rating_and_flag', {}))) as Error;
      expect(out).toHaveLength(1);
      expect(err.message).toContain('Lightroom may still finish it, and some photos may already have been changed');
      expect(err.message).not.toContain('asked to stop');
      expect(d.lingeringCount()).toBe(1);
    });

    it('logs instead of throwing when the token cannot be read for a timeout cancel', async () => {
      let reads = 0;
      const flaky = new Dispatcher({
        send: (line) => {
          out.push(line);
          return true;
        },
        getToken: () => {
          reads += 1;
          if (reads > 1) throw new Error('Token file /x/token is empty');
          return 'test-token';
        },
        timeoutMs: 1000,
        cancelsOnTimeout: () => true,
        now: () => clock,
        log: (msg) => messages.push(msg),
      });
      const err = (await expire(flaky.call('set_keywords', {}))) as Error;
      expect(err.message).toMatch(/^Plugin response timeout \(1s\)/);
      expect(out).toHaveLength(1);
      expect(messages.at(-1)).toMatch(/^Could not send cancel for req_\S+: Token file \/x\/token is empty$/);
    });

    it('does not send cancel or remember a timed-out ping', async () => {
      const err = (await expire(d.call('ping', {}))) as Error;
      expect(err.message).toBe('Plugin response timeout (1s)');
      expect(out).toHaveLength(1);
      expect(d.lingeringCount()).toBe(0);
    });

    it('refuses a write while an earlier write that timed out is still running', async () => {
      await expire(d.call('set_keywords', {}));
      clock += 5000;
      await expect(d.call('set_location', {})).rejects.toThrow(
        /^Lightroom is busy: an earlier set_keywords call timed out 5s ago .* set_location was not sent/,
      );
      await expect(d.call('set_location', {})).rejects.toThrow(
        /Retry after Lightroom answers that call or 60s after it timed out; a prompt answer to a read does not mean the write has finished\.$/,
      );
      // Only the original request and its cancel went out.
      expect(out).toHaveLength(2);
    });

    it('still sends reads while a write lingers, and names the backlog if they time out', async () => {
      await expire(d.call('set_keywords', {}));
      const read = d.call('search_photos', {});
      expect(out).toHaveLength(3);
      const err = (await expire(read)) as Error;
      expect(err.message).toContain('An earlier set_keywords call that timed out 1s ago has not finished either.');
    });

    it('accepts writes again once the late reply arrives, and logs it', async () => {
      const p = d.call('set_keywords', {});
      const id = parseSent(out[0]).id;
      await expire(p);
      clock += 4000;
      d.handleResponseLine(JSON.stringify({ id, result: { updated: 50, cancelled: true } }));
      expect(messages.at(-1)).toBe(`Late response for set_keywords (${id}) 5s after it was sent, 4s after it timed out; dropped`);
      expect(d.lingeringCount()).toBe(0);
      const next = d.call('set_location', {});
      const nextId = parseSent(out[2]).id;
      d.handleResponseLine(JSON.stringify({ id: nextId, result: { updated: 1 } }));
      expect((await next).result).toEqual({ updated: 1 });
    });

    it('forgets a timed-out request after lingerMs', async () => {
      await expire(d.call('set_keywords', {}));
      clock += 60_001;
      expect(d.lingeringCount()).toBe(0);
      const next = d.call('set_location', {});
      expect(out).toHaveLength(3);
      void expire(next);
    });

    it('forgets timed-out requests when the connection is reset', async () => {
      await expire(d.call('set_keywords', {}));
      d.rejectPending('connection lost');
      expect(d.lingeringCount()).toBe(0);
    });
  });
});
