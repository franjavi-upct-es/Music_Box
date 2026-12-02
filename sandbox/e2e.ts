// Music Box sandbox · end-to-end scenario
//
// Plays the app's part (same Supabase calls as lib/data/backend/
// supabase_backend.dart) against the local Supabase stack and the virtual box,
// and checks every hand-off between them:
//
//   pairing → claim → provisioning → first sync → message delivered → played
//   → memory downloaded → message expires on the box and on the server,
//   while the memory stays.
//
//   deno run -A sandbox/e2e.ts      (after `supabase start` and `docker compose up`)
//
// Reads SUPABASE_URL / SUPABASE_ANON_KEY from `supabase status -o env`
// when they aren't set. Test-only shortcuts (cleaning up a previous run,
// fast-forwarding a message's play time, checking rows) go straight to the
// database container with psql: on this project even the service role has no
// direct table rights, like the Edge Function, which only calls functions.

import { createClient } from "npm:@supabase/supabase-js@2";

const BOX = Deno.env.get("BOX_URL") ?? "http://127.0.0.1:8080";
const cfg = await supabaseEnv();
const anon = createClient(cfg.API_URL, cfg.ANON_KEY, { auth: { persistSession: false } });

let step = 0;
const ok = (what: string) => console.log(`  ✓ ${String(++step).padStart(2)} ${what}`);
function fail(what: string): never {
  console.error(`  ✗ ${what}`);
  Deno.exit(1);
}
// deno-lint-ignore no-explicit-any
const box = async (path: string, method = "GET", body?: unknown): Promise<any> => {
  const res = await fetch(`${BOX}${path}`, { method, body: body ? JSON.stringify(body) : undefined, headers: body ? { "content-type": "application/json" } : {} });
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

console.log(`Music Box sandbox · box ${BOX} · Supabase ${cfg.API_URL}\n`);

// ------------------------------------------------------------- fresh start --
const before = await box("/state").catch(() => fail(`virtual box not reachable at ${BOX} (docker compose up?)`));
const serial: string = before.serial;
await sql(`delete from public.devices where serial = '${serial}'`); // a previous run claimed it
await box("/reset", "POST");
ok(`virtual box ${serial} reset; any earlier claim removed on the server`);

// ------------------------------------------------- account + family (app) --
const email = `sandbox-${Date.now()}@example.com`;
must(await anon.auth.signUp({ email, password: "sandbox-password-1" }), "sign up");
const fam = must(await anon.rpc("create_family", { p_display_name: "Anna", p_relation: "Daughter", p_profile_name: "Maria" }), "create_family") as { family_id: string; profile_id: string };
ok(`signed up ${email}, family created`);

// ------------------------------------------------------- pairing (§2, BLE) --
await box("/buttons/stop-hold", "POST");
const advert = await box("/ble/advert");
if (advert.error || advert.claimed) fail(`box not advertising as unclaimed: ${JSON.stringify(advert)}`);
if ((await fetch(`${BOX}/ble/identity`)).status !== 403) fail("identity readable before pressing Play");
await box("/buttons/play", "POST");
const identity = await box("/ble/identity");
ok(`pairing: “${advert.name}” found, identity only after Play (claim code ${identity.claim_code})`);

const claim = must(await anon.rpc("claim_device", { p_family: fam.family_id, p_serial: identity.serial, p_claim_code: identity.claim_code, p_profile: fam.profile_id, p_name: "Maria's Music Box" }), "claim_device") as { device_id: string; device_secret: string };
ok("app claimed the box and received its secret");

const wrong = await box("/ble/provision", "POST", { ssid: "Casa_Maria", password: "short" });
if (!wrong.ok) fail("provision rejected");
await until("wrong Wi-Fi password reported (0xE1)", 10, async () => (await box("/ble/status")).code === 0xe1);
await box("/ble/provision", "POST", {
  ssid: "Casa_Maria", password: "long-enough",
  api_url: `${cfg.API_URL}/functions/v1/device-sync`, serial: identity.serial, secret: claim.device_secret,
});
await until("provisioning finished (status 5)", 30, async () => {
  const c = (await box("/ble/status")).code;
  if (c >= 0xe1) fail(`provisioning failed with 0x${c.toString(16)}: ${JSON.stringify((await box("/state")).last_sync)}`);
  return c === 5;
});
ok("Wi-Fi + cloud credentials sent; wrong password gave 0xE1, then status 5 (ready)");

const dev = must(await anon.from("devices").select("last_seen_at, software_version").eq("id", claim.device_id).single(), "read device") as { last_seen_at: string | null; software_version: string | null };
if (!dev.last_seen_at || Date.now() - Date.parse(dev.last_seen_at) > 60_000) fail(`server didn't see the box: ${JSON.stringify(dev)}`);
const st = await box("/state");
if (!st.settings || st.dial.length !== 4) fail("box didn't receive settings and dial");
ok(`first device-sync: server sees the box online (fw ${dev.software_version}); box got settings and ${st.dial.length} dial positions`);

// --------------------------------------------- voice message (app → box) --
const audio = new Uint8Array(4096).map((_, i) => i % 251);
const msgPath = `${fam.family_id}/messages/${Date.now()}.m4a`;
must(await anon.storage.from("audio").upload(msgPath, audio, { contentType: "audio/mp4" }), "upload message audio");
const msg = must(await anon.from("messages").insert({ family_id: fam.family_id, device_id: claim.device_id, title: "Hi Mum", duration_ms: 3000, audio_path: msgPath }).select().single(), "send message") as { id: string; status: string };
ok(`app sent “Hi Mum” (status ${msg.status})`);

await until("message Delivered on the server", 40, async () =>
  (await anon.from("messages").select("status").eq("id", msg.id).single()).data?.status === "delivered");
const onBox = (await box("/state")).messages.find((m: { id: string }) => m.id === msg.id);
if (!onBox?.file) fail("box has no audio file for the message");
ok(`box downloaded the audio via a signed URL and reported Delivered`);

await box("/buttons/play", "POST"); // unplayed messages first
await until("message Played on the server", 30, async () => {
  const r = (await anon.from("messages").select("status, played_at").eq("id", msg.id).single()).data;
  return r?.status === "played" && r.played_at;
});
ok("Play on the box played it; server shows Played with played_at");

// -------------------------------------------------- memory (library → box) --
const memPath = `${fam.family_id}/library/${crypto.randomUUID()}.m4a`;
must(await anon.storage.from("audio").upload(memPath, audio, { contentType: "audio/mp4" }), "upload memory");
const mem = must(await anon.from("audio_items").insert({ family_id: fam.family_id, title: "The day we met", artist: "Grandad Luis", year: 1962, category: "memories", duration_ms: 240000, audio_path: memPath }).select().single(), "save memory") as { id: string };
must(await anon.from("device_audio").upsert({ device_id: claim.device_id, audio_id: mem.id }, { ignoreDuplicates: true }), "send memory to box");
await until("memory on the box", 40, async () =>
  (await anon.from("device_audio").select("state").eq("device_id", claim.device_id).eq("audio_id", mem.id).single()).data?.state === "on_device");
ok("memory “The day we met” saved to Memories and stored on the box (on_device)");

// ------------------------------------------------ 24 h expiry, both sides --
const lifetime: number = (await box("/state")).config.message_lifetime_s;
if (lifetime > 600) console.log(`    (box message lifetime is ${lifetime} s; set MESSAGE_LIFETIME_SECONDS lower to run this part quickly)`);
await until(`box deleted the played message after ${lifetime} s`, lifetime + 15, async () =>
  !(await box("/state")).messages.some((m: { id: string }) => m.id === msg.id));
ok(`box deleted the message ${lifetime} s after it was played (simulated 24 h)`);

// The server rule is a real 24 h: move the play time back instead of waiting.
await sql(`update public.messages set played_at = now() - interval '25 hours' where id = '${msg.id}'`);
if (await sql(`select count(*) from storage.objects where name = '${msgPath}'`) !== "1") fail("message audio missing before expiry");
const sync = await box("/sync", "POST");
if (!sync.ok) fail(`sync failed: ${JSON.stringify(sync.last_sync)}`);
if (await sql(`select count(*) from public.messages where id = '${msg.id}'`) !== "0") fail("server kept the expired message");
if (await sql(`select count(*) from storage.objects where name = '${msgPath}'`) !== "0") fail("server kept the expired message's audio file");
ok("next device-sync: server deleted the message row and its audio file");

const memLeft = await sql(`select count(*) from public.audio_items where id = '${mem.id}'`);
const memFile = await sql(`select count(*) from storage.objects where name = '${memPath}'`);
const memOnBox = (await box("/state")).library.some((a: { audio_id: string }) => a.audio_id === mem.id);
if (memLeft !== "1" || memFile !== "1" || !memOnBox) fail("the memory was removed too");
ok("the memory is still in the library and on the box");

console.log(`\nAll ${step} steps passed. Box page: ${BOX}  ·  Studio: http://127.0.0.1:54323`);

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
