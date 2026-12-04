// Shared helpers for the QA suites (sandbox/qa). See sandbox/qa/README.md.
//
// The suites play the app's part with the same Supabase calls as
// lib/data/backend/supabase_backend.dart, the box's part either as raw HTTP
// (contract.ts) or through a running box (boxes.ts), and reach into the
// database container with psql for test-only shortcuts (registering test
// serials, ageing a message, reading rows the app can't see).
import { createClient, SupabaseClient } from "npm:@supabase/supabase-js@2";

export const ROOT = new URL("../..", import.meta.url).pathname.replace(/\/$/, "");
export const STATE = Deno.env.get("QA_STATE") ?? `${ROOT}/sandbox/qa/.state`;
export const API = Deno.env.get("SUPABASE_URL") ?? "http://127.0.0.1:56321";
export const KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH";
export const DB = Deno.env.get("DB_CONTAINER") ?? "supabase_db_music-box-qa";
export const SYNC = `${API}/functions/v1/device-sync`;
/** The firmware simulator built by run.sh (the ESP32's box logic on this laptop). */
export const SIM = Deno.env.get("BOX_SIM") ?? `${STATE}/box-sim`;
export const DENO_BOX = `${ROOT}/sandbox/box/main.ts`;

// ------------------------------------------------------------------ report --
type Result = { suite: string; name: string; ok: boolean; detail?: string };
export const results: Result[] = [];
let suite = "";
export function section(name: string) {
  suite = name;
  console.log(`\n## ${name}`);
}
export async function check(name: string, fn: () => Promise<string | void>) {
  try {
    const detail = await fn();
    results.push({ suite, name, ok: true, detail: detail ?? undefined });
    console.log(`  ✓ ${name}${detail ? `  — ${detail}` : ""}`);
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    results.push({ suite, name, ok: false, detail: msg });
    console.log(`  ✗ ${name}\n      ${msg.replaceAll("\n", "\n      ")}`);
  }
}
/** Prints the totals and returns the number of failed checks (the exit code). */
export function summary() {
  const failed = results.filter((r) => !r.ok);
  console.log(`\n${results.length - failed.length}/${results.length} checks passed`);
  for (const f of failed) console.log(`  ✗ ${f.suite} · ${f.name}`);
  return failed.length;
}
export function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}
export const eq = (a: unknown, b: unknown, what: string) => {
  if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${what}: expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`);
};

// ------------------------------------------------------------------- utils --
export const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
export async function until<T>(what: string, seconds: number, probe: () => Promise<T | null | undefined | false>): Promise<T> {
  const end = Date.now() + seconds * 1000;
  let last: unknown;
  while (Date.now() < end) {
    try {
      const v = await probe();
      if (v) return v;
    } catch (e) {
      last = e;
    }
    await sleep(400);
  }
  throw new Error(`timed out after ${seconds} s: ${what}${last ? ` (last error: ${last})` : ""}`);
}
export async function sql(query: string): Promise<string> {
  const out = await new Deno.Command("docker", {
    args: ["exec", DB, "psql", "-U", "postgres", "-v", "ON_ERROR_STOP=1", "-tAc", query],
    stdout: "piped",
    stderr: "piped",
  }).output();
  if (!out.success) throw new Error(`psql: ${new TextDecoder().decode(out.stderr)}`);
  return new TextDecoder().decode(out.stdout).trim();
}

// ------------------------------------------------------------ test boxes --
/** Test serials use the claim code CLAIM-<suffix>: MB-QA01 → CLAIM-QA01. */
export const codeFor = (serial: string) => serial.replace("MB-", "CLAIM-");
/** Registers a test serial (as the factory would) and frees it from any family. */
export async function freshSerial(serial: string) {
  await sql(
    `insert into public.device_registry (serial, claim_code_hash) values ('${serial}', public.hash_secret('${codeFor(serial)}'))
       on conflict (serial) do update set claim_code_hash = excluded.claim_code_hash;
     delete from public.devices where serial = '${serial}';`,
  );
}

// -------------------------------------------------------------- app side --
export const client = () => createClient(API, KEY, { auth: { persistSession: false, autoRefreshToken: false } });
export function must<T>(r: { data: T; error: unknown }, what: string): T {
  if (r.error) throw new Error(`${what}: ${JSON.stringify(r.error)}`);
  return r.data;
}
export type Family = { app: SupabaseClient; email: string; userId: string; familyId: string; profileId: string };
export const newEmail = (tag: string) => `qa-${tag}-${Date.now()}-${Math.random().toString(36).slice(2, 6)}@example.com`;
export async function newFamily(tag: string, name = "Anna"): Promise<Family> {
  const app = client();
  const email = newEmail(tag);
  const s = must(await app.auth.signUp({ email, password: "qa-password-1", options: { data: { display_name: name } } }), "sign up");
  const fam = must(await app.rpc("create_family", { p_display_name: name, p_relation: "Daughter", p_profile_name: "Maria" }), "create_family") as {
    family_id: string;
    profile_id: string;
  };
  return { app, email, userId: s.user!.id, familyId: fam.family_id, profileId: fam.profile_id };
}
export async function claim(f: Family, serial: string, code = codeFor(serial)) {
  return must(
    await f.app.rpc("claim_device", { p_family: f.familyId, p_serial: serial, p_claim_code: code, p_profile: f.profileId, p_name: "Maria's Music Box" }),
    "claim_device",
  ) as { device_id: string; device_secret: string; relinked: boolean };
}
export function audioBytes(n = 4096) {
  return new Uint8Array(n).map((_, i) => i % 251);
}
export async function sendMessage(f: Family, deviceId: string, title: string, extra: Record<string, unknown> = {}, bytes = audioBytes()) {
  const path = `${f.familyId}/messages/${Date.now()}-${Math.random().toString(36).slice(2, 6)}.m4a`;
  must(await f.app.storage.from("audio").upload(path, bytes, { contentType: "audio/mp4" }), "upload message");
  const row = must(
    await f.app.from("messages").insert({ family_id: f.familyId, device_id: deviceId, title, duration_ms: 3000, audio_path: path, ...extra }).select().single(),
    "insert message",
  ) as { id: string; status: string };
  return { ...row, path };
}
export async function addSong(f: Family, title: string, opts: { category?: string; ext?: string; type?: string; bytes?: Uint8Array } = {}) {
  const { category = "music", ext = "mp3", type = "audio/mpeg", bytes = audioBytes() } = opts;
  const path = `${f.familyId}/library/${crypto.randomUUID()}.${ext}`;
  must(await f.app.storage.from("audio").upload(path, bytes, { contentType: type }), "upload song");
  const row = must(
    await f.app.from("audio_items").insert({ family_id: f.familyId, title, category, duration_ms: 120000, audio_path: path }).select().single(),
    "insert song",
  ) as { id: string };
  return { ...row, path };
}
/** "Send to the box" in the library. */
export async function sendToBox(f: Family, deviceId: string, audioId: string) {
  must(await f.app.from("device_audio").upsert({ device_id: deviceId, audio_id: audioId }), "send to box");
}
export async function messageStatus(f: Family, id: string) {
  return (await f.app.from("messages").select("status, delivered_at, played_at").eq("id", id).maybeSingle()).data as
    | { status: string; delivered_at: string | null; played_at: string | null }
    | null;
}
export async function onDevice(f: Family, deviceId: string, audioId: string) {
  return (await f.app.from("device_audio").select("state, progress").eq("device_id", deviceId).eq("audio_id", audioId).maybeSingle()).data as
    | { state: string; progress: number }
    | null;
}

// ---------------------------------------------------------- the box, raw --
export async function deviceSync(serial: string, secret: string, events: unknown[] = []) {
  const res = await fetch(SYNC, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ serial, secret, events }) });
  const text = await res.text();
  // deno-lint-ignore no-explicit-any
  let body: any = text;
  try {
    body = JSON.parse(text);
  } catch { /* not JSON */ }
  return { status: res.status, body };
}

// ------------------------------------------------ a running box (its HTTP) --
export type BoxKind = "deno" | "firmware";
export class Box {
  constructor(public url: string, public kind: BoxKind) {}
  // deno-lint-ignore no-explicit-any
  async req(path: string, method = "GET", body?: unknown): Promise<any> {
    const res = await fetch(`${this.url}${path}`, {
      method,
      body: body === undefined ? undefined : JSON.stringify(body),
      headers: body === undefined ? {} : { "content-type": "application/json" },
    });
    const t = await res.text();
    try {
      return { status: res.status, ...JSON.parse(t) };
    } catch {
      return { status: res.status, text: t };
    }
  }
  state() {
    return this.req("/state");
  }
  /** The physical pairing gesture: BT1 + BT3 held 3 s on the ESP32, Stop held 3 s on the Deno box. */
  pairMode() {
    return this.req(this.kind === "firmware" ? "/buttons/pair-combo" : "/buttons/stop-hold", "POST");
  }
  /** Confirms pairing; also plays waiting messages (any button on the ESP32, Play on the Deno box). */
  press() {
    return this.req(this.kind === "firmware" ? "/buttons/mood/2" : "/buttons/play", "POST");
  }
  async status() {
    return (await this.req("/ble/status")).code as number;
  }
  provision(body: Record<string, unknown>) {
    return this.req("/ble/provision", "POST", body);
  }
  /** Waits for a final provisioning status: 5 (ready) or an error (0xE1…). */
  waitFinal(seconds = 40) {
    return until("provision status", seconds, async () => {
      const c = await this.status();
      return c === 5 || c >= 0xe1 ? c : null;
    });
  }
  sync() {
    return this.req("/sync", "POST");
  }
  reset() {
    return this.req("/reset", "POST");
  }
  library = async () => ((await this.state()).library as { audio_id: string }[]).map((a) => a.audio_id);
  messages = async () => ((await this.state()).messages as { id: string }[]).map((m) => m.id);
  /** Full setup as the app does it; returns the claim. */
  async link(f: Family, serial: string, apiUrl = SYNC) {
    await this.pairMode();
    await this.press();
    const id = await this.req("/ble/identity");
    assert(id.status === 200 && id.serial === serial, `identity after confirm: ${JSON.stringify(id)}`);
    const c = await claim(f, id.serial, id.claim_code);
    await this.provision({ ssid: "Casa_Maria", password: "long-enough", api_url: apiUrl, serial, secret: c.device_secret });
    const code = await this.waitFinal();
    assert(code === 5, `provisioning ended with 0x${code.toString(16)}`);
    return c;
  }
}

// --------------------------------------------- boxes started by the suite --
const procs: Deno.ChildProcess[] = [];
export function stopAll() {
  for (const p of procs) {
    try {
      p.kill("SIGKILL");
    } catch { /* already gone */ }
  }
  procs.length = 0;
}
addEventListener("unload", stopAll);
Deno.addSignalListener("SIGINT", () => {
  stopAll();
  Deno.exit(130);
});

/** Starts a box process on 127.0.0.1:port with its own data folder. */
export async function startBox(kind: BoxKind, name: string, port: number, serial: string, env: Record<string, string> = {}, opts: { wipe?: boolean } = {}) {
  const dir = `${STATE}/boxes/${name}`;
  if (opts.wipe ?? true) await Deno.remove(dir, { recursive: true }).catch(() => {});
  await Deno.mkdir(dir, { recursive: true });
  await Deno.mkdir(`${STATE}/logs`, { recursive: true });
  const cmd = kind === "firmware" ? [SIM] : ["deno", "run", "-A", DENO_BOX];
  const all = {
    PORT: String(port),
    HOST: "127.0.0.1",
    DATA_DIR: dir,
    SERIAL: serial,
    CLAIM_CODE: codeFor(serial),
    CLOUD_URL: API,
    SYNC_INTERVAL_SECONDS: "5",
    MESSAGE_LIFETIME_SECONDS: "600",
    AUTO_PLAY: "0",
    ...env,
    LOGFILE: `${STATE}/logs/box-${name}.log`,
  };
  const p = new Deno.Command("sh", { args: ["-c", 'exec "$@" >> "$LOGFILE" 2>&1', "sh", ...cmd], env: all, stdout: "null", stderr: "null" }).spawn();
  procs.push(p);
  const url = `http://127.0.0.1:${port}`;
  await until(`${name} answering on ${url} (log: ${all.LOGFILE})`, 20, () => fetch(`${url}/state`).then((r) => r.ok && r.json()).catch(() => null));
  return { box: new Box(url, kind), proc: p };
}

/** A small HTTP proxy in front of the server, for fault injection. */
export function proxy(port: number, handle: (req: Request, url: URL) => Promise<Response | null> | Response | null) {
  const ac = new AbortController();
  Deno.serve({ port, hostname: "127.0.0.1", signal: ac.signal, onListen: () => {} }, async (req) => {
    const u = new URL(req.url);
    return (await handle(req, u)) ?? await fetch(API + u.pathname + u.search, { method: req.method, headers: req.headers, body: req.body, redirect: "manual" });
  });
  return { url: `http://127.0.0.1:${port}`, close: () => ac.abort() };
}
