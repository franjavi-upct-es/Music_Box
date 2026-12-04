// Music Box · virtual box
//
// Implements the box side of docs/BOX_API.md so the app and the server can be
// tested together without hardware:
//   • §2 Bluetooth setup, served over HTTP under /ble/* (same steps and status
//     codes as the GATT service; the app uses it when built with BOX_SIM_URL)
//   • §3 the device-sync loop: events up, settings/messages/downloads down
//   • §4 behaviour: family messages first, played messages expire 24 h after
//     they are first played (unless an NFC card plays them)
//   • a control page at / with the box's buttons (Play, Stop, hold Stop). Like
//     the ESP32: any button confirms pairing, and /buttons/pair-combo (its
//     "two outer buttons held 3 s") starts pairing, same as hold Stop
//
// Audio isn't decoded: "playing" lasts the file's duration_ms / PLAYBACK_SPEED.
// State lives in DATA_DIR (the real box keeps it in SQLite).

const env = (k: string, d: string) => Deno.env.get(k) ?? d;
const PORT = Number(env("PORT", "8080"));
const DATA_DIR = env("DATA_DIR", "/data");
const SERIAL = env("SERIAL", "MB-4F21");
const CLAIM_CODE = env("CLAIM_CODE", "CLAIM-1234");
const FW = "sim-1.0.0";
/** Where the box reaches Supabase. Replaces the origin of the api_url the app
 * sends (the phone may see the server at another address). Audio downloads
 * go to the same address, like on the ESP32 (docs/BOX_API.md §3.2). */
const CLOUD_URL = env("CLOUD_URL", "http://127.0.0.1:54321");
const SYNC_SECONDS = Number(env("SYNC_INTERVAL_SECONDS", "10"));
const LIFETIME_MS = Number(env("MESSAGE_LIFETIME_SECONDS", String(24 * 3600))) * 1000;
const PLAYBACK_SPEED = Number(env("PLAYBACK_SPEED", "1"));
const PAIRING_MS = 5 * 60 * 1000;
const STORAGE_TOTAL = Number(env("STORAGE_TOTAL_BYTES", String(8 * 1024 ** 3)));
// Library audio never takes the last 512 KB (kept for family messages);
// messages may fill the storage up to the last 32 KB. Same as the firmware.
const MESSAGE_RESERVE = 512 * 1024, MIN_FREE = 32 * 1024;

// Status codes, docs/BOX_API.md §2.4
const PROV = { none: 0, receiving: 1, joining: 2, firstSync: 3, downloading: 4, ready: 5, badPassword: 0xe1, noInternet: 0xe2, rejected: 0xe3 };

type BoxMessage = {
  id: string; title: string; sender_name: string; duration_ms: number; nfc_card_id: string | null;
  file: string | null; played: boolean; playedAt: number | null; deliveredAt: number;
};
type LibraryItem = { audio_id: string; title: string; category: string; file: string | null; storedAt: number };
type Card = { id: string; content_kind: string | null; content_ref: string | null };
type BoxEvent = Record<string, unknown> & { type: string };

type State = {
  // fromApp: the address exactly as the app sent it (a real box would use it).
  cloud: { apiUrl: string; secret: string; fromApp?: string } | null;
  wifi: string | null;
  settings: Record<string, unknown> | null;
  dial: unknown[]; routines: unknown[]; cards: Card[];
  messages: BoxMessage[];
  library: LibraryItem[];
  queue: BoxEvent[];
};

const fresh = (): State => ({ cloud: null, wifi: null, settings: null, dial: [], routines: [], cards: [], messages: [], library: [], queue: [] });
const statePath = `${DATA_DIR}/box.json`;
let S: State = fresh();
try { S = { ...fresh(), ...JSON.parse(await Deno.readTextFile(statePath)) }; } catch { /* first boot */ }
await Deno.mkdir(`${DATA_DIR}/audio`, { recursive: true });
const save = () => Deno.writeTextFile(statePath, JSON.stringify(S, null, 2));

