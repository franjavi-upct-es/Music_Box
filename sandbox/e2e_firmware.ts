// Music Box sandbox · end-to-end scenario for the ESP32 firmware
//
// Runs the firmware's box logic (sandbox/firmware, build/box-sim) against the
// local Supabase stack, playing the app's part with the same Supabase calls
// as lib/data/backend/supabase_backend.dart, and checks what the ESP32 box
// adds to sandbox/e2e.ts:
//
//   physical pairing (hold BT1 + BT3, press to confirm) → claim → provisioning
//   → the box's clock (RTC) corrected from server_time
//   → a mood with the feeling knob is reported
//   → a reminder routine (a family message) runs at the box's local time
//     and the server records last_run_at
//   → power cut over a routine's time: play_late runs it on restart (the RTC
//     kept the time), skip doesn't
//   → an NFC card plays its library item; an unknown card is registered by
//     the app's "add card" flow
//
//   make -C sandbox/firmware && deno run -A sandbox/e2e_firmware.ts
//
// It starts (and restarts) the simulator itself on BOX_PORT (8082) with
// serial MB-FW01 / CLAIM-FW01, which it adds to public.device_registry, so the
// seed box MB-4F21 and the Docker virtual box are left alone. Takes ~5 min:
// routines run on real minutes.

import { createClient } from "npm:@supabase/supabase-js@2";

const HERE = new URL(".", import.meta.url).pathname;
const SIM = `${HERE}firmware/build/box-sim`;
const PORT = Deno.env.get("BOX_PORT") ?? "8082";
const BOX = `http://127.0.0.1:${PORT}`;
const SERIAL = "MB-FW01", CLAIM = "CLAIM-FW01";
const DATA_DIR = await Deno.makeTempDir({ prefix: "musicbox-fw-" });
const cfg = await supabaseEnv();
const anon = createClient(cfg.API_URL, cfg.ANON_KEY, { auth: { persistSession: false } });

