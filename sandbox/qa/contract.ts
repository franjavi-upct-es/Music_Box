// Server contract: device-sync as the box sees it, and the app ↔ server rules
// around it. The "box" here is raw HTTP, so this checks the server alone.
//
//   deno run -A sandbox/qa/contract.ts      (sandbox/qa/run.sh test runs it)
import {
  addSong,
  API,
  assert,
  audioBytes,
  check,
  claim,
  client,
  deviceSync,
  eq,
  freshSerial,
  KEY,
  messageStatus,
  must,
  newEmail,
  newFamily,
  onDevice,
  section,
  sendMessage,
  sendToBox,
  sleep,
  sql,
  summary,
  SYNC,
  until,
} from "./lib.ts";

// deno-lint-ignore no-explicit-any
type Json = any;

// ======================================================= endpoint basics ==
section("device-sync endpoint");
const A = await newFamily("a");
await freshSerial("MB-QA01");
const a = await claim(A, "MB-QA01");

await check("GET is refused with 405", async () => {
  const r = await fetch(SYNC);
  eq(r.status, 405, "status");
  await r.body?.cancel();
});
await check("invalid JSON → 400 invalid_json", async () => {
  const r = await fetch(SYNC, { method: "POST", body: "{not json" });
  eq([r.status, (await r.json()).error], [400, "invalid_json"], "answer");
});
await check("missing secret → 400 missing_credentials", async () => {
  const r = await deviceSync("MB-QA01", "");
  eq([r.status, r.body.error], [400, "missing_credentials"], "answer");
});
await check("wrong secret → 401 invalid_device_credentials (the only answer that unlinks a box)", async () => {
  const r = await deviceSync("MB-QA01", "0".repeat(64));
  eq([r.status, r.body.error], [401, "invalid_device_credentials"], "answer");
});
await check("unknown serial → 401 invalid_device_credentials", async () => {
  const r = await deviceSync("MB-NOPE", a.device_secret);
  eq([r.status, r.body.error], [401, "invalid_device_credentials"], "answer");
});
await check("the box needs no apikey/JWT (it only has serial + secret)", async () => {
  const r = await deviceSync("MB-QA01", a.device_secret);
  eq(r.status, 200, "status");
  return `keys: ${Object.keys(r.body).join(", ")}`;
});
await check("first sync: defaults the box mirrors (settings, 4 dial positions, empty lists, empty keep)", async () => {
  const b = (await deviceSync("MB-QA01", a.device_secret)).body;
  eq(b.dial.map((d: { label: string }) => d.label), ["Music", "Family messages", "Radio & Recordings", "Well-being"], "dial");
  eq([b.settings.max_volume, b.settings.quiet_hours, b.settings.quiet_from, b.settings.quiet_to], [70, true, 1320, 480], "settings");
  eq([b.routines, b.cards, b.messages, b.downloads], [[], [], [], []], "lists");
  eq([b.keep.messages, b.keep.audio], [[], []], "keep");
  assert(!("tidy_played" in b.settings), "settings still has the dropped tidy_played column");
  assert(Math.abs(Date.parse(b.server_time) - Date.now()) < 5000, `server_time off: ${b.server_time}`);
  assert(b.device.name === "Maria's Music Box" && b.device.card_registration_open === false, "device block");
});
await check("a sync counts as presence: last_seen_at within the app's 2-minute window", async () => {
  const d = must(await A.app.from("devices").select("last_seen_at").eq("id", a.device_id).single(), "read device") as { last_seen_at: string };
  assert(Date.now() - Date.parse(d.last_seen_at) < 10_000, `last_seen_at ${d.last_seen_at}`);
});
await check("heartbeat fields land on the device row the app reads", async () => {
  await deviceSync("MB-QA01", a.device_secret, [{ type: "heartbeat", storage_used_bytes: 1234, storage_total_bytes: 1966080, software_version: "qa-1", wifi_name: "Casa_QA" }]);
  const d = must(await A.app.from("devices").select("storage_used_bytes, storage_total_bytes, software_version, wifi_name").eq("id", a.device_id).single(), "device");
  eq(d, { storage_used_bytes: 1234, storage_total_bytes: 1966080, software_version: "qa-1", wifi_name: "Casa_QA" }, "row");
});
await check("unknown event types are ignored, not rejected (forward compatible: the ESP32's 'mood' events)", async () => {
  const r = await deviceSync("MB-QA01", a.device_secret, [{ type: "mood", mood: "happy", intensity: 80 }, { type: "heartbeat" }]);
  eq([r.status, r.body.report.accepted, r.body.report.rejected], [200, 1, 0], "status, accepted, rejected");
});

