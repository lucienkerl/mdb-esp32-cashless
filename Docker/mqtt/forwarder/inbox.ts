/**
 * Durable inbox between the broker and the webhook.
 *
 * Every message is written to Deno KV first, and only then acknowledged to the
 * broker. Until the webhook has taken it, it lives in KV: a forwarder that is
 * stopped mid-request replays it on the next start. Waiting for the webhook
 * itself before the ACK would also be safe, but mqtt.js handles packets one at
 * a time: one slow request would hold up every other device and the keepalive.
 *
 * Failed messages stay under the same key and are retried by `drain()`, so this
 * is the dead-letter queue too. `attempts: 0` marks a message whose first
 * delivery has not finished.
 */

export interface ForwardResult {
  ok: boolean;
  status: number | null;
  error?: string;
}

export type Forward = (topic: string, payload_b64: string) => Promise<ForwardResult>;

export interface InboxEntry {
  topic: string;
  payload_b64: string;
  first_seen: number;
  last_attempt: number;
  attempts: number;
  last_error: string;
}

const MAX_ATTEMPTS = 500; // ~2 days at the 5 min backoff cap

// Retryable = transient infrastructure errors. 4xx responses indicate a
// permanent issue (bad payload, missing device) — retrying won't help, so
// we drop those. 5xx / network / timeout are retried.
export function isRetryable(status: number | null): boolean {
  return status === null || status >= 500;
}

// Exponential backoff capped at 5min: 5s, 10s, 20s, ..., 5min.
export function backoffMs(attempts: number): number {
  return Math.min(300_000, 5000 * Math.pow(2, Math.min(attempts, 6)));
}

export class Inbox {
  /** Entries this process is delivering right now; `drain()` leaves them alone. */
  private inFlight = new Set<string>();

  constructor(
    private kv: Deno.Kv,
    private forward: Forward,
    private isIgnored: (topic: string) => boolean = () => false,
  ) {}

  /**
   * Resolves once the message may be acknowledged. Throws when it could neither
   * be stored nor delivered: the caller must not ACK, so the broker keeps it.
   * `delivered` settles when the first delivery attempt is over.
   */
  async accept(topic: string, payload_b64: string): Promise<{ delivered: Promise<void> }> {
    const id = `${Date.now()}-${crypto.randomUUID()}`;
    const now = Date.now();
    const entry: InboxEntry = {
      topic, payload_b64, first_seen: now, last_attempt: now, attempts: 0, last_error: "",
    };
    this.inFlight.add(id);
    try {
      await this.kv.set(["dlq", id], entry);
    } catch (err) {
      // Disk full, value over the KV limit, ...: deliver before the ACK instead.
      this.inFlight.delete(id);
      console.error(`Inbox write failed for ${topic}, delivering before ACK:`, err);
      const res = await this.forward(topic, payload_b64);
      if (!res.ok && isRetryable(res.status)) {
        throw new Error(`neither stored nor delivered: ${res.error}`);
      }
      this.log(topic, res);
      return { delivered: Promise.resolve() };
    }
    return { delivered: this.deliver(id, entry).then(() => {}) };
  }

  /**
   * Deliver what the previous process left unfinished. Run it before connecting,
   * so an old status cannot overtake a newer one. Stops at the first transient
   * failure; `drain()` takes over from there.
   */
  async replayInterrupted(): Promise<number> {
    let replayed = 0;
    for await (const { key, value } of this.kv.list<InboxEntry>({ prefix: ["dlq"] })) {
      if (value.attempts !== 0) continue;
      const res = await this.deliver(String(key[1]), value);
      if (!res.ok && isRetryable(res.status)) break;
      replayed++;
    }
    return replayed;
  }

  /** One pass over the stored messages, oldest first, honouring the backoff. */
  async drain(): Promise<{ sent: number; dropped: number }> {
    let sent = 0;
    let dropped = 0;
    for await (const { key } of this.kv.list<InboxEntry>({ prefix: ["dlq"] })) {
      const id = String(key[1]);
      // In this order: a delivery removes its entry before it leaves inFlight,
      // so whatever get() still returns is really unfinished. The listed value
      // may be older than that.
      if (this.inFlight.has(id)) continue;
      const { value } = await this.kv.get<InboxEntry>(key);
      if (!value) continue;

      // Topics put on the ignore list after they were queued would otherwise
      // keep retrying.
      if (this.isIgnored(value.topic)) {
        await this.kv.delete(key);
        dropped++;
        continue;
      }
      if (Date.now() - value.last_attempt < backoffMs(value.attempts)) continue;

      const res = await this.deliver(id, value);
      if (res.ok) sent++;
      else if (!isRetryable(res.status) || value.attempts >= MAX_ATTEMPTS) dropped++;
    }
    return { sent, dropped };
  }

  private async deliver(id: string, entry: InboxEntry): Promise<ForwardResult> {
    this.inFlight.add(id);
    try {
      const res = await this.forward(entry.topic, entry.payload_b64);
      this.log(entry.topic, res);
      if (res.ok || !isRetryable(res.status) || entry.attempts >= MAX_ATTEMPTS) {
        await this.kv.delete(["dlq", id]);
      } else {
        await this.kv.set(["dlq", id], {
          ...entry,
          attempts: entry.attempts + 1,
          last_attempt: Date.now(),
          last_error: res.error ?? "unknown",
        });
      }
      return res;
    } catch (err) {
      // The entry is still stored; drain() picks it up.
      console.error(`Inbox bookkeeping failed for ${entry.topic}:`, err);
      return { ok: false, status: null, error: String(err) };
    } finally {
      this.inFlight.delete(id);
    }
  }

  private log(topic: string, res: ForwardResult) {
    if (res.ok) console.log(`${topic} -> ${res.status}`);
    else if (isRetryable(res.status)) console.error(`${topic} -> ${res.status ?? "ERR"} (will retry): ${res.error}`);
    else console.warn(`${topic} -> ${res.status} (permanent, dropping): ${res.error}`);
  }
}