// RAM only, like the firmware
let pairingUntil = 0, pairingConfirmed = false, provStatus = S.cloud ? PROV.ready : PROV.none;
let lastSync: { at: number; ok: boolean; error?: string } | null = null;
let player: { kind: "message" | "audio"; id: string; title: string; endsAt: number; remaining: number; paused: boolean } | null = null;
let playlist: string[] = []; // message ids still to play
const log: { at: number; text: string }[] = [];
const say = (text: string) => { log.unshift({ at: Date.now(), text }); log.length = Math.min(log.length, 40); console.log(`[box ${SERIAL}] ${text}`); };
const inPairing = () => pairingUntil > Date.now();

function rewrite(url: string): string {
  const u = new URL(url), c = new URL(CLOUD_URL);
  u.protocol = c.protocol; u.host = c.host;
  return u.toString();
}

// ------------------------------------------------------------------- sync --
let syncing = false, syncAgain = false;
function syncSoon() { if (syncing) syncAgain = true; else setTimeout(sync, 50); }

async function sync() {
  if (!S.cloud || syncing) return;
  syncing = true;
  try {
    const used = await storageUsed();
    const events = [...S.queue, { type: "heartbeat", storage_used_bytes: used, storage_total_bytes: STORAGE_TOTAL, software_version: FW, wifi_name: S.wifi }];
    const res = await fetch(S.cloud.apiUrl, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ serial: SERIAL, secret: S.cloud.secret, events }),
    });
    const body = await res.json().catch(() => ({}));
    // Only device-sync's own answer means the box was removed or reset on the
    // server; a gateway in front of it also answers 401 (an outage).
    if (res.status === 401 && body?.error === "invalid_device_credentials") {
      S.cloud = null;
      if (provStatus === PROV.firstSync) {
        // During setup: stay in pairing mode, still confirmed, so the app can
        // try again at once (it shows 0xE3 "try again in a moment").
        say("the server refused the details from the app (401)");
      } else {
        say("the server no longer knows this box (401): forgetting the cloud link and entering pairing");
        provStatus = PROV.none; startPairing();
      }
      await save();
      throw new Error("invalid_device_credentials");
    }
    if (res.status === 401) throw new Error(`device-sync 401 from the gateway (not from device-sync): the link is kept ${JSON.stringify(body)}`);
    if (!res.ok) throw new Error(`device-sync ${res.status} ${JSON.stringify(body)}`);
    S.queue.splice(0, events.length - 1); // sent (the heartbeat was never queued)
    await apply(body);
    lastSync = { at: Date.now(), ok: true };
  } catch (e) {
    lastSync = { at: Date.now(), ok: false, error: String(e) };
    console.error(`[box ${SERIAL}] sync failed: ${e}`);
  } finally {
    syncing = false;
    await save();
    if (syncAgain) { syncAgain = false; syncSoon(); }
  }
}

// deno-lint-ignore no-explicit-any
async function apply(p: any) {
  S.settings = p.settings ?? S.settings;
  S.dial = p.dial ?? []; S.routines = p.routines ?? []; S.cards = p.cards ?? [];
  await applyKeep(p.keep);
  let fetched = false;
  for (const m of p.messages ?? []) {
    if (S.messages.some((x) => x.id === m.id)) { S.queue.push({ type: "message_delivered", message_id: m.id }); fetched = true; continue; }
    if (m.audio_url && !(await fits(m, true))) continue;
    const file = m.audio_url ? await download(m.audio_url, `msg-${m.id}`) : null;
    if (m.audio_url && !file) continue; // retried after the next sync, not Delivered without its audio
    S.messages.push({ id: m.id, title: m.title, sender_name: m.sender_name ?? "", duration_ms: m.duration_ms, nfc_card_id: m.nfc_card_id ?? null, file, played: false, playedAt: null, deliveredAt: Date.now() });
    S.queue.push({ type: "message_delivered", message_id: m.id });
    say(`message stored: “${m.title}” from ${m.sender_name || "family"}${file ? "" : " (no audio)"}`);
    fetched = true;
  }
  for (const d of p.downloads ?? []) {
    if (S.library.some((x) => x.audio_id === d.audio_id)) { S.queue.push({ type: "audio_stored", audio_id: d.audio_id }); fetched = true; continue; }
    if (d.audio_url && !(await fits(d, false))) continue;
    S.queue.push({ type: "audio_progress", audio_id: d.audio_id, progress: 0.5 });
    const file = d.audio_url ? await download(d.audio_url, `audio-${d.audio_id}`) : null;
    if (d.audio_url && !file) continue; // retried after the next sync
    S.library.push({ audio_id: d.audio_id, title: d.title, category: d.category, file, storedAt: Date.now() });
    S.queue.push({ type: "audio_stored", audio_id: d.audio_id });
    say(`${d.category} item stored: “${d.title}”`);
    fetched = true;
  }
  if (fetched) syncSoon(); // report Delivered / on-device right away
}

