import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { decodeBase64 } from 'https://deno.land/std@0.224.0/encoding/base64.ts'
import { notifyUsers } from '../_shared/notify.ts'
import { lowStockCrossed, saleStockLine, summarizeProductStock } from './product-stock.ts'
import type { ProductStock } from './product-stock.ts'
import { t, formatPrice, type Locale } from '../_shared/notification-i18n.ts'
import { decideSuppress, rebootCorroborates, REBOOT_CORRELATION_WINDOW_MS, REBOOT_CORRELATION_FORWARD_MS, SUPPRESS_WINDOW_MS, type SuppressCandidate } from "./suppress.ts";
import { buildTrayMap, mapSlotCounters, resolveItemNumber, type TrayMap } from './tray-mapping.ts';
import { clampCredit, decodeCardPayload } from './card-payload.ts';
import { deliverCredit } from '../_shared/deliver-credit.ts';
import { InvalidTraceError, parseMdbTrace, PRUNE_EVERY_N_BATCHES, TRACE_RETENTION_MS, type MdbTraceBatch } from './mdb-trace.ts';
import { InvalidIoStateError, parseIoState, type IoState } from './io-state.ts';
import { otaResultFromRestart, otaResultFromStatus, recordOtaResult, type OtaResult } from './ota-result.ts';
import { applyHeartbeatSignal, applyStatusNetwork, parseStatusExtras } from './network-status.ts';

// Sale payload format version carried in byte 1 of the 19-byte XOR-encrypted
// payload. v2 adds per-device monotonic sale_seq (bytes 14-17) + time_uncertain
// flag (byte 12 bit 0) so replays from the firmware queue or broker retention
// can be de-duplicated at the DB layer.
const SALE_PAYLOAD_V2 = 0x02;

/**
 * Stores the result of an OTA update and tells the members when it went wrong.
 * Best effort: the status or restart itself is already saved, and an error here
 * would make the forwarder deliver it again.
 */
async function handleOtaResult(
  adminClient: SupabaseClient,
  companyId: string,
  deviceId: string,
  result: OtaResult,
  reportedVersion?: unknown,
): Promise<void> {
  try {
    const { data: device } = await adminClient
      .from('embeddeds')
      .select('name, subdomain, firmware_version')
      .eq('id', deviceId)
      .eq('company', companyId)
      .maybeSingle();
    if (!device) return;

    const running = typeof reportedVersion === 'string' && reportedVersion
      ? reportedVersion
      : (device.firmware_version as string | null);
    const update = await recordOtaResult(adminClient, deviceId, result, running);
    if (!update || result === 'installed') return;

    const { data: machine } = await adminClient
      .from('vendingMachine')
      .select('id, name')
      .eq('embedded', deviceId)
      .maybeSingle();
    const label = (machine?.name as string | null) ??
      (device.name as string | null) ??
      (device.subdomain != null ? `#${device.subdomain}` : null);

    await notifyUsers(adminClient, companyId, 'ota_failed', (locale: Locale) => {
      const s = t(locale);
      const body = result === 'rolled_back' ? s.otaRolledBackBody : s.otaFailedBody;
      return {
        title: `⚠️ ${s.otaFailedTitle}`,
        body: body(label ?? s.unknownMachine, update.versionLabel, running),
        link: '/firmware',
        data: { type: 'ota_failed', machine_id: machine?.id ?? null, embedded_id: deviceId },
      };
    });
  } catch (err) {
    console.error('OTA result error:', err);
  }
}

function fromScaleFactor(p: number, x: number, y: number): number {
  return p * x * Math.pow(10, -y);
}

// --- DEX / EVA-DTS audit parser -------------------------------------------
// Extracts per-slot cumulative vend counters from a DEX audit stream. We only
// look at PA1 records: `PA1*<item_number>*<price>*<historical_vends>*<historical_value>*...`
// where fields are delimited by `*` and records by newline/CR. This is enough
// for sales reconciliation; deeper parsing (PA2, EA*, MA*) can be added later.
interface DexParseResult {
  slot_counters: Record<string, { vends: number; value_cents: number }>;
  total_vends: number;
  total_value: number;
}

function parseDexAudit(bytes: Uint8Array): DexParseResult {
  const text = new TextDecoder('latin1').decode(bytes);
  const slot_counters: Record<string, { vends: number; value_cents: number }> = {};
  let total_vends = 0;
  let total_value_cents = 0;

  // DEX records are separated by CR/LF; split tolerantly.
  for (const rawLine of text.split(/[\r\n]+/)) {
    const line = rawLine.trim();
    if (!line.startsWith('PA1')) continue;

    const fields = line.split('*');
    if (fields.length < 5) continue;

    const itemNumber = fields[1]?.trim();
    const vends = Number.parseInt(fields[3] ?? '', 10);
    const valueCents = Number.parseInt(fields[4] ?? '', 10);

    if (!itemNumber || !Number.isFinite(vends) || !Number.isFinite(valueCents)) continue;

    slot_counters[itemNumber] = { vends, value_cents: valueCents };
    total_vends += vends;
    total_value_cents += valueCents;
  }

  return {
    slot_counters,
    total_vends,
    total_value: total_value_cents / 100,
  };
}