// ===================================================== the box API is private ==
section("box API is only reachable through the Edge Function");
for (const fn of ["device_sync", "device_report", "device_purge_expired_messages", "audio_size", "try_bigint"]) {
  await check(`PostgREST /rpc/${fn} refused with the publishable key and with a user JWT`, async () => {
    const body = JSON.stringify({ p_serial: "MB-QA01", p_secret: a.device_secret, p_events: [], p_path: "x", p: "1" });
    const anon = await fetch(`${API}/rest/v1/rpc/${fn}`, { method: "POST", headers: { apikey: KEY, "content-type": "application/json" }, body });
    const token = (await A.app.auth.getSession()).data.session!.access_token;
    const user = await fetch(`${API}/rest/v1/rpc/${fn}`, { method: "POST", headers: { apikey: KEY, authorization: `Bearer ${token}`, "content-type": "application/json" }, body });
    assert(anon.status >= 400 && user.status >= 400, `anon ${anon.status}, user ${user.status}`);
    await anon.body?.cancel();
    await user.body?.cancel();
    return `anon ${anon.status}, user ${user.status}`;
  });
}
await check("device_registry and device_secrets are unreadable from the app", async () => {
  const r1 = await A.app.from("device_registry").select("*");
  const r2 = await A.app.from("device_secrets").select("*");
  assert(r1.error && r2.error, `registry ${JSON.stringify(r1)}, secrets ${JSON.stringify(r2)}`);
});

// ============================================================ signed URLs ==
section("audio URLs handed to the box");
await check("a new message: signed URL on the address the box called, ending in .m4a, with its size", async () => {
  const m = await sendMessage(A, a.device_id, "URL probe");
  const msg = (await deviceSync("MB-QA01", a.device_secret)).body.messages.find((x: { id: string }) => x.id === m.id);
  assert(msg?.audio_url, "no audio_url");
  const u = new URL(msg.audio_url);
  eq(u.origin, new URL(API).origin, "origin (was the Edge Function's internal http://kong:8000)");
  assert(u.pathname.endsWith(".m4a"), `the box picks its decoder by extension: ${u.pathname}`);
  eq(msg.size_bytes, 4096, "size_bytes");
  const r = await fetch(u, { signal: AbortSignal.timeout(5000) });
  const bytes = new Uint8Array(await r.arrayBuffer());
  eq([r.status, bytes.length, bytes[300]], [200, 4096, 300 % 251], "download as given");
  return u.origin;
});
await check("behind a proxy: the URL follows X-Forwarded-Host / -Proto / -Port", async () => {
  const m = await sendMessage(A, a.device_id, "Forwarded");
  const r = await fetch(SYNC, {
    method: "POST",
    headers: { "content-type": "application/json", "x-forwarded-host": "box.example.org", "x-forwarded-proto": "https", "x-forwarded-port": "443" },
    body: JSON.stringify({ serial: "MB-QA01", secret: a.device_secret, events: [] }),
  });
  const url = (await r.json()).messages.find((x: { id: string }) => x.id === m.id).audio_url as string;
  // Kong replaces the forwarded headers with its own when the caller is not a
  // trusted proxy, so either the caller's or Kong's view is acceptable here;
  // what matters is that it is never the internal Docker name.
  assert(!new URL(url).host.startsWith("kong"), url);
  return new URL(url).origin;
});
await check("downloads carry size_bytes too (the box skips what won't fit)", async () => {
  const song = await addSong(A, "Sized", { bytes: audioBytes(12345) });
  await sendToBox(A, a.device_id, song.id);
  const d = (await deviceSync("MB-QA01", a.device_secret)).body.downloads.find((x: { audio_id: string }) => x.audio_id === song.id);
  eq([d?.size_bytes, new URL(d?.audio_url).pathname.endsWith(".mp3")], [12345, true], "size, extension");
  await deviceSync("MB-QA01", a.device_secret, [{ type: "audio_stored", audio_id: song.id }]);
});