/** What the family deleted, or removed from this box, goes from the box too
 * (not the item playing right now: the next sync takes it). */
// deno-lint-ignore no-explicit-any
async function applyKeep(keep: any) {
  if (!keep) return; // an older server: nothing is deleted
  const messages = new Set<string>(keep.messages ?? []), audio = new Set<string>(keep.audio ?? []);
  const playing = (kind: string, id: string) => player?.kind === kind && player.id === id;
  for (const m of [...S.messages]) {
    if (messages.has(m.id) || playing("message", m.id)) continue;
    await removeFile(m.file);
    S.messages = S.messages.filter((x) => x !== m);
    say(`message deleted by the family: “${m.title}”`);
  }
  for (const a of [...S.library]) {
    if (audio.has(a.audio_id) || playing("audio", a.audio_id)) continue;
    await removeFile(a.file);
    S.library = S.library.filter((x) => x !== a);
    say(`${a.category} item removed from the box: “${a.title}”`);
  }
}

const noRoom = new Set<string>(); // already reported (log once)
/** Room for this download? What can't fit is skipped, not downloaded only to fail. */
async function fits(item: { id?: string; audio_id?: string; title: string; size_bytes?: number | null }, message: boolean) {
  const free = STORAGE_TOTAL - await storageUsed();
  const id = (item.id ?? item.audio_id)!;
  if (free >= (item.size_bytes ?? 0) + (message ? MIN_FREE : MESSAGE_RESERVE)) { noRoom.delete(id); return true; }
  if (!noRoom.has(id)) {
    noRoom.add(id);
    say(`no room for “${item.title}” (${item.size_bytes ? `${Math.ceil(item.size_bytes / 1024)} KB, ` : ""}${Math.floor(free / 1024)} KB free${message ? "" : ", 512 KB are kept for family messages"}): it comes down once space is freed`);
  }
  return false;
}

async function download(url: string, name: string): Promise<string | null> {
  try {
    // Storage is behind the same gateway as device-sync: the signed URL's path
    // on the address the box already reaches the server at.
    const u = new URL(url), api = new URL(S.cloud!.apiUrl);
    const res = await fetch(api.origin + u.pathname + u.search);
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const ext = new URL(url).pathname.split(".").pop()?.toLowerCase() ?? "bin";
    const file = `${name}.${ext}`;
    await Deno.writeFile(`${DATA_DIR}/audio/${file}`, new Uint8Array(await res.arrayBuffer()));
    return file;
  } catch (e) {
    say(`download failed (${name}): ${e}`);
    return null;
  }
}

async function storageUsed() {
  let n = 0;
  for await (const f of Deno.readDir(`${DATA_DIR}/audio`)) n += (await Deno.stat(`${DATA_DIR}/audio/${f.name}`)).size;
  return n;
}

async function removeFile(file: string | null) { if (file) await Deno.remove(`${DATA_DIR}/audio/${file}`).catch(() => {}); }

// --------------------------------------------------------------- playback --
function play(kind: "message" | "audio", id: string) {
  const item = kind === "message" ? S.messages.find((m) => m.id === id) : S.library.find((a) => a.audio_id === id);
  if (!item) return false;
  const ms = kind === "message" ? (item as BoxMessage).duration_ms : 5000;
  const len = Math.max(200, ms / PLAYBACK_SPEED);
  player = { kind, id, title: item.title, endsAt: Date.now() + len, remaining: len, paused: false };
  say(`playing ${kind === "message" ? "message" : "library item"} “${item.title}”`);
  return true;
}

function startMessages(unplayedOnly: boolean) {
  const list = S.messages.filter((m) => !unplayedOnly || !m.played)
    .sort((a, b) => unplayedOnly ? a.deliveredAt - b.deliveredAt : b.deliveredAt - a.deliveredAt);
  if (!list.length) return false;
  playlist = list.slice(1).map((m) => m.id);
  return play("message", list[0].id);
}

