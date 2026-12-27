import mqtt from "npm:mqtt@5";
import { encodeBase64 } from "jsr:@std/encoding/base64";
import { type ForwardResult, Inbox } from "./inbox.ts";

const MQTT_HOST = Deno.env.get("MQTT_HOST") ?? "broker";
const MQTT_USER = Deno.env.get("MQTT_ADMIN_USER") ?? "admin";
const MQTT_PASS = Deno.env.get("MQTT_ADMIN_PASS") ?? "admin";
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const WEBHOOK_SECRET = Deno.env.get("MQTT_WEBHOOK_SECRET") ?? "";
const DLQ_PATH = Deno.env.get("DLQ_PATH") ?? "/data/dlq.db";
// A sale also sends its push and email notifications before it answers, so this
// is generous; it only has to catch a request that would never come back.
const WEBHOOK_TIMEOUT_MS = 60_000;

function errMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

// Topics: /{company_id}/{device_id}/{event}
// Leading / creates empty first level, so pattern is /+/+/{event}
// `/dex` is included so DEX audit snapshots reach the reconciliation pipeline.
// `/card` carries RFID card presentations from the reader on the pulse input.
const topics = [
  "/+/+/sale",
  "/+/+/status",
  "/+/+/paxcounter",
  "/+/+/mdb-log",
  "/+/+/mdb-trace",
  "/+/+/restart",
  "/+/+/dex",
  "/+/+/card",
  "/+/+/io",
];

// Topic prefixes that we deliberately drop without forwarding.
//
// `/healthcheck/` exists because something (likely an external uptime probe
// using the vmflow MQTT credentials) was publishing /healthcheck/ping/status,
// which the wildcard subscriptions pick up. mqtt-webhook then tries to
// UPDATE embeddeds.id=ping, the DB rejects "ping" as a uuid, the webhook
// returns 500, the message gets retried via DLQ, and the loop pegs the
// server. Filtering at the forwarder is the cheapest place to break it —
// the broker still queues the publish, we ACK it and silently drop.
const IGNORED_TOPIC_PREFIXES = ["/healthcheck/"];

function isIgnoredTopic(topic: string): boolean {
  return IGNORED_TOPIC_PREFIXES.some((p) => topic.startsWith(p));
}

// `/mdb-trace` batches are live debugging output published at QoS 0 ~2x/s
// while an operator watches the console. A batch that could not be delivered
// is worthless a minute later, so it is never queued in the DLQ (and a
// successful delivery is not worth a log line each). `/io` snapshots of the
// machine's I/O test tab are the same kind of live-only output.
function isLiveOnlyTopic(topic: string): boolean {
  return topic.endsWith("/mdb-trace") || topic.endsWith("/io");
}

// Messages are stored here before they are acknowledged, and stay until the
// webhook took them (see inbox.ts). DLQ_PATH is on a persistent Docker volume,
// so they survive forwarder restarts and Supabase outages longer than the
// broker's retention window.
const kv = await Deno.openKv(DLQ_PATH);

async function forward(topic: string, payload_b64: string): Promise<ForwardResult> {
  try {
    const res = await fetch(`${SUPABASE_URL}/functions/v1/mqtt-webhook`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Webhook-Secret": WEBHOOK_SECRET,
      },
      body: JSON.stringify({ topic, payload: payload_b64 }),
      signal: AbortSignal.timeout(WEBHOOK_TIMEOUT_MS),
    });
    if (res.ok) {
      await res.body?.cancel().catch(() => {});
      return { ok: true, status: res.status };
    }
    const body = await res.text().catch(() => "<no body>");
    return { ok: false, status: res.status, error: `HTTP ${res.status}: ${body.slice(0, 200)}` };
  } catch (err) {
    return { ok: false, status: null, error: errMessage(err) };
  }
}

const inbox = new Inbox(kv, forward, isIgnoredTopic);

async function drainLoop() {
  while (true) {
    try {
      const { sent, dropped } = await inbox.drain();
      if (sent || dropped) console.log(`DLQ drain: sent=${sent} dropped=${dropped}`);
    } catch (err) {
      console.error("DLQ drain loop error:", errMessage(err));
    }
    await new Promise((r) => setTimeout(r, 30_000));
  }
}

try {
  const replayed = await inbox.replayInterrupted();
  if (replayed) console.log(`Replayed ${replayed} message(s) interrupted by the last stop`);
} catch (err) {
  console.error("Replay of interrupted messages failed:", errMessage(err));
}

const client = mqtt.connect(`mqtt://${MQTT_HOST}:1883`, {
  clientId: "vmflow-forwarder",
  clean: false, // persistent session — broker queues QoS 1 messages while we're offline
  reconnectPeriod: 5000,
  username: MQTT_USER,
  password: MQTT_PASS,
});

client.on("connect", (connack: { sessionPresent: boolean }) => {
  console.log(`Connected to mqtt://${MQTT_HOST}:1883 (session present: ${connack.sessionPresent})`);
  // Always (re-)subscribe so new topics are picked up even with a persistent session
  client.subscribe(topics, { qos: 1 }, (err) => {
    if (err) console.error("Subscribe error:", err);
    else console.log("Subscribed to:", topics.join(", "));
  });
});

async function forwardLive(topic: string, payload_b64: string) {
  const { ok, status, error } = await forward(topic, payload_b64);
  if (!ok) console.warn(`${topic} -> ${status ?? "ERR"} (live-only, dropping): ${error}`);
}

// mqtt.js sends the PUBACK when handleMessage calls back. (A "message" listener
// would not do: the ACK does not wait for it.) An error means no ACK, so the
// broker delivers the message again after the next reconnect.
client.handleMessage = (packet, callback) => {
  const topic = packet.topic.toString();
  if (isIgnoredTopic(topic)) return callback();
  const payload = typeof packet.payload === "string" ? new TextEncoder().encode(packet.payload) : new Uint8Array(packet.payload);
  const payload_b64 = encodeBase64(payload);
  if (isLiveOnlyTopic(topic)) {
    forwardLive(topic, payload_b64);
    return callback();
  }
  inbox.accept(topic, payload_b64).then(
    () => callback(),
    (err) => {
      console.error(`${topic} not acknowledged: ${errMessage(err)}`);
      callback(err instanceof Error ? err : new Error(String(err)));
    },
  );
};

client.on("error", (err: Error) => console.error("MQTT error:", err));
client.on("reconnect", () => console.log("Reconnecting to MQTT..."));
client.on("close", () => console.log("MQTT connection closed"));

// Retry loop (fire-and-forget — runs for the lifetime of the process)
drainLoop();