// ====================================================== event semantics ==
section("events: ordering, ownership, bad input");
await check("statuses only move forward: played, then a late 'delivered' is ignored", async () => {
  const m = await sendMessage(A, a.device_id, "forward only");
  const at = new Date(Date.now() - 60_000).toISOString();
  await deviceSync("MB-QA01", a.device_secret, [{ type: "message_played", message_id: m.id, at }]);
  await deviceSync("MB-QA01", a.device_secret, [{ type: "message_delivered", message_id: m.id }]);
  const s = await messageStatus(A, m.id);
  eq(s?.status, "played", "status");
  assert(s?.delivered_at, "played without delivered should still set delivered_at");
  assert(Math.abs(Date.parse(s!.played_at!) - Date.parse(at)) < 1500, `played_at ${s?.played_at} should be the box's 'at' ${at}`);
});
await check("a play time in the future is clamped to now", async () => {
  const m = await sendMessage(A, a.device_id, "from the future");
  await deviceSync("MB-QA01", a.device_secret, [{ type: "message_played", message_id: m.id, at: new Date(Date.now() + 86400_000).toISOString() }]);
  const s = await messageStatus(A, m.id);
  assert(Math.abs(Date.parse(s!.played_at!) - Date.now()) < 10_000, `played_at ${s?.played_at}`);
});
await check("audio_progress moves a song to downloading with its progress; audio_stored to on_device", async () => {
  const song = await addSong(A, "Progress");
  await sendToBox(A, a.device_id, song.id);
  const r = await deviceSync("MB-QA01", a.device_secret, [{ type: "audio_progress", audio_id: song.id, progress: 0.4 }]);
  eq([r.body.report.accepted, r.body.report.rejected], [1, 0], "accepted, rejected");
  const d = await onDevice(A, a.device_id, song.id);
  eq([d?.state, Math.round((d?.progress ?? 0) * 10)], ["downloading", 4], "state, progress");
  await deviceSync("MB-QA01", a.device_secret, [{ type: "audio_progress", audio_id: song.id, progress: 7 }]);
  eq((await onDevice(A, a.device_id, song.id))?.progress, 1, "progress clamped to 1");
  await deviceSync("MB-QA01", a.device_secret, [{ type: "audio_stored", audio_id: song.id }]);
  eq(await onDevice(A, a.device_id, song.id), { state: "on_device", progress: 1 }, "stored");
});
const B = await newFamily("b", "Bob");
await freshSerial("MB-QA02");
const b = await claim(B, "MB-QA02");
await check("a box can't move another box's message", async () => {
  const m = await sendMessage(A, a.device_id, "not yours");
  const r = await deviceSync("MB-QA02", b.device_secret, [{ type: "message_played", message_id: m.id }, { type: "message_delivered", message_id: m.id }]);
  eq(r.status, 200, "status");
  eq((await messageStatus(A, m.id))?.status, "uploaded", "A's message status");
});
await check("a box can't attach another family's library item with audio_stored", async () => {
  const song = await addSong(A, "Family A's song");
  const r = await deviceSync("MB-QA02", b.device_secret, [{ type: "audio_stored", audio_id: song.id }]);
  eq(r.status, 200, "status");
  eq(await sql(`select count(*) from public.device_audio where device_id = '${b.device_id}' and audio_id = '${song.id}'`), "0", "rows for box B");
});