function stop() { player = null; playlist = []; }

async function finished() {
  const p = player!;
  player = null;
  if (p.kind === "message") {
    const m = S.messages.find((x) => x.id === p.id);
    if (m && !m.played) {
      m.played = true; m.playedAt = Date.now();
      S.queue.push({ type: "message_played", message_id: m.id, at: new Date(m.playedAt).toISOString() });
      say(`message played: “${m.title}” (expires in ${Math.round(LIFETIME_MS / 1000)} s unless a card plays it)`);
      syncSoon();
    }
    const next = playlist.shift();
    if (next) play("message", next);
  }
  await save();
}

function pressPlay() {
  if (inPairing() && !pairingConfirmed) { pairingConfirmed = true; say("pairing confirmed on the box"); return "pairing confirmed"; }
  if (player) { player.paused = !player.paused; if (player.paused) player.remaining = player.endsAt - Date.now(); else player.endsAt = Date.now() + player.remaining; return player.paused ? "paused" : "resumed"; }
  if (startMessages(true)) return "playing unplayed messages";
  if (startMessages(false)) return "playing all messages";
  say("nothing to play (neutral sound)");
  return "nothing to play";
}

function startPairing() { stop(); pairingUntil = Date.now() + PAIRING_MS; pairingConfirmed = false; say("pairing mode for 5 minutes: press a button to confirm"); }

const cardPlays = (m: BoxMessage) => m.nfc_card_id !== null || S.cards.some((c) => c.content_kind === "message" && c.content_ref === m.id);

// ------------------------------------------------------------- tick (1 Hz) --
setInterval(async () => {
  if (player && !player.paused && Date.now() >= player.endsAt) await finished();
  // §4: voice messages expire 24 h after they're first played
  if (player?.kind === "message") return; // the playlist points at them
  const now = Date.now();
  for (const m of [...S.messages]) {
    if (!m.played || m.playedAt === null || now - m.playedAt < LIFETIME_MS || cardPlays(m)) continue;
    await removeFile(m.file);
    S.messages = S.messages.filter((x) => x !== m);
    say(`message expired and deleted: “${m.title}”`);
    await save();
  }
}, 200);
setInterval(sync, SYNC_SECONDS * 1000);
if (S.cloud) syncSoon();

// ----------------------------------------------------- BLE setup over HTTP --
async function provision(req: { ssid?: string; password?: string; api_url?: string; serial?: string; secret?: string }) {
  const wait = (ms: number) => new Promise((r) => setTimeout(r, ms));
  provStatus = PROV.receiving; await wait(300);
  provStatus = PROV.joining; await wait(600);
  // Same rule as the app's simulated Bluetooth: WPA2 needs 8+ characters.
  if (!req.ssid || (req.password ?? "").length < 8) { provStatus = PROV.badPassword; say(`couldn't join Wi-Fi “${req.ssid}”`); return; }
  S.wifi = req.ssid;
  if (req.api_url && req.secret) {
    if (req.serial && req.serial !== SERIAL) { provStatus = PROV.rejected; return; }
    S.cloud = { apiUrl: rewrite(req.api_url), secret: req.secret, fromApp: req.api_url };
    say(`server address from the app: ${req.api_url}`);
    provStatus = PROV.firstSync;
    await sync();
    if (!lastSync?.ok) { provStatus = lastSync?.error?.includes("invalid_device_credentials") ? PROV.rejected : PROV.noInternet; return; }
    provStatus = PROV.downloading; await wait(300);
  }
  await save();
  provStatus = PROV.ready;
  pairingUntil = 0;
  say(`ready on “${req.ssid}”${S.cloud ? `, syncing every ${SYNC_SECONDS} s` : " (no cloud link)"}`);
}

// ------------------------------------------------------------------ HTTP --
const cors = { "access-control-allow-origin": "*", "access-control-allow-headers": "content-type", "access-control-allow-methods": "GET, POST, OPTIONS" };
const json = (body: unknown, status = 200) => Response.json(body, { status, headers: cors });