let step = 0;
const ok = (what: string) => console.log(`  ✓ ${String(++step).padStart(2)} ${what}`);
function fail(what: string): never {
  console.error(`  ✗ ${what}`);
  stopBox();
  console.error(`    simulator data and log: ${DATA_DIR}`);
  Deno.exit(1);
}
// deno-lint-ignore no-explicit-any
const box = async (path: string, method = "GET", body?: unknown): Promise<any> => {
  const res = await fetch(`${BOX}${path}`, { method, body: body ? JSON.stringify(body) : undefined });
  return res.json();
};
async function until<T>(what: string, seconds: number, probe: () => Promise<T | null | undefined | false>): Promise<T> {
  const end = Date.now() + seconds * 1000;
  while (Date.now() < end) {
    const v = await probe();
    if (v) return v;
    await new Promise((r) => setTimeout(r, 500));
  }
  fail(`${what} (waited ${seconds} s)`);
}
const must = <T>(r: { data: T; error: unknown }, what: string): T => {
  if (r.error) fail(`${what}: ${JSON.stringify(r.error)}`);
  return r.data;
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

// ------------------------------------------------------- the simulated box --
let proc: Deno.ChildProcess | null = null;
async function startBox() {
  proc = new Deno.Command("sh", {
    args: ["-c", 'exec "$0" >> "$1" 2>&1', SIM, `${DATA_DIR}/box-sim.log`],
    env: {
      PORT, HOST: "127.0.0.1", DATA_DIR, SERIAL, CLAIM_CODE: CLAIM, CLOUD_URL: cfg.API_URL,
      SYNC_INTERVAL_SECONDS: "10", MESSAGE_LIFETIME_SECONDS: "600", BOX_TZ: "CET-1CEST,M3.5.0,M10.5.0/3",
    },
    stdout: "null", stderr: "null",
  }).spawn();
  await until("simulator answering", 10, () => box("/state").catch(() => null));
}
function stopBox() {
  try { proc?.kill("SIGKILL"); } catch { /* already gone */ }
  proc = null;
}
// A routine time: the next whole minute of the box's local clock, with at least 20 s to spare.
async function nextMinute(): Promise<{ minute: number; weekday: number; waitS: number }> {
  const c = (await box("/state")).clock;
  const secs = c.utc % 60;
  const ahead = secs > 40 ? 2 : 1;
  const minute = (c.local_minute + ahead) % 1440;
  const weekday = minute < c.local_minute ? c.weekday % 7 + 1 : c.weekday; // past midnight: tomorrow
  return { minute, weekday, waitS: ahead * 60 - secs };
}

try { await Deno.stat(SIM); } catch { fail(`build the simulator first: make -C sandbox/firmware (${SIM})`); }
console.log(`Music Box ESP32 firmware · simulator ${BOX} · Supabase ${cfg.API_URL}\n`);

// ------------------------------------------------------------- fresh start --
await sql(`insert into public.device_registry (serial, claim_code_hash) values ('${SERIAL}', public.hash_secret('${CLAIM}')) on conflict (serial) do nothing`);
await sql(`delete from public.devices where serial = '${SERIAL}'`);
await startBox();
ok(`firmware simulator ${SERIAL} started (data in ${DATA_DIR})`);

const email = `fw-${Date.now()}@example.com`;
must(await anon.auth.signUp({ email, password: "sandbox-password-1" }), "sign up");
const fam = must(await anon.rpc("create_family", { p_display_name: "Anna", p_relation: "Daughter", p_profile_name: "Maria" }), "create_family") as { family_id: string; profile_id: string };

// ----------------------------------------------- pairing with the buttons --
await box("/buttons/pair-combo", "POST"); // hold BT1 + BT3 for 3 s
const advert = await box("/ble/advert");
if (advert.error || advert.claimed) fail(`box not advertising: ${JSON.stringify(advert)}`);
if ((await fetch(`${BOX}/ble/identity`)).status !== 403) fail("identity readable before the confirming press");
await box("/buttons/mood/2", "POST"); // any button confirms
const identity = await box("/ble/identity");
if ((await box("/state")).mood_recording) fail("the confirming press started a mood");
const claim = must(await anon.rpc("claim_device", { p_family: fam.family_id, p_serial: identity.serial, p_claim_code: identity.claim_code, p_profile: fam.profile_id, p_name: "Maria's Music Box" }), "claim_device") as { device_id: string; device_secret: string };
await box("/ble/provision", "POST", {
  ssid: "Casa_Maria", password: "long-enough",
  api_url: `${cfg.API_URL}/functions/v1/device-sync`, serial: identity.serial, secret: claim.device_secret,
});
await until("provisioning finished (status 5)", 30, async () => {
  const c = (await box("/ble/status")).code;
  if (c >= 0xe1) fail(`provisioning failed with 0x${c.toString(16)}`);
  return c === 5;
});
ok("paired with BT1 + BT3, confirmed with a press, claimed and provisioned (status 5)");

// Routines must not fall in quiet hours whenever this runs.
must(await anon.from("box_settings").update({ quiet_hours: false, max_volume: 60 }).eq("device_id", claim.device_id), "settings");

// ------------------------------------------------------------------ clock --
await box("/rtc", "POST", { shift_s: -3600 });
const wrong = (await box("/state")).clock.utc;
if (Math.abs(wrong - Date.now() / 1000) < 3500) fail("RTC shift didn't apply");
await box("/sync", "POST");
const st = await box("/state");
if (Math.abs(st.clock.utc - Date.now() / 1000) > 3) fail(`clock not corrected: ${st.clock.iso}`);
if (st.settings.max_volume !== 60 || st.settings.quiet_hours) fail(`settings not applied: ${JSON.stringify(st.settings)}`);
ok(`RTC an hour slow → corrected from server_time (box local time ${st.clock.local_time}, ${st.clock.tz})`);

// ------------------------------------------------------------------ moods --
await until("pairing mode over", 10, async () => !(await box("/state")).pairing.active); // presses while pairing aren't moods
await box("/feeling", "POST", { value: 85 });
await box("/buttons/mood/3", "POST"); // BT3: happy
await box("/buttons/mood/3", "POST"); // again: send now
await until("mood reported", 15, async () => {
  const s = await box("/state");
  return s.mood?.last === "happy" && s.mood.intensity === 85 && !s.queue.some((e: { type: string }) => e.type === "mood") && s.last_sync?.ok;
});
ok("mood “happy”, feeling knob 85 % → sent to the server (accepted; the server doesn't store moods yet)");

// ------------------------------ a message plays the moment it arrives --
const audio = new Uint8Array(4096).map((_, i) => i % 251);
const msgPath = `${fam.family_id}/messages/${Date.now()}.m4a`;
must(await anon.storage.from("audio").upload(msgPath, audio, { contentType: "audio/mp4" }), "upload message audio");
const msg = must(await anon.from("messages").insert({ family_id: fam.family_id, device_id: claim.device_id, title: "Time for your pills", duration_ms: 3000, audio_path: msgPath }).select().single(), "send message") as { id: string };
await until("message delivered", 40, async () =>
  ["delivered", "played"].includes((await anon.from("messages").select("status").eq("id", msg.id).single()).data?.status ?? ""));
await until("message Played on the server, with nobody pressing anything", 20, async () =>
  (await anon.from("messages").select("status").eq("id", msg.id).single()).data?.status === "played");
ok("family message played by itself the moment it reached the box; server shows Played");

// ------------------------------------------------ reminder routine (§4) --
let t = await nextMinute();
const reminder = must(await anon.from("routines").insert({
  family_id: fam.family_id, device_id: claim.device_id, name: "Pills", minute_of_day: t.minute, weekdays: [t.weekday],
  content_kind: "message", content_label: "Time for your pills", duration_min: 5, missed_policy: "skip",
}).select().single(), "save routine") as { id: string };
await box("/sync", "POST");
if (!(await box("/state")).routines.some((r: { id: string }) => r.id === reminder.id)) fail("routine not on the box");
console.log(`    (waiting ${t.waitS} s for ${String(t.minute / 60 | 0).padStart(2, "0")}:${String(t.minute % 60).padStart(2, "0")} on the box)`);
await until("reminder plays the message", t.waitS + 20, async () => {
  const s = await box("/state");
  return s.player?.kind === "message" && s.player.id === msg.id && s.player.routine_id === reminder.id;
});
await until("server records the routine run", 30, async () =>
  (await anon.from("routines").select("last_run_at").eq("id", reminder.id).single()).data?.last_run_at);
ok("reminder routine ran at its minute on the box clock: played the family message again; server has last_run_at");

// ------------------------------------------- power cut over routine time --
const memPath = `${fam.family_id}/library/${crypto.randomUUID()}.mp3`;
must(await anon.storage.from("audio").upload(memPath, audio, { contentType: "audio/mpeg" }), "upload song");
const song = must(await anon.from("audio_items").insert({ family_id: fam.family_id, title: "Blue Moon", artist: "The Marcels", year: 1961, category: "music", duration_ms: 150000, audio_path: memPath }).select().single(), "save song") as { id: string };
must(await anon.from("device_audio").upsert({ device_id: claim.device_id, audio_id: song.id }, { ignoreDuplicates: true }), "send song to box");
const calmPath = `${fam.family_id}/library/${crypto.randomUUID()}.mp3`;
must(await anon.storage.from("audio").upload(calmPath, audio, { contentType: "audio/mpeg" }), "upload calm song");
const calm = must(await anon.from("audio_items").insert({ family_id: fam.family_id, title: "Lullaby", category: "wellbeing", duration_ms: 120000, audio_path: calmPath }).select().single(), "save calm song") as { id: string };
must(await anon.from("device_audio").upsert({ device_id: claim.device_id, audio_id: calm.id }, { ignoreDuplicates: true }), "send calm song to box");
for (const id of [song.id, calm.id])
  await until("songs on the box", 40, async () =>
    (await anon.from("device_audio").select("state").eq("device_id", claim.device_id).eq("audio_id", id).single()).data?.state === "on_device");

t = await nextMinute();
const row = (name: string, policy: string) => ({
  family_id: fam.family_id, device_id: claim.device_id, name, minute_of_day: t.minute, weekdays: [t.weekday],
  content_kind: "category", content_label: "Music", duration_min: 10, missed_policy: policy,
});
const late = must(await anon.from("routines").insert(row("Music (play late)", "play_late")).select().single(), "late routine") as { id: string };
const skip = must(await anon.from("routines").insert(row("Music (skip)", "skip")).select().single(), "skip routine") as { id: string };
await box("/sync", "POST");
await sleep(2500); // the box saves its state every 2 s
stopBox();
// Back on 10 s after the routines' minute has ended: they are "missed".
console.log(`    (box unplugged; waiting ${t.waitS + 70} s, until 10 s after the routines' minute)`);
await sleep((t.waitS + 70) * 1000);
await startBox();
const played = await until("late routine plays after the power cut", 30, async () => {
  const s = await box("/state");
  return s.player?.kind === "audio" && s.player.routine_id === late.id ? s : null;
});
if (!played.clock.known) fail("clock unknown after restart");
await until("server records the late run", 30, async () =>
  (await anon.from("routines").select("last_run_at").eq("id", late.id).single()).data?.last_run_at);
const skipped = (await anon.from("routines").select("last_run_at").eq("id", skip.id).single()).data?.last_run_at;
if (skipped) fail("the skip routine ran after the power cut");
ok("power cut over the routine time: on restart the RTC had the time, play_late played “Blue Moon”, skip didn't");

// ------------------------ a press stops the music; resume or change mood --
let s = await box("/state");
if (s.player?.paused) fail("music not playing before the press");
await box("/buttons/mood/2", "POST"); // BT2, neutral
s = await box("/state");
if (!s.player?.paused || s.stopped_by?.mood !== "neutral") fail(`BT2 didn't stop the music: ${JSON.stringify({ player: s.player, stopped_by: s.stopped_by })}`);
await box("/buttons/mood/2", "POST"); // the same button: resume
s = await box("/state");
if (s.player?.paused || s.player?.title !== "Blue Moon" || s.stopped_by) fail(`BT2 again didn't resume: ${JSON.stringify(s.player)}`);
await box("/buttons/mood/2", "POST"); // stop again...
await box("/buttons/mood/1", "POST"); // ...BT1, sad: its playlist (Well-being)
s = await box("/state");
if (s.player?.paused || s.player?.title !== "Lullaby" || s.mood_playlist !== "sad") fail(`BT1 didn't change to the sad playlist: ${JSON.stringify({ player: s.player, mood_playlist: s.mood_playlist })}`);
await until("the four presses reported as moods", 20, async () => {
  const q = await box("/state");
  return q.mood?.last === "sad" && !q.mood_recording && !q.queue.some((e: { type: string }) => e.type === "mood") && q.last_sync?.ok;
});
ok("a press stopped the music (BT2), the same button resumed it, BT1 changed to the sad playlist (“Lullaby”); every press sent as a mood");
await box("/buttons/stop", "POST");

// ---------------------------------------------------------------- NFC cards --
must(await anon.from("nfc_cards").insert({ family_id: fam.family_id, device_id: claim.device_id, uid: "04:A3:5B:1C", name: "Blue card", mode: "direct", content_label: "Blue Moon" }), "add card");
await box("/sync", "POST");
await box("/nfc/tap", "POST", { uid: "04:A3:5B:1C" }); // the disk is put on the box
await until("disk plays its song and the motor spins", 5, async () => {
  const s = await box("/state");
  return s.player?.kind === "audio" && s.player.id === song.id && s.card_playing && s.motor && s.host.motor;
});
let d = await box("/nfc/lift", "POST");
if (!d.player?.paused || d.motor || d.host.motor) fail(`lifting the disk didn't pause it and stop the motor: ${JSON.stringify({ player: d.player, motor: d.motor })}`);
d = await box("/nfc/tap", "POST", { uid: "04:A3:5B:1C" });
if (d.player?.paused || d.player?.id !== song.id || !d.motor) fail(`putting the disk back didn't resume: ${JSON.stringify({ player: d.player, motor: d.motor })}`);
ok("disk (NFC tag “Blue Moon”) on the box: plays its song and the motor (GPIO25) spins; lifted: pause + motor off; back: carries on");

must(await anon.rpc("start_card_registration", { p_device: claim.device_id }), "start_card_registration");
await box("/sync", "POST");
await box("/nfc/tap", "POST", { uid: "04:11:22:33" });
const card = await until("app sees the new card", 20, async () =>
  (await anon.from("nfc_cards").select("uid, name").eq("device_id", claim.device_id).eq("uid", "04:11:22:33").maybeSingle()).data);
ok(`app's "add card": a new card on the reader was registered as “${card.name}”`);

stopBox();
await Deno.remove(DATA_DIR, { recursive: true });
console.log(`\nAll ${step} steps passed.`);

// ----------------------------------------------------------------- helpers --
async function sql(query: string): Promise<string> {
  const out = await new Deno.Command("docker", {
    args: ["exec", Deno.env.get("DB_CONTAINER") ?? "supabase_db_music-box", "psql", "-U", "postgres", "-tAc", query],
    stdout: "piped", stderr: "piped",
  }).output();
  if (!out.success) fail(`psql: ${new TextDecoder().decode(out.stderr)}`);
  return new TextDecoder().decode(out.stdout).trim().split("\n")[0];
}

async function supabaseEnv() {
  const pick = (k: string) => Deno.env.get(k);
  if (pick("SUPABASE_URL") && pick("SUPABASE_ANON_KEY")) return { API_URL: pick("SUPABASE_URL")!, ANON_KEY: pick("SUPABASE_ANON_KEY")! };
  const out = await new Deno.Command("supabase", { args: ["status", "-o", "env"], stdout: "piped", stderr: "piped" }).output();
  const vars = Object.fromEntries(new TextDecoder().decode(out.stdout).split("\n")
    .map((l) => l.match(/^(\w+)="?(.*?)"?$/)).filter((m) => m).map((m) => [m![1], m![2]]));
  if (!vars.API_URL) fail("local Supabase isn't running: `supabase start` first");
  return { API_URL: vars.API_URL, ANON_KEY: vars.ANON_KEY };
}