// Each of these used to fail the whole batch with HTTP 500. Both boxes keep
// unsent events at the head of their queue, so one of them blocked every later
// sync and the box looked offline for good.
type Bad = { what: string; event: () => Promise<Json>; after: () => Promise<void> };
const BAD: Bad[] = [
  {
    what: "message_played with a malformed 'at' → played now",
    event: async () => ({ type: "message_played", message_id: (await sendMessage(A, a.device_id, "bad at")).id, at: "2026-13-45T99:00:00Z" }),
    after: async () => {
      const id = await sql(`select id from public.messages where device_id = '${a.device_id}' and title = 'bad at' order by created_at desc limit 1`);
      const s = await messageStatus(A, id);
      eq(s?.status, "played", "status");
      assert(Math.abs(Date.parse(s!.played_at!) - Date.now()) < 10_000, `played_at ${s?.played_at}`);
    },
  },
  {
    what: "audio_progress with a non-numeric progress → ignored",
    event: async () => ({ type: "audio_progress", audio_id: crypto.randomUUID(), progress: "half" }),
    after: async () => {},
  },
  {
    what: "heartbeat with a non-numeric storage_used_bytes → the other fields still land",
    event: async () => ({ type: "heartbeat", storage_used_bytes: "lots", software_version: "qa-2" }),
    after: async () => {
      eq(await sql(`select storage_used_bytes || ' ' || software_version from public.devices where id = '${a.device_id}'`), "1234 qa-2", "row");
    },
  },
  {
    what: "audio_stored for a song deleted while the box downloaded it → no row",
    event: async () => {
      const song = await addSong(A, "deleted meanwhile");
      await sendToBox(A, a.device_id, song.id);
      must(await A.app.from("audio_items").delete().eq("id", song.id), "delete song");
      return { type: "audio_stored", audio_id: song.id };
    },
    after: async () => {},
  },
  { what: "audio_stored with a garbage id → ignored", event: async () => ({ type: "audio_stored", audio_id: "not-a-uuid" }), after: async () => {} },
];
for (const [i, bad] of BAD.entries()) {
  await check(`one bad event doesn't fail the sync: ${bad.what}`, async () => {
    const ev = await bad.event();
    await sql(`update public.devices set last_seen_at = now() - interval '10 minutes' where id = '${a.device_id}'`);
    const r = await deviceSync("MB-QA01", a.device_secret, [ev, { type: "heartbeat", wifi_name: `after-bad-${i}` }]);
    eq([r.status, r.body.report?.rejected], [200, 0], "status, rejected");
    eq(await sql(`select wifi_name from public.devices where id = '${a.device_id}'`), `after-bad-${i}`, "heartbeat in the same batch");
    eq(await sql(`select extract(epoch from now() - last_seen_at) < 10 from public.devices where id = '${a.device_id}'`), "t", "seen online");
    await bad.after();
  });
}
await check("an event the database refuses is skipped, counted in report.rejected and logged; the rest is applied", async () => {
  // Stand-in for any future failure: a constraint that refuses one value.
  await sql(`alter table public.devices add constraint qa_refuse check (wifi_name is distinct from 'QA-REFUSED')`);
  try {
    const m = await sendMessage(A, a.device_id, "same batch");
    const r = await deviceSync("MB-QA01", a.device_secret, [{ type: "heartbeat", wifi_name: "QA-REFUSED" }, { type: "message_delivered", message_id: m.id }]);
    eq([r.status, r.body.report.accepted, r.body.report.rejected], [200, 1, 1], "status, accepted, rejected");
    eq((await messageStatus(A, m.id))?.status, "delivered", "the other event");
    const log = await sql(`select payload->>'error' from public.device_events where device_id = '${a.device_id}' and kind = 'rejected' order by id desc limit 1`);
    assert(log.includes("qa_refuse"), `device_events: ${log}`);
    return `logged: ${log.slice(0, 80)}`;
  } finally {
    await sql(`alter table public.devices drop constraint qa_refuse`);
  }
});

// ====================================================== NFC registration ==
section("NFC card registration window");
await check("start_card_registration opens the window; the box sees card_registration_open", async () => {
  must(await A.app.rpc("start_card_registration", { p_device: a.device_id }), "start");
  eq((await deviceSync("MB-QA01", a.device_secret)).body.device.card_registration_open, true, "open");
});
await check("an unknown card read during the window becomes a card (UID normalised); the window closes", async () => {
  const r = await deviceSync("MB-QA01", a.device_secret, [{ type: "card_read", uid: "04a35b1c" }, { type: "card_read", uid: "04-11-22-33" }]);
  eq(r.body.report.cards_created.map((c: { uid: string }) => c.uid), ["04:A3:5B:1C"], "created");
  eq(r.body.device.card_registration_open, false, "window closed");
  eq(r.body.cards.map((c: { uid: string }) => c.uid), ["04:A3:5B:1C"], "cards sent down");
});
await check("a card read with the window closed creates nothing", async () => {
  eq((await deviceSync("MB-QA01", a.device_secret, [{ type: "card_read", uid: "04:99:88:77" }])).body.report.cards_created, [], "created");
});