function snapshot() {
  return {
    serial: SERIAL, fw: FW, wifi: S.wifi, cloud: S.cloud ? { api_url: S.cloud.apiUrl, from_app: S.cloud.fromApp ?? null } : null,
    pairing: { active: inPairing(), confirmed: pairingConfirmed, seconds_left: Math.max(0, Math.round((pairingUntil - Date.now()) / 1000)) },
    provision_status: provStatus, last_sync: lastSync, queued_events: S.queue.length,
    player: player ? { kind: player.kind, id: player.id, title: player.title, paused: player.paused } : null,
    leds: { status: inPairing() ? "blinking" : "on", play: player ? (player.paused ? "blinking" : "on") : "off", message: S.messages.some((m) => !m.played) ? "blinking" : "off" },
    messages: S.messages.map((m) => ({ ...m, expires_in_s: m.played && !cardPlays(m) ? Math.max(0, Math.round((m.playedAt! + LIFETIME_MS - Date.now()) / 1000)) : null })),
    library: S.library, settings: S.settings, dial: S.dial, routines: S.routines, cards: S.cards,
    config: { sync_interval_s: SYNC_SECONDS, message_lifetime_s: LIFETIME_MS / 1000, playback_speed: PLAYBACK_SPEED, cloud_url: CLOUD_URL },
    log,
  };
}

Deno.serve({ port: PORT, hostname: "0.0.0.0" }, async (req) => {
  const { pathname } = new URL(req.url);
  const route = `${req.method} ${pathname}`;
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  switch (route) {
    case "GET /": return new Response(PAGE, { headers: { "content-type": "text/html; charset=utf-8" } });
    case "GET /state": return json(snapshot());
    // Physical buttons
    case "POST /buttons/play": return json({ ok: true, result: pressPlay() });
    case "POST /buttons/stop":
      if (inPairing() && !pairingConfirmed) return json({ ok: true, result: pressPlay() }); // any button confirms
      stop(); return json({ ok: true });
    case "POST /buttons/stop-hold":
    case "POST /buttons/pair-combo": startPairing(); return json({ ok: true });
    case "POST /sync": await sync(); return json({ ok: lastSync?.ok ?? false, last_sync: lastSync });
    case "POST /reset": {
      stop();
      for (const m of S.messages) await removeFile(m.file);
      for (const a of S.library) await removeFile(a.file);
      S = fresh(); provStatus = PROV.none; pairingUntil = 0; lastSync = null; log.length = 0;
      await save(); say("factory reset");
      return json({ ok: true });
    }
    // Bluetooth stand-in (docs/BOX_API.md §2)
    case "GET /ble/advert":
      return inPairing() ? json({ name: `Music Box ${SERIAL}`, serial: SERIAL, claimed: S.cloud !== null, rssi: -50 }) : json({ error: "not_advertising" }, 404);
    case "GET /ble/confirm": return json({ confirmed: inPairing() && pairingConfirmed });
    case "GET /ble/identity":
      return inPairing() && pairingConfirmed ? json({ serial: SERIAL, claim_code: CLAIM_CODE, fw: FW }) : json({ error: "press a button on the box to confirm" }, 403);
    case "GET /ble/wifi_scan":
      return json([{ ssid: "Casa_Maria", rssi: -48, secure: true }, { ssid: "Casa_Maria_5G", rssi: -63, secure: true }, { ssid: "Vecinos_2G", rssi: -82, secure: true }]);
    case "POST /ble/provision": {
      if (!inPairing() || !pairingConfirmed) return json({ error: "not paired" }, 403);
      provision(await req.json()); // reports progress through /ble/status
      return json({ ok: true });
    }
    case "GET /ble/status": return json({ code: provStatus });
  }
  const m = pathname.match(/^\/play\/(message|audio)\/([\w-]+)$/);
  if (req.method === "POST" && m) return play(m[1] as "message" | "audio", m[2]) ? json({ ok: true }) : json({ error: "not on the box" }, 404);
  return json({ error: "not found" }, 404);
});

say(`virtual box ${SERIAL} on :${PORT} · cloud ${CLOUD_URL} · message lifetime ${LIFETIME_MS / 1000} s`);