// The machine's per-tray "internal tray number" mapping (see tray-mapping.ts).
// A failed lookup throws instead of degrading to "no mapping": the forwarder
// retries a 5xx, while a sale booked on the wrong slot would stay there for
// good — nothing backfills it.
async function loadTrayMap(adminClient: SupabaseClient, machineId: string): Promise<TrayMap> {
  const { data, error } = await adminClient
    .from('machine_trays')
    .select('item_number, internal_item_number')
    .eq('machine_id', machineId)
    .not('internal_item_number', 'is', null);
  if (error) throw error;
  return buildTrayMap(data ?? []);
}

Deno.serve(async (req) => {
  try {
    // Verify webhook secret
    const secret = req.headers.get('X-Webhook-Secret');
    const expectedSecret = Deno.env.get('MQTT_WEBHOOK_SECRET');
    if (!expectedSecret || secret !== expectedSecret) {
      return new Response(JSON.stringify({ error: 'unauthorized' }), { status: 401 });
    }

    const body = await req.json();
    const { topic, payload: payloadB64 } = body;

    // Parse topic: /{company_id}/{device_id}/{event_type}
    const match = topic.match(/^\/([^/]+)\/([^/]+)\/(sale|status|paxcounter|mdb-log|mdb-trace|restart|dex|card|io)$/);
    if (!match) {
      return new Response(JSON.stringify({ error: 'invalid topic' }), { status: 400 });
    }

    const companyId = match[1];
    const deviceId = match[2];
    const eventType = match[3];

    // Service-role admin client (machine-to-machine, no user auth)
    const adminClient = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
    );

    // Status event: simple UTF-8 payload, no encryption
    // Formats: "online|v:1.0.0|b:Mar  1 2026 14:30:00 +0100", "offline", "ota_updating", "ota_success", "ota_failed"
    if (eventType === 'status') {
      const statusBytes = decodeBase64(payloadB64);
      const rawStatus = new TextDecoder().decode(statusBytes);

      // Parse "online|v:1.0.0|b:Mar  1 2026 14:30:00 +0100"
      // → status = "online", firmware_version = "1.0.0", build_date = ISO timestamp
      const parts = rawStatus.split('|');
      const status = parts[0];
      let firmwareVersion: string | undefined;
      let firmwareBuildDate: string | undefined;

      for (let i = 1; i < parts.length; i++) {
        if (parts[i].startsWith('v:')) {
          firmwareVersion = parts[i].substring(2);
        } else if (parts[i].startsWith('b:')) {
          // C __DATE__ __TIME__ + CMake %z offset: "Mar  1 2026 14:30:00 +0100"
          const raw = parts[i].substring(2);
          const parsed = new Date(raw);
          if (!isNaN(parsed.getTime())) {
            firmwareBuildDate = parsed.toISOString();
          }
        }
      }

      // Extra key:value segments (parts[3+]): uplink kind, network and signal.
      // Old firmware sends only 3 parts → no extras → diagnostics untouched.
      const networkExtras = parseStatusExtras(parts.slice(3));

      const updatePayload: Record<string, any> = {
        status,
        status_at: new Date().toISOString(),
      };

      // Track when device came online (for uptime calculation).
      // Only set on 'online' — not on offline/ota states which would reset it.
      if (status === 'online') {
        updatePayload.online_since = new Date().toISOString();
      }

      // Only update firmware fields when present (don't clear on offline/ota states)
      if (firmwareVersion) {
        updatePayload.firmware_version = firmwareVersion;
      }
      if (firmwareBuildDate) {
        updatePayload.firmware_build_date = firmwareBuildDate;
      }

      // Merge uplink telemetry into mdb_diagnostics jsonb if present.
      // Read-modify-write so we don't clobber other diagnostic fields the
      // mdb-log handler may have written (state, addr, polls, chkErr, etc).
      if (Object.keys(networkExtras).length > 0) {
        const { data: existing } = await adminClient
          .from('embeddeds')
          .select('mdb_diagnostics')
          .eq('id', deviceId)
          .maybeSingle();
        const prev = (existing?.mdb_diagnostics as Record<string, unknown> | null) ?? null;
        const next = applyStatusNetwork(prev, networkExtras, new Date().toISOString());
        if (next) updatePayload.mdb_diagnostics = next;
      }

      const { error } = await adminClient
        .from('embeddeds')
        .update(updatePayload)
        .eq('id', deviceId);

      if (error) throw error;

      const otaResult = otaResultFromStatus(status);
      if (otaResult) await handleOtaResult(adminClient, companyId, deviceId, otaResult);

      return new Response(JSON.stringify({ ok: true }), { status: 200 });
    }

    // MDB diagnostics: plain JSON, no encryption
    // Payload: {"state":"ENABLED","addr":"0x10","polls":1500,"chkErr":0,"lastCmd":"READER_ENABLE"}
    if (eventType === 'mdb-log') {
      const logBytes = decodeBase64(payloadB64);
      const rawJson = new TextDecoder().decode(logBytes);

      let diag: Record<string, unknown>;
      try {
        diag = JSON.parse(rawJson);
      } catch {
        return new Response(JSON.stringify({ error: 'invalid JSON in mdb-log payload' }), {
          status: 400,
          headers: { 'Content-Type': 'application/json' },
        });
      }

      const newState = diag.state as string | undefined;
      if (!newState) {
        return new Response(JSON.stringify({ error: 'missing state field in mdb-log' }), {
          status: 400,
          headers: { 'Content-Type': 'application/json' },
        });
      }

      // Read current diagnostics to detect state change + check if device is marked online
      const { data: deviceRow, error: fetchErr } = await adminClient
        .from('embeddeds')
        .select('mdb_diagnostics, company, status')
        .eq('id', deviceId)
        .single();

      if (fetchErr) throw fetchErr;
      if (!deviceRow) {
        return new Response(JSON.stringify({ error: 'device not found' }), {
          status: 404,
          headers: { 'Content-Type': 'application/json' },
        });
      }

      const prevState = (deviceRow.mdb_diagnostics as Record<string, unknown> | null)?.state as string | undefined;
      const stateChanged = prevState !== newState;

      // Merge diagnostics with previous snapshot so sibling blocks
      // written by other handlers (e.g. cellular telemetry from the
      // status-payload parser) are preserved. Without this merge, every
      // 5-minute mdb-log heartbeat would wipe `cellular`, making the
      // network badge disappear shortly after every reconnect.
      const prevDiag = (deviceRow.mdb_diagnostics as Record<string, unknown> | null) ?? {};
      // A live WiFi `rssi` goes into the `network` block, not top level.
      const nowIso = new Date().toISOString();
      const diagFields = applyHeartbeatSignal(diag, prevDiag.network, nowIso);
      const diagPayload = { ...prevDiag, ...diagFields, updated_at: nowIso };

      // If device is sending mdb-log, it's clearly online — fix status if
      // the forwarder missed the initial 'online' message (e.g. after server restart)
      const updateFields: Record<string, any> = {
        mdb_diagnostics: diagPayload,
        status_at: new Date().toISOString(),
      };
      if (deviceRow.status !== 'online') {
        updateFields.status = 'online';
        updateFields.online_since = new Date().toISOString();
      }

      const { error: updateErr } = await adminClient
        .from('embeddeds')
        .update(updateFields)
        .eq('id', deviceId);

      if (updateErr) throw updateErr;

      // Insert history row only on state change
      if (stateChanged) {
        const { error: insertErr } = await adminClient
          .from('mdb_log')
          .insert({
            embedded_id: deviceId,
            state: newState,
            prev_state: prevState ?? null,
            addr: (diag.addr as string) ?? null,
            polls: (diag.polls as number) ?? null,
            chk_err: (diag.chkErr as number) ?? null,
            last_cmd: (diag.lastCmd as string) ?? null,
            vmc_level: (diag.vmcLevel as number) ?? null,
            raw: diag,
          });

        if (insertErr) throw insertErr;
      }

      return new Response(JSON.stringify({ ok: true, state_changed: stateChanged }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    // Live MDB bus trace: plain JSON batches of raw bus words, published by
    // the firmware only while an operator has a trace running (config cmd 0x33).
    // Payload: {"drop":0,"f":[[12,"t","10B"],[9,"r","1120"]]} — see mdb-trace.ts.
    // One row per batch; the management frontend renders them live through
    // realtime. Short-lived debug data, pruned below.
    if (eventType === 'mdb-trace') {
      let batch: MdbTraceBatch;
      try {
        batch = parseMdbTrace(new TextDecoder().decode(decodeBase64(payloadB64)));
      } catch (err) {
        if (err instanceof InvalidTraceError) {
          return new Response(JSON.stringify({ error: err.message }), {
            status: 400,
            headers: { 'Content-Type': 'application/json' },
          });
        }
        throw err;
      }

      const { error: insertErr } = await adminClient
        .from('mdb_trace')
        .insert({ embedded_id: deviceId, frames: batch.frames, dropped: batch.dropped });

      if (insertErr) {
        // 23503 = unknown device in the topic, 22P02 = device id is not a uuid.
        // Both are permanent: answer 4xx so nothing retries a stale trace.
        if (insertErr.code === '23503') {
          return new Response(JSON.stringify({ error: 'device not found' }), {
            status: 404,
            headers: { 'Content-Type': 'application/json' },
          });
        }
        if (insertErr.code === '22P02') {
          return new Response(JSON.stringify({ error: 'invalid device id' }), {
            status: 400,
            headers: { 'Content-Type': 'application/json' },
          });
        }
        throw insertErr;
      }

      // Retention: a trace is live debugging, not history. Prune on roughly
      // one batch in PRUNE_EVERY_N_BATCHES so it costs no extra query per batch.
      if (Math.random() * PRUNE_EVERY_N_BATCHES < 1) {
        const cutoff = new Date(Date.now() - TRACE_RETENTION_MS).toISOString();
        const { error: pruneErr } = await adminClient
          .from('mdb_trace')
          .delete()
          .eq('embedded_id', deviceId)
          .lt('created_at', cutoff);
        if (pruneErr) console.warn(`mdb-trace prune failed for ${deviceId}: ${pruneErr.message}`);
      }

      return new Response(JSON.stringify({ ok: true, frames: batch.frames.length }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    // I/O test snapshot (WROOM-1U): plain JSON, published only while an
    // operator runs the machine's I/O test (config cmd 0x36) — see io-state.ts.
    // Overwrites embeddeds.io_state; the frontend follows it through realtime.
    if (eventType === 'io') {
      let state: IoState;
      try {
        state = parseIoState(new TextDecoder().decode(decodeBase64(payloadB64)));
      } catch (err) {
        if (err instanceof InvalidIoStateError) {
          return new Response(JSON.stringify({ error: err.message }), {
            status: 400,
            headers: { 'Content-Type': 'application/json' },
          });
        }
        throw err;
      }

      const { error: updateErr } = await adminClient
        .from('embeddeds')
        .update({ io_state: { ...state, updated_at: new Date().toISOString() } })
        .eq('id', deviceId);

      if (updateErr) {
        // 22P02 = device id in the topic is not a uuid: permanent, don't retry.
        if (updateErr.code === '22P02') {
          return new Response(JSON.stringify({ error: 'invalid device id' }), {
            status: 400,
            headers: { 'Content-Type': 'application/json' },
          });
        }
        throw updateErr;
      }

      return new Response(JSON.stringify({ ok: true }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    // Device restart event: plain JSON, no encryption
    // Payload: {"reason":"mqtt_watchdog","uptime":598,"fw":"1.0.0","hw_reason":"SW_CPU_RESET"}
    if (eventType === 'restart') {
      const restartBytes = decodeBase64(payloadB64);
      const rawJson = new TextDecoder().decode(restartBytes);

      let data: Record<string, unknown>;
      try {
        data = JSON.parse(rawJson);
      } catch {
        return new Response(JSON.stringify({ error: 'invalid JSON in restart payload' }), {
          status: 400,
          headers: { 'Content-Type': 'application/json' },
        });
      }

      const reason = data.reason as string | undefined;
      if (!reason) {
        return new Response(JSON.stringify({ error: 'missing reason field in restart' }), {
          status: 400,
          headers: { 'Content-Type': 'application/json' },
        });
      }

      // Insert restart log entry
      const { error: insertErr } = await adminClient
        .from('device_restarts')
        .insert({
          embedded_id: deviceId,
          reason,
          uptime_sec: (data.uptime as number) ?? null,
          firmware_version: (data.fw as string) ?? null,
          hw_reason: (data.hw_reason as string) ?? null,
          raw: data,
        });

      if (insertErr) throw insertErr;

      // Update embeddeds with latest restart info
      const { error: updateErr } = await adminClient
        .from('embeddeds')
        .update({
          last_restart_reason: reason,
          last_restart_at: new Date().toISOString(),
        })
        .eq('id', deviceId);

      if (updateErr) throw updateErr;

      const otaResult = otaResultFromRestart(reason);
      if (otaResult) await handleOtaResult(adminClient, companyId, deviceId, otaResult, data.fw);

      return new Response(JSON.stringify({ ok: true }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    // DEX / card / sale / paxcounter: look up device first (all four need passkey or embedded_id)
    const { data: embeddedData, error: lookupError } = await adminClient
      .from('embeddeds')
      .select('passkey, id, owner_id, company')
      .eq('id', deviceId);

    if (lookupError) throw lookupError;
    if (!embeddedData || embeddedData.length === 0) {
      return new Response(JSON.stringify({ error: 'device not found' }), { status: 404 });
    }

    const embedded = embeddedData[0];

    // DEX telemetry: raw audit bytes, no XOR / no checksum / variable length.
    // Stored for belt-and-suspenders sales reconciliation (see dex_snapshots
    // + dex_reconcile_gaps migration).
    if (eventType === 'dex') {
      const dexBytes = decodeBase64(payloadB64);
      const parsed = parseDexAudit(dexBytes);

      // The parsed slot keys go through the same translation as the sale path
      // (per-tray mapping, then per-machine offset), so DEX counters and
      // `sales.item_number` stay in one number space. `raw` below is
      // deliberately NOT touched: it is the machine's own audit record and must
      // stay verbatim.
      const { data: dexMachine } = await adminClient
        .from('vendingMachine')
        .select('id, item_number_offset')
        .eq('embedded', embedded.id)
        .maybeSingle();

      const slotCounters = mapSlotCounters(
        parsed.slot_counters,
        dexMachine ? await loadTrayMap(adminClient, dexMachine.id) : new Map(),
        dexMachine?.item_number_offset ?? 0,
      );

      const { error: insertErr } = await adminClient
        .from('dex_snapshots')
        .insert({
          embedded_id: embedded.id,
          raw: `\\x${Array.from(dexBytes).map((b) => b.toString(16).padStart(2, '0')).join('')}`,
          slot_counters: slotCounters,
          total_vends: parsed.total_vends,
          total_value: parsed.total_value,
        });

      if (insertErr) throw insertErr;
      return new Response(JSON.stringify({ ok: true, slots: Object.keys(slotCounters).length }), { status: 200 });
    }

    // RFID card presented at the reader on the pulse input. Resolve the card
    // account, then hand its balance to the machine over the same /credit
    // topic send-credit uses. The vend that follows comes back as a normal
    // cashless sale and is charged to the session opened here.
    if (eventType === 'card') {
      const cardBytes = new Uint8Array(decodeBase64(payloadB64));
      const decoded = decodeCardPayload(cardBytes, embedded.passkey);

      if (!decoded.ok) {
        // 4xx: the forwarder drops these instead of retrying forever. A card
        // read is only useful while the customer is still standing there.
        return new Response(JSON.stringify({ error: decoded.error }), {
          status: 400,
          headers: { 'Content-Type': 'application/json' },
        });
      }

      const { uidHex, cardType } = decoded.card;

      const { data: resolvedRows, error: resolveError } = await adminClient.rpc(
        'card_account_resolve',
        { p_company_id: embedded.company, p_card_uid: uidHex },
      );
      if (resolveError) throw resolveError;

      const account = Array.isArray(resolvedRows) ? resolvedRows[0] : resolvedRows;
      if (!account) throw new Error('card_account_resolve returned no account');

      // A blocked card gets 0, which the firmware reads as "cancel the
      // session" — same as an empty account.
      const credit = account.account_active ? clampCredit(account.account_balance) : 0;

      if (credit > 0) {
        const { error: sessionError } = await adminClient.rpc('card_session_open', {
          p_company_id: embedded.company,
          p_embedded_id: embedded.id,
          p_account_id: account.account_id,
          p_card_uid: uidHex,
          p_credit: credit,
        });
        if (sessionError) throw sessionError;
      } else {
        // No spendable credit: make sure an older session can't absorb the
        // next sale on this machine.
        await adminClient.rpc('card_session_close', {
          p_embedded_id: embedded.id,
          p_reason: 'no_credit',
        });
      }

      // closeCardSession: false — the session for this very card was just
      // opened above; deliverCredit's default would close it again.
      await deliverCredit(embedded.company, embedded.id, embedded.passkey, credit, {
        closeCardSession: false,
      });

      // ── Activity log (best-effort) ──────────────────────────────────────
      try {
        await adminClient.from('activity_log').insert({
          company_id: embedded.company,
          entity_type: 'card_account',
          entity_id: account.account_id,
          action: account.account_created ? 'card_account_created' : 'card_credit_sent',
          metadata: {
            device_id: embedded.id,
            card_uid: uidHex,
            card_type: cardType,
            account_name: account.account_name,
            balance: account.account_balance,
            credit_sent: credit,
            blocked: !account.account_active,
          },
        });
      } catch (logErr) {
        console.error('Activity log error:', logErr);
      }

      return new Response(
        JSON.stringify({
          ok: true,
          account_created: account.account_created,
          credit_sent: credit,
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      );
    }

    // Sale and paxcounter: encrypted payload
    const payload = new Uint8Array(decodeBase64(payloadB64));

    if (payload.length !== 19) {
      return new Response(JSON.stringify({ error: 'invalid payload length' }), { status: 400 });
    }

    const passkey: number[] = [...embedded.passkey].map((c: string) => c.charCodeAt(0));

    // XOR decrypt bytes 1-18 with passkey
    for (let k = 0; k < passkey.length; k++) {
      payload[k + 1] ^= passkey[k];
    }

    // Validate checksum: sum(bytes 0..17) & 0xFF === byte 18
    const chk = payload.slice(0, -1).reduce((acc, val) => acc + val, 0);
    if (payload[payload.length - 1] !== (chk & 0xff)) {
      return new Response(JSON.stringify({ error: 'checksum mismatch' }), { status: 400 });
    }

    const payloadVersion = payload[1];

    // Extract timestamp (bytes 8-11, big-endian) for use as sale timestamp
    const timestampSec =
      (payload[8] << 24) |
      (payload[9] << 16) |
      (payload[10] << 8) |
      payload[11];
    const timestampUnsigned = timestampSec >>> 0;

    // No timestamp window validation here — this webhook is already authenticated
    // via X-Webhook-Secret, so replay protection is redundant. Skipping the check
    // allows the MQTT broker to queue messages during forwarder downtime.

    if (eventType === 'sale') {
      const cmd = payload[0];
      const itemPrice =
        (payload[2] << 24) |
        (payload[3] << 16) |
        (payload[4] << 8) |
        payload[5];
      const itemNumber = ((payload[6] << 8) | payload[7]) & 0xFFFF;

      // The machine is resolved here rather than in the push block below because
      // the reported item number has to be translated before the insert.
      // Same query the push path used to make on its own — not an extra round
      // trip, just an earlier one.
      const { data: machine } = await adminClient
        .from('vendingMachine')
        .select('id, name, item_number_offset')
        .eq('embedded', embedded.id)
        .maybeSingle();

      // The tray whose internal tray number was reported, else raw + offset.
      // No backfill: rows written before the operator configured either keep
      // their raw numbers on purpose.
      const effectiveItemNumber = resolveItemNumber(
        itemNumber,
        machine ? await loadTrayMap(adminClient, machine.id) : new Map(),
        machine?.item_number_offset ?? 0,
      );

      // 0x21 = CASH_SALE (coin/bill), 0x23 = CARD_SALE (credit card / cashless device #2), 0x24 = CASHLESS_SALE
      const channel = cmd === 0x23 ? 'card' : cmd === 0x24 ? 'cashless' : 'cash';

      const salePrice = fromScaleFactor(itemPrice >>> 0, 1, 2);

      // Older v1 payloads have no idempotency info — those stay best-effort.
      let saleSeq: number | null = null;
      let timeUncertain = false;
      if (payloadVersion === SALE_PAYLOAD_V2) {
        const flags = payload[12];
        timeUncertain = (flags & 0x01) !== 0;
        saleSeq =
          (payload[14] * 0x1000000) +
          ((payload[15] << 16) | (payload[16] << 8) | payload[17]);
      }

      // Sale time: prefer device clock; if the device flagged `time_uncertain`
      // (SNTP had not synced when the vend happened) fall back to the server
      // receive time. Better to record the sale with a ~outage-length drift
      // than to drop it.
      const saleTime = timeUncertain || timestampUnsigned === 0
        ? new Date().toISOString()
        : new Date(timestampUnsigned * 1000).toISOString();

      // Brownout duplicate guard: a re-reported cash sale after a reboot arrives
      // time_uncertain and re-enqueued with a NEW seq (so the seq idempotency
      // below can't catch it). Only time_uncertain sales are checked, so normal
      // rapid repeat sales are never affected. Window ±SUPPRESS_WINDOW_MS;
      // misses (very slow reconnect) are safe — they fall through to insert and
      // surface as phantoms in the Nayax reconciliation tool.
      if (timeUncertain) {
        const incomingMs = Date.parse(saleTime);
        const { data: candRows } = await adminClient
          .from('sales')
          .select('id, created_at, product_id')
          .eq('embedded_id', embedded.id)
          .eq('item_number', effectiveItemNumber)
          .eq('item_price', salePrice)
          .eq('channel', channel)
          .gte('created_at', new Date(incomingMs - SUPPRESS_WINDOW_MS).toISOString())
          .lte('created_at', new Date(incomingMs + SUPPRESS_WINDOW_MS).toISOString())
          .order('created_at', { ascending: false })
          .limit(20);  // bounded: same-key sales within ±30s are at most a handful
        const candidates: SuppressCandidate[] = (candRows ?? []).map(
          (r: { id: string; created_at: string; product_id: string | null }) => ({ id: r.id, createdAtMs: Date.parse(r.created_at) }),
        );
        const matchedId = decideSuppress({ timeUncertain, createdAtMs: incomingMs }, candidates, SUPPRESS_WINDOW_MS);
        if (matchedId) {
          // Reboot-correlation gate: a brownout re-report only follows an
          // actual device reset, so it has a row in device_restarts near the
          // receive time. A genuine repeat purchase on a stable device has
          // none — without a corroborating restart we fall through and insert
          // the sale normally instead of auto-removing it.
          const { data: restartRows } = await adminClient
            .from('device_restarts')
            .select('created_at')
            .eq('embedded_id', embedded.id)
            .gte('created_at', new Date(incomingMs - REBOOT_CORRELATION_WINDOW_MS).toISOString())
            .lte('created_at', new Date(incomingMs + REBOOT_CORRELATION_FORWARD_MS).toISOString())
            .order('created_at', { ascending: false })
            .limit(5);
          const restartMs = (restartRows ?? []).map((r: { created_at: string }) => Date.parse(r.created_at));

          // No nearby reboot → genuine repeat purchase; fall through to the
          // normal sales insert below instead of auto-removing it.
          if (rebootCorroborates(restartMs, incomingMs)) {
            const matchedRow = (candRows ?? []).find((r) => r.id === matchedId);
            const { error: suppressErr } = await adminClient.from('suppressed_sales').insert([{
              embedded_id: embedded.id,
              item_number: effectiveItemNumber,
              item_price: salePrice,
              channel,
              sale_seq: saleSeq,
              // raw device timestamp, NOT saleTime (which is server time here)
              device_created_at: timestampUnsigned > 0 ? new Date(timestampUnsigned * 1000).toISOString() : null,
              received_at: new Date().toISOString(),
              matched_sale_id: matchedId,
              reason: 'time_uncertain_duplicate',
              product_id: matchedRow?.product_id ?? null,
            }]);
            if (!suppressErr) {
              return new Response(JSON.stringify({ ok: true, suppressed: true }), { status: 200 });
            }
            console.error('suppressed_sales insert failed; falling through to normal sales insert:', suppressErr);
            // fall through to the existing sales insert below — never drop a real sale silently
          }
        }
      }

      // Idempotency: replays from the device queue / broker retention /
      // forwarder DLQ hit the UNIQUE(embedded_id, sale_seq) index and raise
      // 23505. Treat that as a successful duplicate — the row already
      // exists and the BEFORE INSERT trigger for stock decrement only fires
      // once on the original insert.
      // `.select('id')` so the card-account charge below can reference the
      // row it is settling — the ledger's UNIQUE(sale_id) is what makes a
      // webhook replay charge the account exactly once.
      const { data: insertedSale, error: insertError } = await adminClient
        .from('sales')
        .insert([{
          owner_id: embedded.owner_id,
          embedded_id: embedded.id,
          item_number: effectiveItemNumber,
          item_price: salePrice,
          channel,
          created_at: saleTime,
          sale_seq: saleSeq,
          time_uncertain: timeUncertain,
        }])
        .select('id')
        .maybeSingle();

      if (insertError) {
        const code = (insertError as { code?: string }).code;
        if (code === '23505') {
          return new Response(JSON.stringify({ ok: true, duplicate: true }), { status: 200 });
        }
        throw insertError;
      }

      // ── Card account settlement (best-effort, never blocks sale recording) ──
      // Only cashless vends can come from a card session; coin, bill and the
      // sniffed Nayax terminal never do. card_account_charge_vend is a no-op
      // when the device has no live session, which is the normal case for
      // machines without a reader.
      if (channel === 'cashless') {
        try {
          const { data: chargedRows, error: chargeError } = await adminClient.rpc(
            'card_account_charge_vend',
            {
              p_embedded_id: embedded.id,
              p_amount: salePrice,
              p_sale_id: insertedSale?.id ?? null,
            },
          );
          if (chargeError) throw chargeError;

          const charged = Array.isArray(chargedRows) ? chargedRows[0] : chargedRows;
          if (charged) {
            await adminClient.from('activity_log').insert({
              company_id: embedded.company,
              entity_type: 'card_account',
              entity_id: charged.account_id,
              action: 'card_account_charged',
              metadata: {
                device_id: embedded.id,
                sale_id: insertedSale?.id ?? null,
                account_name: charged.account_name,
                amount: salePrice,
                balance_after: charged.new_balance,
              },
            });
          }
        } catch (chargeErr) {
          console.error('Card account charge error:', chargeErr);
        }
      }

      // Hoisted out of the push-notification try block below so the
      // activity-log insert further down can also reference them.
      let productName: string | undefined;
      let tray: { product_id: string | null; current_stock: number; min_stock: number; capacity: number; fill_when_below: number } | null = null;

      // ── Push notification dispatch (best-effort, never blocks sale recording) ──
      try {
        // `machine` is resolved above, before the insert, because the
        // item-number translation needs it. Reused here for tray + product lookup.
        let productImageUrl: string | undefined;
        // Summed over every slot of the sold product in this machine — the
        // push judges the product, not the spiral (see product-stock.ts).
        let productStock: ProductStock | undefined;

        if (machine) {
          const { data: trayRow } = await adminClient
            .from('machine_trays')
            .select('product_id, current_stock, min_stock, capacity, fill_when_below')
            .eq('machine_id', machine.id)
            .eq('item_number', effectiveItemNumber)
            .maybeSingle();
          tray = trayRow;

          if (tray?.product_id) {
            const { data: product } = await adminClient
              .from('products')
              .select('name, image_path')
              .eq('id', tray.product_id)
              .maybeSingle();

            if (product?.name) productName = product.name;
            if (product?.image_path) {
              // Env-var names differ between prod (SUPABASE_PUBLIC_URL) and
              // local dev (PUBLIC_SUPABASE_URL). Fall back to SUPABASE_URL
              // last — that is the internal kong:8000 address in Docker and
              // not reachable from mobile devices.
              const supabaseUrl =
                Deno.env.get('SUPABASE_PUBLIC_URL') ??
                Deno.env.get('PUBLIC_SUPABASE_URL') ??
                Deno.env.get('SUPABASE_URL');
              productImageUrl = `${supabaseUrl}/storage/v1/object/public/product-images/${product.image_path}`;
            }
          }

          if (tray?.product_id) {
            const { data: productSlots } = await adminClient
              .from('machine_trays')
              .select('item_number, current_stock, capacity, min_stock, fill_when_below')
              .eq('machine_id', machine.id)
              .eq('product_id', tray.product_id);
            productStock = summarizeProductStock(productSlots?.length ? productSlots : [{ item_number: effectiveItemNumber, ...tray }]);
          } else if (tray) {
            productStock = summarizeProductStock([{ item_number: effectiveItemNumber, ...tray }]);
          }
        }

        // 1. Sale notification — three-line layout on iOS (title / subtitle /
        //    body), merged on Android+web (subtitle\nbody). Localized per
        //    recipient and per channel (push / email) via notifyUsers.
        const itemLabel = productName ?? `Item #${effectiveItemNumber}`;
        const machineLabel = machine?.name ? ` · ${machine.name}` : '';

        await notifyUsers(adminClient, embedded.company, 'sale', (locale: Locale) => {
          const strings = t(locale);
          const priceStr = formatPrice(salePrice, locale);

          let body: string;
          if (tray && productStock && typeof tray.current_stock === 'number' && typeof tray.capacity === 'number' && tray.capacity > 0) {
            body = saleStockLine(productStock, { item_number: effectiveItemNumber, ...tray }, strings);
          } else {
            body = strings.noStockInfo;
          }

          return {
            title: `💵 ${strings.sale}${machineLabel}`,
            subtitle: `${itemLabel} — ${priceStr}`,
            body,
            image: productImageUrl,
            link: machine ? `/machines/${machine.id}` : '/machines',
            data: { type: 'sale', embedded_id: embedded.id },
          };
        });

        // 2. Low stock notification — localized title + body. Still
        //    suppressed for users with sale enabled (sale push already
        //    carries stock info).
        if (machine && productStock && lowStockCrossed(productStock)) {
          const lowProduct = productStock;
          const itemLabelLow = productName ?? `Item #${effectiveItemNumber}`;
          const machineName = machine.name;

          await notifyUsers(adminClient, embedded.company, 'low_stock', (locale: Locale) => {
            const strings = t(locale);
            return {
              title: strings.lowStockTitle,
              body: `${itemLabelLow} in ${machineName}: ${lowProduct.current_stock}/${lowProduct.capacity} ${strings.remaining}`,
              image: productImageUrl,
              link: `/machines/${machine.id}`,
              data: { type: 'low_stock', machine_id: machine.id },
            };
          }, {
            suppressIfAlsoEnabled: 'sale',
          });
        }
      } catch (pushErr) {
        console.error('Push notification error:', pushErr);
      }

      // ── Activity log (best-effort) ──────────────────────────────────────────
      try {
        await adminClient.from('activity_log').insert({
          company_id: embedded.company,
          entity_type: 'sale',
          entity_id: embedded.id,
          action: 'sale_recorded',
          metadata: {
            item_number: effectiveItemNumber,
            price: salePrice,
            channel,
            device_id: embedded.id,
            product_id: tray?.product_id ?? null,
            product_name: productName ?? null,
            sale_seq: saleSeq,
            time_uncertain: timeUncertain,
          },
        });
      } catch (logErr) {
        console.error('Activity log error:', logErr);
      }
    }

    if (eventType === 'paxcounter') {
      const count = (payload[12] << 8) | payload[13];

      const paxTime = new Date(timestampUnsigned * 1000).toISOString();

      const { error: insertError } = await adminClient
        .from('paxcounter')
        .insert([{
          embedded_id: embedded.id,
          count,
          created_at: paxTime,
        }]);

      if (insertError) throw insertError;
    }

    return new Response(JSON.stringify({ ok: true }), { status: 200 });

  } catch (err) {
    return new Response(JSON.stringify({ error: err?.message ?? err }), {
      status: 500,
      headers: { 'Content-Type': 'application/json' },
    });
  }
});