// ============================================================ claim rules ==
section("claiming and re-linking a box");
await freshSerial("MB-QA03");
await check("another family can't claim a claimed box (already_claimed)", async () => {
  const r = await B.app.rpc("claim_device", { p_family: B.familyId, p_serial: "MB-QA01", p_claim_code: "CLAIM-QA01", p_profile: B.profileId, p_name: "x" });
  assert(r.error?.message.includes("already_claimed"), JSON.stringify(r.error));
});
await check("a wrong claim code is refused (invalid_claim_code)", async () => {
  const r = await B.app.rpc("claim_device", { p_family: B.familyId, p_serial: "MB-QA03", p_claim_code: "WRONG", p_profile: B.profileId, p_name: "x" });
  assert(r.error?.message.includes("invalid_claim_code"), JSON.stringify(r.error));
});
await check("claiming into a family you aren't in is refused (forbidden)", async () => {
  const r = await B.app.rpc("claim_device", { p_family: A.familyId, p_serial: "MB-QA03", p_claim_code: "CLAIM-QA03", p_profile: A.profileId, p_name: "x" });
  assert(r.error?.message.includes("forbidden"), JSON.stringify(r.error));
});
await check("re-link by the owning family: new secret, old one 401, delivered→pending, library sent again", async () => {
  const m = await sendMessage(A, a.device_id, "delivered before reset");
  const song = await addSong(A, "On the box before reset");
  await sendToBox(A, a.device_id, song.id);
  await deviceSync("MB-QA01", a.device_secret, [{ type: "message_delivered", message_id: m.id }, { type: "audio_stored", audio_id: song.id }]);
  eq((await messageStatus(A, m.id))?.status, "delivered", "before");
  const again = await claim(A, "MB-QA01");
  eq([again.relinked, again.device_id], [true, a.device_id], "relinked, same id");
  eq((await deviceSync("MB-QA01", a.device_secret)).status, 401, "old secret");
  const r = await deviceSync("MB-QA01", again.device_secret);
  assert(r.body.messages.some((x: { id: string }) => x.id === m.id), "message not sent again");
  assert(r.body.downloads.some((x: { audio_id: string }) => x.audio_id === song.id), "song not sent again");
  eq((await messageStatus(A, m.id))?.status, "pending", "message after re-link");
  eq((await onDevice(A, a.device_id, song.id))?.state, "not_on_device", "song after re-link");
  a.device_secret = again.device_secret;
});
await check("two phones re-linking at once: both get an answer, only the last secret works", async () => {
  const [x, y] = await Promise.all([claim(A, "MB-QA01"), claim(A, "MB-QA01")]);
  const sx = (await deviceSync("MB-QA01", x.device_secret)).status, sy = (await deviceSync("MB-QA01", y.device_secret)).status;
  assert([sx, sy].sort().join() === "200,401", `x ${sx}, y ${sy}`);
  a.device_secret = sx === 200 ? x.device_secret : y.device_secret;
});

