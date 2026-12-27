// deno test --unstable-kv --allow-read --allow-write
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1";
import { backoffMs, type ForwardResult, Inbox, type InboxEntry } from "./inbox.ts";

const OK: ForwardResult = { ok: true, status: 200 };
const DOWN: ForwardResult = { ok: false, status: 503, error: "down" };

async function stored(kv: Deno.Kv): Promise<InboxEntry[]> {
  const out: InboxEntry[] = [];
  for await (const e of kv.list<InboxEntry>({ prefix: ["dlq"] })) out.push(e.value);
  return out;
}

function entry(topic: string, over: Partial<InboxEntry> = {}): InboxEntry {
  return { topic, payload_b64: "AA==", first_seen: 0, last_attempt: 0, attempts: 1, last_error: "x", ...over };
}

async function withKv(fn: (kv: Deno.Kv) => Promise<void>) {
  const kv = await Deno.openKv(":memory:");
  try {
    await fn(kv);
  } finally {
    kv.close();
  }
}

Deno.test("may be acknowledged once stored, without waiting for the webhook", () =>
  withKv(async (kv) => {
    const gate = Promise.withResolvers<ForwardResult>();
    const inbox = new Inbox(kv, () => gate.promise);
    const { delivered } = await inbox.accept("/c/d/sale", "AA==");
    assertEquals((await stored(kv)).map((e) => e.attempts), [0]);
    gate.resolve(OK);
    await delivered;
    assertEquals(await stored(kv), []);
  }));

Deno.test("a message interrupted by a stop is replayed by the next process", () =>
  withKv(async (kv) => {
    const gate = Promise.withResolvers<ForwardResult>();
    const old = new Inbox(kv, () => gate.promise);
    const { delivered } = await old.accept("/c/d/sale", "AQ==");

    const seen: string[] = [];
    const next = new Inbox(kv, (t, p) => (seen.push(`${t} ${p}`), Promise.resolve(OK)));
    assertEquals(await next.replayInterrupted(), 1);
    assertEquals(seen, ["/c/d/sale AQ=="]);
    assertEquals(await stored(kv), []);
    gate.resolve(OK);
    await delivered;
  }));

Deno.test("replay stops at a transient failure and keeps everything", () =>
  withKv(async (kv) => {
    await kv.set(["dlq", "1"], entry("/a", { attempts: 0 }));
    await kv.set(["dlq", "2"], entry("/b", { attempts: 0 }));
    let calls = 0;
    const inbox = new Inbox(kv, () => (calls++, Promise.resolve(DOWN)));
    assertEquals(await inbox.replayInterrupted(), 0);
    assertEquals(calls, 1);
    assertEquals((await stored(kv)).map((e) => e.attempts), [1, 0]);
  }));

Deno.test("a transient failure is kept, a permanent one dropped", () =>
  withKv(async (kv) => {
    const down = new Inbox(kv, () => Promise.resolve(DOWN));
    await (await down.accept("/c/d/sale", "AA==")).delivered;
    assertEquals((await stored(kv)).map((e) => [e.attempts, e.last_error]), [[1, "down"]]);

    const bad = new Inbox(kv, () => Promise.resolve({ ok: false, status: 400, error: "bad" }));
    await (await bad.accept("/c/d/dex", "AA==")).delivered;
    assertEquals((await stored(kv)).map((e) => e.topic), ["/c/d/sale"]);
  }));

Deno.test("drain leaves a delivery in progress alone", () =>
  withKv(async (kv) => {
    const gate = Promise.withResolvers<ForwardResult>();
    let calls = 0;
    const inbox = new Inbox(kv, () => (calls++, gate.promise));
    const { delivered } = await inbox.accept("/c/d/sale", "AA==");
    // Old enough that only the in-flight mark protects it.
    for await (const e of kv.list<InboxEntry>({ prefix: ["dlq"] })) await kv.set(e.key, { ...e.value, last_attempt: 0 });
    await inbox.drain();
    assertEquals(calls, 1);
    gate.resolve(OK);
    await delivered;
  }));

Deno.test("drain does not resend what finished after it was listed", () =>
  withKv(async (kv) => {
    await kv.set(["dlq", "1"], entry("/first"));
    const sale = Promise.withResolvers<ForwardResult>();
    const sent: string[] = [];
    let delivered: Promise<void> = Promise.resolve();
    const inbox = new Inbox(kv, async (topic) => {
      sent.push(topic);
      if (topic === "/sale") return await sale.promise;
      // While drain is busy with the first entry, the listed sale completes.
      sale.resolve(OK);
      await delivered;
      return OK;
    });
    ({ delivered } = await inbox.accept("/sale", "AA=="));
    await inbox.drain();
    assertEquals(sent, ["/sale", "/first"]);
  }));

Deno.test("drain honours the backoff, the ignore list and the attempt limit", () =>
  withKv(async (kv) => {
    await kv.set(["dlq", "1"], entry("/recent", { last_attempt: Date.now() }));
    await kv.set(["dlq", "2"], entry("/ignored"));
    await kv.set(["dlq", "3"], entry("/worn-out", { attempts: 500 }));
    await kv.set(["dlq", "4"], entry("/again", { attempts: 3 }));
    const sent: string[] = [];
    const inbox = new Inbox(kv, (t) => (sent.push(t), Promise.resolve(DOWN)), (t) => t === "/ignored");
    assertEquals(await inbox.drain(), { sent: 0, dropped: 2 });
    assertEquals(sent, ["/worn-out", "/again"]);
    assertEquals((await stored(kv)).map((e) => [e.topic, e.attempts]), [["/recent", 1], ["/again", 4]]);
    assert(backoffMs(100) === 300_000);
  }));

Deno.test("when storing fails, the ACK depends on the delivery", () =>
  withKv(async (kv) => {
    const tooBig = "A".repeat(80_000); // over the 64 KiB a KV value may hold
    await new Inbox(kv, () => Promise.resolve(OK)).accept("/c/d/dex", tooBig);
    await assertRejects(() => new Inbox(kv, () => Promise.resolve(DOWN)).accept("/c/d/dex", tooBig));
  }));
