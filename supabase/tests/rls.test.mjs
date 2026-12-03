// Runs the real migrations on an in-process Postgres (PGlite) with minimal
// stand-ins for Supabase's `auth` and `storage` schemas, then checks the
// security rules by acting as different users and as the box.
//
//   cd supabase/tests && npm install && npm test

import { PGlite } from "@electric-sql/pglite";
import { readFileSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";

const here = dirname(fileURLToPath(import.meta.url));
const migrations = join(here, "..", "migrations");

const SUPABASE_STUBS = `
  create role anon nologin;
  create role authenticated nologin;
  create role service_role nologin bypassrls;
  create schema auth;
  create table auth.users (id uuid primary key, email text, created_at timestamptz default now(),
    raw_user_meta_data jsonb not null default '{}');
  create function auth.uid() returns uuid language sql stable as $$
    select nullif(current_setting('request.jwt.claims', true)::jsonb ->> 'sub', '')::uuid $$;
  grant usage on schema auth to anon, authenticated;
  grant execute on function auth.uid() to anon, authenticated;
  grant select on auth.users to authenticated;
  create schema storage;
  create table storage.buckets (id text primary key, name text, public boolean default false,
    file_size_limit bigint, allowed_mime_types text[]);
  create table storage.objects (
    id uuid primary key default gen_random_uuid(), bucket_id text, name text,
    owner uuid default auth.uid(), created_at timestamptz default now());
  alter table storage.objects enable row level security;
  create function storage.foldername(name text) returns text[] language sql immutable as $$
    select (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1] $$;
  grant usage on schema storage to authenticated;
  grant select, insert, delete on storage.objects to authenticated;
  grant execute on function storage.foldername(text) to authenticated;
`;

const db = new PGlite();
await db.exec(SUPABASE_STUBS);
for (const f of readdirSync(migrations)
  .filter((f) => f.endsWith(".sql"))
  .sort()) {
  await db.exec(readFileSync(join(migrations, f), "utf8"));
}

// ---------------------------------------------------------------- helpers --
const users = {
  anna: "00000000-0000-0000-0000-00000000000a",
  javier: "00000000-0000-0000-0000-00000000000b",
  rosa: "00000000-0000-0000-0000-00000000000c",
  stranger: "00000000-0000-0000-0000-00000000000d",
  neighbour: "00000000-0000-0000-0000-00000000000e", // administrator of another family
};
for (const [name, id] of Object.entries(users)) {
  await db.query("insert into auth.users (id, email) values ($1, $2)", [
    id,
    `${name}@example.com`,
  ]);
}
// Factory registry: one box with its claim code.
await db.query(
  `insert into device_registry (serial, claim_code_hash) values ('MB-4F21', hash_secret('CLAIM-1234'))`,
);

/** Runs `fn` as an authenticated user (or the anon box when user is null). */
async function as(user, fn) {
  await db.exec(user ? "set role authenticated" : "set role anon");
  await db.query(`select set_config('request.jwt.claims', $1, false)`, [
    user ? JSON.stringify({ sub: users[user] }) : "{}",
  ]);
  try {
    return await fn();
  } finally {
    await db.exec("reset role");
    await db.query(`select set_config('request.jwt.claims', '', false)`);
  }
}
/** Runs `fn` as the `device-sync` Edge Function (service role), the only
 * caller of the box API since the security hardening migration. */
async function asBox(fn) {
  await db.exec("set role service_role");
  try {
    return await fn();
  } finally {
    await db.exec("reset role");
  }
}
const one = async (sql, params = []) => (await db.query(sql, params)).rows[0];
const all = async (sql, params = []) => (await db.query(sql, params)).rows;
async function fails(promise, pattern) {
  await assert.rejects(
    promise,
    (e) =>
      (pattern ? pattern.test(e.message) : true) ||
      assert.fail(`unexpected error: ${e.message}`),
  );
}

let passed = 0;
async function test(name, fn) {
  try {
    await fn();
    passed++;
    console.log(`  ✓ ${name}`);
  } catch (e) {
    console.error(`  ✗ ${name}\n    ${e.message}`);
    process.exitCode = 1;
  }
}

// ------------------------------------------------------------------ setup --
const { create_family: fam } = await as("anna", () =>
  one(
    `select create_family('Anna', 'Daughter', 'Maria', 'Español', '{Boleros}') as create_family`,
  ),
);
const familyId = fam.family_id;
const profileId = fam.profile_id;

// Invite Javier (family) and Rosa (caregiver); they accept with their own accounts.
for (const [user, role] of [
  ["javier", "family"],
  ["rosa", "caregiver"],
]) {
  const { token } = await as("anna", () =>
    one(
      `insert into invitations (family_id, email, role) values ($1, $2, $3) returning token`,
      [familyId, `${user}@example.com`, role],
    ),
  );
  await as(user, () => one(`select accept_invitation($1, $2)`, [token, user]));
}

console.log("Music Box · RLS & device API");

let deviceId, secret;

await test("admin claims a box with the factory code and gets its secret once", async () => {
  const r = await as("anna", () =>
    one(
      `select claim_device($1, 'MB-4F21', 'CLAIM-1234', $2, 'Maria''s Music Box', 'Living room') as r`,
      [familyId, profileId],
    ),
  );
  deviceId = r.r.device_id;
  secret = r.r.device_secret;
  assert.equal(secret.length, 64);
  const stored = await one(
    "select secret_hash = hash_secret($1) as ok from device_secrets where device_id = $2",
    [secret, deviceId],
  );
  assert.ok(stored.ok);
});

await test("a box cannot be claimed by another family, nor with a wrong code, nor by a non-admin", async () => {
  const { r: other } = await as("neighbour", () =>
    one(`select create_family('Neighbour', 'Son', 'Pepe') as r`),
  );
  await fails(
    as("neighbour", () =>
      one(`select claim_device($1, 'MB-4F21', 'CLAIM-1234', $2, 'x')`, [
        other.family_id,
        other.profile_id,
      ]),
    ),
    /already_claimed/,
  );
  await fails(
    as("anna", () =>
      one(`select claim_device($1, 'MB-4F21', 'WRONG', $2, 'x')`, [
        familyId,
        profileId,
      ]),
    ),
    /invalid_claim_code/,
  );
  await fails(
    as("javier", () =>
      one(`select claim_device($1, 'MB-4F21', 'CLAIM-1234', $2, 'x')`, [
        familyId,
        profileId,
      ]),
    ),
    /forbidden/,
  );
});

await test("nobody can read secrets or the factory registry", async () => {
  await fails(
    as("anna", () => all("select * from device_secrets")),
    /permission denied/,
  );
  await fails(
    as("anna", () => all("select * from device_registry")),
    /permission denied/,
  );
});

await test("every login gets its own account row, private to its owner", async () => {
  // Created by the trigger on auth.users (sign-up), name from the metadata.
  const id = "00000000-0000-0000-0000-0000000000e1";
  await db.query(
    `insert into auth.users (id, email, raw_user_meta_data) values ($1, 'demo@example.com', '{"display_name":"Demo Person"}')`,
    [id],
  );
  const created = await one("select * from accounts where user_id = $1", [id]);
  assert.equal(created.email, "demo@example.com");
  assert.equal(created.display_name, "Demo Person");
  // Without a name: the part of the email before the @.
  assert.equal(
    (await one("select display_name from accounts where user_id = $1", [users.anna])).display_name,
    "anna",
  );

  const seen = await as("anna", () => all("select user_id from accounts"));
  assert.deepEqual(seen.map((r) => r.user_id), [users.anna]);
  await fails(as(null, () => all("select * from accounts")), /permission denied/);

  await as("anna", () =>
    one("update accounts set display_name = 'Anna M.' where user_id = $1", [users.anna]),
  );
  assert.equal(
    (await one("select display_name from accounts where user_id = $1", [users.anna])).display_name,
    "Anna M.",
  );
  // Someone else's row: invisible, so nothing changes.
  await as("anna", () =>
    one("update accounts set display_name = 'x' where user_id = $1", [users.javier]),
  );
  assert.equal(
    (await one("select display_name from accounts where user_id = $1", [users.javier])).display_name,
    "javier",
  );
  await fails(as("anna", () => one("update accounts set email = 'x@y.z'")), /permission denied/);
  await fails(
    as("stranger", () =>
      one("insert into accounts (user_id, email) values ($1, 'x@y.z')", [users.stranger]),
    ),
    /permission denied/,
  );
  // Deleting the login deletes its account row.
  await db.query("delete from auth.users where id = $1", [id]);
  assert.equal(await one("select 1 from accounts where user_id = $1", [id]), undefined);
});

await test("outsiders see nothing of the family", async () => {
  const rows = await as("stranger", () => all("select * from devices"));
  assert.equal(rows.length, 0);
  assert.equal(
    (await as("stranger", () => all("select * from elderly_profiles"))).length,
    0,
  );
  assert.equal(
    (await as("stranger", () => all("select * from members"))).length,
    0,
  );
});

let msgId;
await test("a family member sends a message; the box is offline so it is Pending", async () => {
  const r = await as("javier", () =>
    one(
      `insert into messages (family_id, device_id, sender_name, title, duration_ms, audio_path)
         values ($1, $2, 'Somebody else', 'Hi Mum', 32000, $3) returning id, status, sender_name`,
      [familyId, deviceId, `${familyId}/messages/a.m4a`],
    ),
  );
  msgId = r.id;
  assert.equal(r.status, "pending");
  assert.equal(r.sender_name, "javier"); // taken from the membership, not the client
});

await test("nobody can mark a message Delivered from the app", async () => {
  await as("javier", () =>
    db.query(`update messages set status = 'delivered' where id = $1`, [msgId]),
  );
  assert.equal(
    (await one("select status from messages where id = $1", [msgId])).status,
    "pending",
  );
  await fails(
    as("anna", () =>
      db.query(`update messages set delivered_at = now() where id = $1`, [
        msgId,
      ]),
    ),
    /permission denied/,
  );
});

await test("the box syncs with its secret and receives the waiting message", async () => {
  const r = await asBox(() =>
    one("select device_sync($1, $2) as s", ["MB-4F21", secret]),
  );
  assert.equal(r.s.messages.length, 1);
  assert.equal(r.s.messages[0].title, "Hi Mum");
  assert.equal(r.s.dial.length, 4);
  assert.equal(r.s.settings.max_volume, 70);
  await fails(
    asBox(() => one("select device_sync($1, $2)", ["MB-4F21", "nope"])),
    /invalid_device_credentials/,
  );
  // Only the Edge Function may call the box API, not the public key.
  await fails(
    as(null, () => one("select device_sync($1, $2)", ["MB-4F21", secret])),
    /permission denied/,
  );
});

await test("the box reports Delivered then Played; statuses never go backwards", async () => {
  await asBox(() =>
    one("select device_report($1, $2, $3)", [
      "MB-4F21",
      secret,
      JSON.stringify([{ type: "message_delivered", message_id: msgId }]),
    ]),
  );
  assert.equal(
    (await one("select status from messages where id = $1", [msgId])).status,
    "delivered",
  );
  await asBox(() =>
    one("select device_report($1, $2, $3)", [
      "MB-4F21",
      secret,
      JSON.stringify([{ type: "message_played", message_id: msgId }]),
    ]),
  );
  await asBox(() =>
    one("select device_report($1, $2, $3)", [
      "MB-4F21",
      secret,
      JSON.stringify([{ type: "message_delivered", message_id: msgId }]),
    ]),
  );
  const m = await one(
    "select status, played_at is not null as played from messages where id = $1",
    [msgId],
  );
  assert.equal(m.status, "played");
  assert.ok(m.played);
});

await test("a message sent while the box is online stays Uploaded until it reports Delivered", async () => {
  const r = await as("anna", () =>
    one(
      `insert into messages (family_id, device_id, title, duration_ms) values ($1, $2, 'Online', 1000) returning status`,
      [familyId, deviceId],
    ),
  );
  assert.equal(r.status, "uploaded"); // the box synced moments ago
});

await test("box settings: family cannot change them, admin can, caregiver only when allowed", async () => {
  await as("javier", () =>
    db.query("update box_settings set max_volume = 90 where device_id = $1", [
      deviceId,
    ]),
  );
  assert.equal(
    (
      await one("select max_volume from box_settings where device_id = $1", [
        deviceId,
      ])
    ).max_volume,
    70,
  );
  await as("rosa", () =>
    db.query("update box_settings set max_volume = 90 where device_id = $1", [
      deviceId,
    ]),
  );
  assert.equal(
    (
      await one("select max_volume from box_settings where device_id = $1", [
        deviceId,
      ])
    ).max_volume,
    70,
  );
  await as("anna", () =>
    db.query(
      `insert into role_permissions values ($1, 'caregiver', 'change_settings', true)`,
      [familyId],
    ),
  );
  await as("rosa", () =>
    db.query("update box_settings set max_volume = 90 where device_id = $1", [
      deviceId,
    ]),
  );
  assert.equal(
    (
      await one("select max_volume from box_settings where device_id = $1", [
        deviceId,
      ])
    ).max_volume,
    90,
  );
});

await test("fixed cells of the permission table cannot be overridden", async () => {
  await fails(
    as("anna", () =>
      db.query(
        `insert into role_permissions values ($1, 'family', 'add_people', true)`,
        [familyId],
      ),
    ),
    /role_permissions_only_optional/,
  );
  await fails(
    as("javier", () =>
      db.query(
        `insert into role_permissions values ($1, 'family', 'change_routines', true)`,
        [familyId],
      ),
    ),
    /row-level security/,
  );
});

await test("only administrators invite people", async () => {
  await fails(
    as("javier", () =>
      db.query(
        `insert into invitations (family_id, email, role) values ($1, 'x@example.com', 'family')`,
        [familyId],
      ),
    ),
    /row-level security/,
  );
  await fails(
    as("rosa", () =>
      db.query(
        `insert into invitations (family_id, email, role) values ($1, 'x@example.com', 'family')`,
        [familyId],
      ),
    ),
    /row-level security/,
  );
});

await test("routines: family only after the admin allows it", async () => {
  const insert = (u) =>
    as(u, () =>
      db.query(
        `insert into routines (family_id, device_id, name, minute_of_day, weekdays, content_label, duration_min)
     values ($1, $2, 'Tea time', 1020, '{1,2,3}', 'Sunday mornings', 30)`,
        [familyId, deviceId],
      ),
    );
  await fails(insert("javier"), /row-level security/);
  await as("anna", () =>
    db.query(
      `insert into role_permissions values ($1, 'family', 'change_routines', true)`,
      [familyId],
    ),
  );
  await insert("javier");
  assert.equal((await one("select count(*)::int as n from routines")).n, 1);
});

await test("messages: family deletes only their own; admin deletes any", async () => {
  const anna = await as("anna", () =>
    one(
      `insert into messages (family_id, device_id, title, duration_ms) values ($1, $2, 'From Anna', 1000) returning id`,
      [familyId, deviceId],
    ),
  );
  const javier = await as("javier", () =>
    one(
      `insert into messages (family_id, device_id, title, duration_ms) values ($1, $2, 'From Javier', 1000) returning id`,
      [familyId, deviceId],
    ),
  );
  await as("javier", () =>
    db.query("delete from messages where id = $1", [anna.id]),
  );
  assert.ok(await one("select 1 as x from messages where id = $1", [anna.id]));
  await as("javier", () =>
    db.query("delete from messages where id = $1", [javier.id]),
  );
  assert.equal(
    await one("select 1 as x from messages where id = $1", [javier.id]),
    undefined,
  );
  await as("anna", () =>
    db.query("delete from messages where id = $1", [msgId]),
  );
  assert.equal(
    await one("select 1 as x from messages where id = $1", [msgId]),
    undefined,
  );
});

await test("devices: clients may rename a box but not fake its status", async () => {
  await as("javier", () =>
    db.query(`update devices set name = 'Hacked' where id = $1`, [deviceId]),
  );
  assert.equal(
    (await one("select name from devices where id = $1", [deviceId])).name,
    "Maria's Music Box",
  );
  await as("anna", () =>
    db.query(`update devices set room = 'Bedroom' where id = $1`, [deviceId]),
  );
  assert.equal(
    (await one("select room from devices where id = $1", [deviceId])).room,
    "Bedroom",
  );
  await fails(
    as("anna", () =>
      db.query(`update devices set last_seen_at = now() where id = $1`, [
        deviceId,
      ]),
    ),
    /permission denied/,
  );
});

await test("the last administrator cannot leave or be demoted", async () => {
  await fails(
    as("anna", () =>
      db.query(`update members set role = 'family' where user_id = $1`, [
        users.anna,
      ]),
    ),
    /last_admin/,
  );
  await fails(
    as("anna", () =>
      db.query("delete from members where user_id = $1", [users.anna]),
    ),
    /last_admin/,
  );
});

await test("NFC registration: a card is created only while the window is open", async () => {
  await fails(
    as("javier", () => one("select start_card_registration($1)", [deviceId])),
    /forbidden/,
  );
  await as("anna", () => one("select start_card_registration($1)", [deviceId]));
  const r = await asBox(() =>
    one("select device_report($1, $2, $3) as r", [
      "MB-4F21",
      secret,
      JSON.stringify([{ type: "card_read", uid: "04:A3:5B:1C" }]),
    ]),
  );
  assert.equal(r.r.cards_created.length, 1);
  const again = await asBox(() =>
    one("select device_report($1, $2, $3) as r", [
      "MB-4F21",
      secret,
      JSON.stringify([{ type: "card_read", uid: "04:FF:00:11" }]),
    ]),
  );
  assert.equal(again.r.cards_created.length, 0);
  const cards = await as("javier", () =>
    all("select uid, mode, content_label from nfc_cards"),
  );
  assert.deepEqual(
    cards.map((c) => c.uid),
    ["04:A3:5B:1C"],
  );
});

await test("storage: members read their folder; uploads follow the permission", async () => {
  const path = (sub) => `${familyId}/${sub}/file.m4a`;
  await as("javier", () =>
    db.query(
      `insert into storage.objects (bucket_id, name) values ('audio', $1)`,
      [path("messages")],
    ),
  );
  await fails(
    as("javier", () =>
      db.query(
        `insert into storage.objects (bucket_id, name) values ('audio', $1)`,
        [path("photos")],
      ),
    ),
    /row-level security/,
  );
  await fails(
    as("stranger", () =>
      db.query(
        `insert into storage.objects (bucket_id, name) values ('audio', $1)`,
        [path("messages")],
      ),
    ),
    /row-level security/,
  );
  assert.equal(
    (await as("stranger", () => all(`select * from storage.objects`))).length,
    0,
  );
  assert.equal(
    (await as("rosa", () => all(`select * from storage.objects`))).length,
    1,
  );
  await fails(
    as("javier", () =>
      db.query(
        `insert into storage.objects (bucket_id, name) values ('audio', 'not-a-uuid/messages/x.m4a')`,
      ),
    ),
    /row-level security/,
  );
});

await test("box reports update storage, downloads and routine runs", async () => {
  const audio = await as("anna", () =>
    one(
      `insert into audio_items (family_id, title, category, duration_ms) values ($1, 'Moon River', 'music', 163000) returning id`,
      [familyId],
    ),
  );
  await as("anna", () =>
    db.query("insert into device_audio (device_id, audio_id) values ($1, $2)", [
      deviceId,
      audio.id,
    ]),
  );
  let s = await asBox(() =>
    one("select device_sync($1, $2) as s", ["MB-4F21", secret]),
  );
  assert.equal(s.s.downloads.length, 1);
  await asBox(() =>
    one("select device_report($1, $2, $3)", [
      "MB-4F21",
      secret,
      JSON.stringify([
        {
          type: "heartbeat",
          storage_used_bytes: 2100000000,
          software_version: "1.4.3",
        },
        { type: "audio_stored", audio_id: audio.id },
        { type: "unknown_future_event" },
      ]),
    ]),
  );
  s = await asBox(() =>
    one("select device_sync($1, $2) as s", ["MB-4F21", secret]),
  );
  assert.equal(s.s.downloads.length, 0);
  const d = await one(
    "select software_version, storage_used_bytes from devices where id = $1",
    [deviceId],
  );
  assert.equal(d.software_version, "1.4.3");
  assert.equal(Number(d.storage_used_bytes), 2100000000);
});

// ------------------------------------------------ phase 5 (migration 05) --
await test("cards read by the phone: admin adds one (UID normalised), family cannot, no duplicates", async () => {
  const card = await as("anna", () =>
    one(
      `insert into nfc_cards (family_id, device_id, uid, name) values ($1, $2, '04a1b2c3d4', 'Kitchen card') returning uid`,
      [familyId, deviceId],
    ),
  );
  assert.equal(card.uid, "04:A1:B2:C3:D4");
  await fails(
    as("javier", () =>
      db.query(
        `insert into nfc_cards (family_id, device_id, uid, name) values ($1, $2, '04:99:88:77', 'Mine')`,
        [familyId, deviceId],
      ),
    ),
    /row-level security/,
  );
  await fails(
    as("anna", () =>
      db.query(
        `insert into nfc_cards (family_id, device_id, uid, name) values ($1, $2, '04-A1-B2-C3-D4', 'Again')`,
        [familyId, deviceId],
      ),
    ),
    /nfc_cards_device_id_uid_key|duplicate/,
  );
  await fails(
    as("anna", () =>
      db.query(
        `insert into nfc_cards (family_id, device_id, uid, name) values ($1, $2, 'zz', 'Bad')`,
        [familyId, deviceId],
      ),
    ),
    /invalid_card_uid/,
  );
  // A card can't be attached to another family's box.
  await fails(
    as("stranger", () =>
      db.query(
        `insert into nfc_cards (family_id, device_id, uid, name) values ($1, $2, '04:10:20:30', 'x')`,
        [familyId, deviceId],
      ),
    ),
    /row-level security/,
  );
  const s = await asBox(() =>
    one("select device_sync($1, $2) as s", ["MB-4F21", secret]),
  );
  assert.ok(
    s.s.cards.some((c) => c.uid === "04:A1:B2:C3:D4"),
    "the box receives the card on its next sync",
  );
});

await test("the box reporting a card the phone already registered does not duplicate it", async () => {
  await as("anna", () => one("select start_card_registration($1)", [deviceId]));
  let r = await asBox(() =>
    one("select device_report($1, $2, $3) as r", [
      "MB-4F21",
      secret,
      JSON.stringify([{ type: "card_read", uid: "04-a1-b2-c3-d4" }]),
    ]),
  );
  assert.equal(r.r.cards_created.length, 0);
  assert.equal(
    (
      await one(
        `select count(*)::int as n from nfc_cards where uid = '04:A1:B2:C3:D4'`,
      )
    ).n,
    1,
  );
  r = await asBox(() =>
    one("select device_report($1, $2, $3) as r", [
      "MB-4F21",
      secret,
      JSON.stringify([{ type: "card_read", uid: "aabbccdd" }]),
    ]),
  );
  assert.equal(r.r.cards_created[0].uid, "AA:BB:CC:DD");
});

await test('library uploads follow "Manage music"; the bucket only takes audio and images up to 50 MB', async () => {
  const path = `${familyId}/library/3f2c9a7e-0000-4000-8000-000000000001.mp3`;
  await as("javier", () =>
    db.query(
      `insert into storage.objects (bucket_id, name) values ('audio', $1)`,
      [path],
    ),
  );
  const item = await as("javier", () =>
    one(
      `insert into audio_items (family_id, title, artist, category, duration_ms, audio_path)
     values ($1, 'Accordion at the fiesta', 'Grandad Luis', 'memories', 192000, $2) returning added_by`,
      [familyId, path],
    ),
  );
  assert.equal(item.added_by, users.javier);
  await as("anna", () =>
    db.query(
      `insert into role_permissions values ($1, 'caregiver', 'manage_music', false)`,
      [familyId],
    ),
  );
  await fails(
    as("rosa", () =>
      db.query(
        `insert into storage.objects (bucket_id, name) values ('audio', $1)`,
        [`${familyId}/library/x.mp3`],
      ),
    ),
    /row-level security/,
  );
  await fails(
    as("rosa", () =>
      db.query(
        `insert into audio_items (family_id, title, category, duration_ms) values ($1, 'x', 'music', 1000)`,
        [familyId],
      ),
    ),
    /row-level security/,
  );
  const b = await one(
    `select file_size_limit, allowed_mime_types from storage.buckets where id = 'audio'`,
  );
  assert.equal(Number(b.file_size_limit), 50 * 1024 * 1024);
  assert.ok(
    b.allowed_mime_types.includes("audio/mpeg") &&
      !b.allowed_mime_types.includes("application/pdf"),
  );
});

await test("voice messages are removed 24 h after they're played, unless a card plays them", async () => {
  const add = async (title, playedHoursAgo, extra = {}) =>
    (
      await one(
        `insert into messages (family_id, device_id, sender_id, title, duration_ms, audio_path, status, played_at, nfc_card_id)
           values ($1, $2, $3, $4, 1000, $5, $6, now() - make_interval(hours => $7), $8) returning id`,
        [
          familyId,
          deviceId,
          users.anna,
          title,
          `${familyId}/messages/${title}.m4a`,
          playedHoursAgo == null ? "uploaded" : "played",
          playedHoursAgo ?? 0,
          extra.cardLink ?? null,
        ],
      )
    ).id;
  const expired = await add("expired", 25);
  const recent = await add("recent", 23);
  const unplayed = await add("unplayed", null);
  const linked = await add("linked", 25, { cardLink: users.anna }); // any uuid
  const onCard = await add("on-card", 25);
  await one(
    `insert into nfc_cards (family_id, device_id, uid, name, content_kind, content_ref)
       values ($1, $2, '04:AA:BB:CC', 'Replay', 'message', $3)`,
    [familyId, deviceId, onCard],
  );

  await fails(
    as(null, () =>
      one("select device_purge_expired_messages($1, $2)", ["MB-4F21", secret]),
    ),
    /permission denied/,
  );
  await fails(
    asBox(() =>
      one("select device_purge_expired_messages($1, $2)", ["MB-4F21", "nope"]),
    ),
    /invalid_device_credentials/,
  );
  const r = await asBox(() =>
    one("select device_purge_expired_messages($1, $2) as paths", [
      "MB-4F21",
      secret,
    ]),
  );
  assert.deepEqual(r.paths, [`${familyId}/messages/expired.m4a`]);
  const left = (
    await all("select id from messages where id = any($1)", [
      [expired, recent, unplayed, linked, onCard],
    ])
  ).map((m) => m.id);
  assert.deepEqual(left.sort(), [recent, unplayed, linked, onCard].sort());
});

await test("after a factory reset the owning family re-links the box: new secret, lost content sent again", async () => {
  // Content the wiped box had: a delivered (unplayed) message, a played one,
  // and a library file stored on it.
  const [delivered, played] = await Promise.all(
    ["delivered", "played"].map(async (status) =>
      (
        await one(
          `insert into messages (family_id, device_id, sender_id, sender_name, title, duration_ms, audio_path, status)
           values ($1, $2, $3, 'Anna', $4, 1000, 'x.m4a', $5::delivery_status) returning id`,
          [familyId, deviceId, users.anna, `was ${status}`, status],
        )
      ).id,
    ),
  );
  const { id: audio } = await one(
    `insert into audio_items (family_id, title, category, audio_path, duration_ms, added_by)
     values ($1, 'Relink song', 'music', 'relink.mp3', 1000, $2) returning id`,
    [familyId, users.anna],
  );
  await one(`insert into device_audio (device_id, audio_id, state, progress) values ($1, $2, 'on_device', 1)`, [
    deviceId,
    audio,
  ]);
  await one(`update devices set name = 'Renamed box' where id = $1`, [deviceId]);

  await fails(
    as("javier", () => one(`select claim_device($1, 'MB-4F21', 'CLAIM-1234', $2, 'x')`, [familyId, profileId])),
    /forbidden/,
  );
  await fails(
    as("anna", () => one(`select claim_device($1, 'MB-4F21', 'WRONG', $2, 'x')`, [familyId, profileId])),
    /invalid_claim_code/,
  );
  const { r } = await as("anna", () =>
    one(`select claim_device($1, 'MB-4F21', 'CLAIM-1234', $2, 'ignored', '', 'New_Wifi') as r`, [
      familyId,
      profileId,
    ]),
  );
  assert.equal(r.device_id, deviceId, "same box, same id");
  assert.equal(r.relinked, true);
  assert.notEqual(r.device_secret, secret);

  await fails(asBox(() => one("select device_sync('MB-4F21', $1)", [secret])), /invalid_device_credentials/);
  const { s } = await asBox(() => one("select device_sync('MB-4F21', $1) as s", [r.device_secret]));
  assert.equal(s.device.name, "Renamed box", "the family's name is kept");
  assert.ok(s.messages.some((m) => m.id === delivered), "the unplayed message is sent again");
  assert.ok(!s.messages.some((m) => m.id === played));
  assert.ok(s.downloads.some((d) => d.audio_id === audio), "library audio is downloaded again");
  const dev = await one("select wifi_name, (select count(*) from dial_positions where device_id = $1)::int as dial from devices where id = $1", [deviceId]);
  assert.deepEqual(dev, { wifi_name: "New_Wifi", dial: 4 });
  const statuses = await all("select status from messages where id = any($1) order by status", [[delivered, played]]);
  assert.deepEqual(statuses.map((m) => m.status), ["pending", "played"]);
  secret = r.device_secret;
});

console.log(`\n${passed} passed${process.exitCode ? ", some FAILED" : ""}`);