// ============================================================== messages ==
section("messages, expiry and what the box may keep");
await check("a scheduled message is still sent to the box at once (the box holds it until due)", async () => {
  const when = new Date(Date.now() + 3600_000).toISOString();
  const m = await sendMessage(A, a.device_id, "later", { scheduled_for: when });
  const x = (await deviceSync("MB-QA01", a.device_secret)).body.messages.find((y: { id: string }) => y.id === m.id);
  assert(x && Date.parse(x.scheduled_for) === Date.parse(when), JSON.stringify(x));
});
await check("a message longer than 5 min is refused (the app clamps to 300000 ms)", async () => {
  const r = await A.app.from("messages").insert({ family_id: A.familyId, device_id: a.device_id, title: "too long", duration_ms: 300001 });
  assert(r.error, "accepted");
});
await check("played 25 h ago: the server deletes row and file, except when a card plays it", async () => {
  const plain = await sendMessage(A, a.device_id, "expire me");
  const card = must(await A.app.from("nfc_cards").insert({ family_id: A.familyId, device_id: a.device_id, uid: "04:CA:FE:01", name: "Keep", mode: "direct" }).select().single(), "card") as { id: string };
  const kept = await sendMessage(A, a.device_id, "keep me", { nfc_card_id: card.id });
  await deviceSync("MB-QA01", a.device_secret, [plain, kept].map((m) => ({ type: "message_played", message_id: m.id })));
  await sql(`update public.messages set played_at = now() - interval '25 hours' where id in ('${plain.id}', '${kept.id}')`);
  await deviceSync("MB-QA01", a.device_secret);
  eq(await sql(`select count(*) from public.messages where id = '${plain.id}'`), "0", "plain row");
  eq(await sql(`select count(*) from storage.objects where name = '${plain.path}'`), "0", "plain file");
  eq(await sql(`select count(*) from public.messages where id = '${kept.id}'`), "1", "card-linked row");
});
await check("keep: a message the family deletes after delivery leaves keep.messages (the box deletes it)", async () => {
  const stays = await sendMessage(A, a.device_id, "stays");
  const gone = await sendMessage(A, a.device_id, "oops, wrong box");
  await deviceSync("MB-QA01", a.device_secret, [stays, gone].map((m) => ({ type: "message_delivered", message_id: m.id })));
  let keep = (await deviceSync("MB-QA01", a.device_secret)).body.keep.messages as string[];
  assert(keep.includes(stays.id) && keep.includes(gone.id), "both kept while they exist");
  must(await A.app.from("messages").delete().eq("id", gone.id), "delete");
  keep = (await deviceSync("MB-QA01", a.device_secret)).body.keep.messages;
  eq([keep.includes(stays.id), keep.includes(gone.id)], [true, false], "kept: stays, gone");
});
await check("keep: a song removed from the box, or deleted, leaves keep.audio", async () => {
  const one = await addSong(A, "remove from box"), two = await addSong(A, "delete it"), three = await addSong(A, "stays on the box");
  for (const s of [one, two, three]) await sendToBox(A, a.device_id, s.id);
  await deviceSync("MB-QA01", a.device_secret, [one, two, three].map((s) => ({ type: "audio_stored", audio_id: s.id })));
  must(await A.app.from("device_audio").delete().eq("device_id", a.device_id).eq("audio_id", one.id), "remove from box");
  must(await A.app.from("audio_items").delete().eq("id", two.id), "delete song");
  const keep = (await deviceSync("MB-QA01", a.device_secret)).body.keep.audio as string[];
  eq([keep.includes(one.id), keep.includes(two.id), keep.includes(three.id)], [false, false, true], "kept: removed, deleted, stays");
});

// ============================================================== removing ==
section("removing a box from the family (remove_device)");
await freshSerial("MB-QA04");
await check("a family member who isn't an administrator can't remove it (forbidden)", async () => {
  const c = await claim(A, "MB-QA04");
  const email = newEmail("member");
  const inv = must(await A.app.from("invitations").insert({ family_id: A.familyId, email, role: "family" }).select("token").single(), "invite") as { token: string };
  const member = client();
  must(await member.auth.signUp({ email, password: "qa-password-1" }), "member sign up");
  must(await member.rpc("accept_invitation", { p_token: inv.token, p_display_name: "Carlos" }), "accept");
  const r = await member.rpc("remove_device", { p_device: c.device_id });
  assert(r.error?.message.includes("forbidden"), JSON.stringify(r.error));
  const other = await B.app.rpc("remove_device", { p_device: c.device_id });
  assert(other.error?.message.includes("forbidden"), `another family: ${JSON.stringify(other.error)}`);
  eq(await sql(`select count(*) from public.devices where id = '${c.device_id}'`), "1", "still there");
});
await check("an administrator removes it: box, settings and messages go; the files to delete come back", async () => {
  const id = await sql(`select id from public.devices where serial = 'MB-QA04'`);
  const m = await sendMessage(A, id, "goes with the box");
  const paths = must(await A.app.rpc("remove_device", { p_device: id }), "remove_device") as string[];
  eq(paths, [m.path], "audio files returned");
  must(await A.app.storage.from("audio").remove(paths), "delete files (what the app does next)");
  eq(await sql(`select (select count(*) from public.devices where id = '${id}') + (select count(*) from public.messages where id = '${m.id}')
                     + (select count(*) from public.box_settings where device_id = '${id}') + (select count(*) from storage.objects where name = '${m.path}')`), "0", "rows and file left");
});
await check("removing it twice says device_not_found (the app: 'already removed')", async () => {
  const r = await A.app.rpc("remove_device", { p_device: crypto.randomUUID() });
  assert(r.error?.message.includes("device_not_found"), JSON.stringify(r.error));
});
await check("the removed box's next sync gets 401 invalid_device_credentials; another family can claim it", async () => {
  const c = await claim(A, "MB-QA04");
  must(await A.app.rpc("remove_device", { p_device: c.device_id }), "remove");
  const r = await deviceSync("MB-QA04", c.device_secret);
  eq([r.status, r.body.error], [401, "invalid_device_credentials"], "box sync");
  const theirs = await claim(B, "MB-QA04");
  eq([theirs.relinked, (await deviceSync("MB-QA04", theirs.device_secret)).status], [false, 200], "new family: relinked, sync");
});