const PAGE = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Virtual Music Box</title><style>
body{margin:0;font:15px system-ui,sans-serif;background:#f6f1ea;color:#2b2420}main{max-width:720px;margin:auto;padding:16px}
h1{font-family:Georgia,serif;margin:4px 0}h2{font-size:12px;text-transform:uppercase;letter-spacing:.07em;color:#7a6f66;margin:20px 0 8px}
.card{background:#fff;border-radius:14px;padding:12px 14px;box-shadow:0 1px 2px #0001}
button{min-height:44px;border:0;border-radius:12px;padding:0 16px;font:600 15px system-ui;background:#efe6dc;cursor:pointer;margin:2px}
button.p{background:#b4532a;color:#fff}.muted{color:#7a6f66;font-size:13px}table{width:100%;border-collapse:collapse}
td{padding:6px 4px;border-bottom:1px solid #eee5db;vertical-align:top}.led{display:inline-block;width:12px;height:12px;border-radius:50%;background:#ddd;margin:0 4px 0 10px}
.on{background:#e53935}.blinking{background:#e53935;animation:b 1s infinite}@keyframes b{50%{opacity:.2}}pre{white-space:pre-wrap;margin:0;font-size:12px}
</style></head><body><main>
<h1>Virtual Music Box <span id="serial"></span></h1><div class="muted" id="sub"></div>
<h2>Buttons</h2><div class="card">
<button class="p" onclick="post('/buttons/play')">▶ Play</button><button onclick="post('/buttons/stop')">■ Stop</button>
<button onclick="post('/buttons/stop-hold')">Hold Stop 3 s (pairing)</button><button onclick="post('/sync')">Sync now</button>
<button onclick="confirm('Factory reset?')&&post('/reset')">Factory reset</button>
<div style="margin-top:8px">LEDs: status<span class="led" id="ls"></span> playing<span class="led" id="lp"></span> message<span class="led" id="lm"></span></div>
<div id="now" style="margin-top:8px"></div></div>
<h2>Family messages on the box</h2><div class="card"><table id="msgs"></table></div>
<h2>Library on the box</h2><div class="card"><table id="lib"></table></div>
<h2>Log</h2><div class="card"><pre id="log"></pre></div>
</main><script>
const $=id=>document.getElementById(id);
const post=p=>fetch(p,{method:'POST'}).then(r=>r.json()).then(refresh);
const row=(cells)=>'<tr>'+cells.map(c=>'<td>'+c+'</td>').join('')+'</tr>';
const esc=s=>String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
function refresh(){fetch('/state').then(r=>r.json()).then(s=>{
 $('serial').textContent=s.serial;
 $('sub').textContent=(s.cloud?'Linked · ':'Not linked · ')+(s.wifi?'Wi-Fi '+s.wifi:'no Wi-Fi')+' · last sync '+(s.last_sync?(s.last_sync.ok?'ok':'FAILED: '+s.last_sync.error)+' '+Math.round((Date.now()-s.last_sync.at)/1000)+' s ago':'never')+' · '+s.queued_events+' events queued'+(s.pairing.active?' · PAIRING ('+(s.pairing.confirmed?'confirmed':'press Play')+')':'');
 $('ls').className='led '+s.leds.status;$('lp').className='led '+s.leds.play;$('lm').className='led '+s.leds.message;
 $('now').textContent=s.player?(s.player.paused?'Paused: ':'Playing: ')+s.player.title:'Nothing playing';
 $('msgs').innerHTML=s.messages.map(m=>row([esc(m.title)+'<div class=muted>from '+esc(m.sender_name||'family')+' · '+(m.duration_ms/1000).toFixed(1)+' s</div>',
   m.played?'Played'+(m.expires_in_s!==null?'<div class=muted>expires in '+m.expires_in_s+' s</div>':'<div class=muted>kept (card)</div>'):'Delivered',
   '<button onclick="post(\\'/play/message/'+m.id+'\\')">Play</button>'])).join('')||'<tr><td class=muted>None</td></tr>';
 $('lib').innerHTML=s.library.map(a=>row([esc(a.title),a.category,'<button onclick="post(\\'/play/audio/'+a.audio_id+'\\')">Play</button>'])).join('')||'<tr><td class=muted>None</td></tr>';
 $('log').textContent=s.log.map(l=>new Date(l.at).toLocaleTimeString()+'  '+l.text).join('\\n');
})}
setInterval(refresh,1000);refresh();
</script></body></html>`;