// ============================================================== storage ==
section("storage rules the app relies on");
const okTypes: [string, string][] = [["mp3", "audio/mpeg"], ["m4a", "audio/mp4"], ["aac", "audio/aac"], ["wav", "audio/wav"], ["ogg", "audio/ogg"], ["flac", "audio/flac"]];
await check("every content type the app sends (supportedAudioTypes, recordings) is accepted by the bucket", async () => {
  for (const [ext, type] of okTypes) {
    const r = await A.app.storage.from("audio").upload(`${A.familyId}/library/t-${ext}.${ext}`, audioBytes(64), { contentType: type });
    assert(!r.error, `${ext} (${type}): ${JSON.stringify(r.error)}`);
  }
});
await check("other content types are refused", async () => {
  const r = await A.app.storage.from("audio").upload(`${A.familyId}/library/x.bin`, audioBytes(64), { contentType: "application/octet-stream" });
  assert(r.error, "accepted");
});
await check("files over 50 MB are refused", async () => {
  const r = await A.app.storage.from("audio").upload(`${A.familyId}/library/big.mp3`, new Uint8Array(50 * 1024 * 1024 + 1024), { contentType: "audio/mpeg" });
  assert(r.error, "accepted");
});
await check("another family can't read or write family A's folder", async () => {
  const w = await B.app.storage.from("audio").upload(`${A.familyId}/messages/intruder.m4a`, audioBytes(64), { contentType: "audio/mp4" });
  const l = await B.app.storage.from("audio").list(`${A.familyId}/library`);
  assert(w.error && (l.data ?? []).length === 0, `write ${JSON.stringify(w.error)}, list ${(l.data ?? []).length}`);
});

// ============================================================== realtime ==
section("realtime: what the app's watch() receives");
/** Subscribes like SupabaseBackend.watch. Postgres changes go live a few
 * seconds after SUBSCRIBED (and changes made just before can still arrive),
 * so [canary] makes a change carrying a fresh marker until that one arrives. */
async function listen(f: typeof A, bindings: [string, string, string | undefined][], canary: (marker: string) => Promise<unknown>) {
  const token = (await f.app.auth.getSession()).data.session!.access_token;
  const rt = client();
  await rt.realtime.setAuth(token);
  const got: string[] = [], raw: string[] = [];
  let ch = rt.channel(`qa-${crypto.randomUUID()}`);
  for (const [table, event, filter] of bindings) {
    // deno-lint-ignore no-explicit-any
    ch = ch.on("postgres_changes" as any, { event, schema: "public", table, ...(filter ? { filter } : {}) }, (p: Json) => {
      raw.push(JSON.stringify(p.new ?? {}));
      got.push(`${table}:${p.eventType}:${p.new?.status ?? p.new?.state ?? ""}:${p.new?.id ?? p.old?.id ?? ""}`);
    });
  }
  await new Promise<void>((res, rej) => ch.subscribe((s, e) => s === "SUBSCRIBED" ? res() : (s === "CHANNEL_ERROR" || s === "TIMED_OUT") && rej(new Error(`${s} ${e}`))));
  await until("realtime delivering changes", 30, async () => {
    const marker = `canary-${crypto.randomUUID().slice(0, 8)}`;
    await canary(marker);
    await sleep(1000);
    return raw.some((r) => r.includes(marker));
  });
  await sleep(300);
  got.length = 0;
  return { got, close: () => rt.removeAllChannels() };
}
const has = (got: string[], want: string) => got.some((g) => g.startsWith(want) || g.endsWith(want));
const fam = `family_id=eq.${A.familyId}`;
const touch = (marker: string) => sql(`update public.devices set wifi_name = '${marker}' where id = '${a.device_id}'`);
await check("the family's app hears Delivered / Played, box presence, new cards and on-the-box progress live", async () => {
  const l = await listen(A, [["messages", "*", fam], ["devices", "*", fam], ["nfc_cards", "*", fam], ["device_audio", "*", undefined]], touch);
  const m = await sendMessage(A, a.device_id, "live");
  const song = await addSong(A, "live song");
  await sendToBox(A, a.device_id, song.id);
  must(await A.app.rpc("start_card_registration", { p_device: a.device_id }), "start");
  await deviceSync("MB-QA01", a.device_secret, [
    { type: "message_delivered", message_id: m.id },
    { type: "message_played", message_id: m.id },
    { type: "audio_progress", audio_id: song.id, progress: 0.4 },
    { type: "audio_stored", audio_id: song.id },
    { type: "card_read", uid: "04:AB:CD:EF" },
  ]);
  const want = ["messages:INSERT:uploaded", "messages:UPDATE:delivered", "messages:UPDATE:played", "devices:UPDATE:", "nfc_cards:INSERT:", "device_audio:UPDATE:downloading", "device_audio:UPDATE:on_device"];
  await until(`events ${want.join(", ")} (got ${l.got.join(", ")})`, 15, async () => want.every((w) => has(l.got, w)));
  await l.close();
  return `${l.got.length} events`;
});
await check("deletes reach the app's unfiltered DELETE bindings with the row's id: family delete, server expiry, remove_device", async () => {
  // A family filter never matches a deletion (the row is gone), so the app
  // listens to deletions unfiltered; this binding layout is SupabaseBackend.watch's.
  const l = await listen(A, [["messages", "*", fam], ["devices", "*", fam], ["messages", "DELETE", undefined], ["devices", "DELETE", undefined]], touch);
  const byFamily = await sendMessage(A, a.device_id, "deleted by the family");
  const expired = await sendMessage(A, a.device_id, "expires");
  must(await A.app.from("messages").delete().eq("id", byFamily.id), "delete");
  await deviceSync("MB-QA01", a.device_secret, [{ type: "message_played", message_id: expired.id }]);
  await sql(`update public.messages set played_at = now() - interval '25 hours' where id = '${expired.id}'`);
  await deviceSync("MB-QA01", a.device_secret);
  await freshSerial("MB-QA05");
  const c = await claim(A, "MB-QA05");
  must(await A.app.rpc("remove_device", { p_device: c.device_id }), "remove");
  const want = [`messages:DELETE::${byFamily.id}`, `messages:DELETE::${expired.id}`, `devices:DELETE::${c.device_id}`];
  await until(`events ${want.join(", ")} (got ${l.got.join(", ")})`, 15, async () => want.every((w) => l.got.includes(w)));
  await l.close();
});
await check("another family's app hears none of it (RLS on realtime, incl. the unfiltered device_audio channel)", async () => {
  const l = await listen(B, [["device_audio", "*", undefined], ["messages", "*", undefined]], (marker) => sendMessage(B, b.device_id, marker));
  const m = await sendMessage(A, a.device_id, "private");
  const song = await addSong(A, "private song");
  await sendToBox(A, a.device_id, song.id);
  await deviceSync("MB-QA01", a.device_secret, [{ type: "message_delivered", message_id: m.id }, { type: "audio_stored", audio_id: song.id }]);
  await sleep(3000);
  await l.close();
  const leaked = l.got.filter((g) => g.includes(m.id) || g.includes("device_audio"));
  assert(leaked.length === 0, `family B received: ${leaked.join(", ")}`);
});

// ====================================================== invitations (fn) ==
section("send-invitation Edge Function");
await check("without a user JWT the function is refused", async () => {
  const r = await fetch(`${API}/functions/v1/send-invitation`, { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
  eq(r.status, 401, "status");
  await r.body?.cancel();
});
await check("an admin's invitation is processed; another family can't create one", async () => {
  const inv = must(await A.app.from("invitations").insert({ family_id: A.familyId, email: newEmail("invitee"), role: "family" }).select("id").single(), "invite") as { id: string };
  const r = await A.app.functions.invoke("send-invitation", { body: { invitation_id: inv.id } });
  const other = await B.app.from("invitations").insert({ family_id: A.familyId, email: "x@example.com", role: "family" });
  assert(!r.error, `function error ${r.error}`);
  assert(other.error, "family B could invite into A");
});

Deno.exit(summary());
