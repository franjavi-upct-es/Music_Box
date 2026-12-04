// Box behaviour against the real server, for both box implementations:
//   deno     = sandbox/box/main.ts (the reference virtual box; in the Docker
//              container run.sh starts, like sandbox/compose.yaml)
//   firmware = arduino/ESP32MusicBox's box logic (sandbox/firmware, built by run.sh)
//
//   deno run -A sandbox/qa/boxes.ts                 (sandbox/qa/run.sh test runs it)
//   ONLY=firmware,storage deno run -A sandbox/qa/boxes.ts
//
// Parts: deno, firmware (the journeys), extras (firmware only), download
// (a song deleted while the box downloads it), gateway (a 401 that isn't
// device-sync's), storage (a box with the ESP32's 1.9 MB of storage).
import {
  addSong,
  API,
  assert,
  Box,
  BoxKind,
  check,
  claim,
  deviceSync,
  eq,
  Family,
  freshSerial,
  messageStatus,
  must,
  newFamily,
  onDevice,
  proxy,
  section,
  sendMessage,
  sendToBox,
  sleep,
  sql,
  startBox,
  stopAll,
  summary,
  SYNC,
  until,
} from "./lib.ts";

const ONLY = Deno.env.get("ONLY")?.split(",");
const want = (k: string) => !ONLY || ONLY.includes(k);
/** The Deno box in Docker (run.sh up); started as a local process when it isn't running. */
const DENO_URL = Deno.env.get("DENO_BOX_URL") ?? "http://127.0.0.1:19080";

const st = (box: Box) => box.state();
async function logLines(box: Box): Promise<string[]> {
  return ((await st(box)).log ?? []).map((l: { text?: string } | string) => (typeof l === "string" ? l : l.text ?? ""));
}
/** Boxes of the part running now, stopped when it ends. */
const stops: (() => void)[] = [];
function stopParts() {
  for (const stop of stops.splice(0)) {
    try {
      stop();
    } catch { /* already gone */ }
  }
}
const syncOk = async (box: Box) => (await st(box)).last_sync?.ok === true;
const status = async (f: Family, id: string) => (await messageStatus(f, id))?.status;
async function noRejected(deviceId: string) {
  const r = await sql(`select coalesce(string_agg(payload->>'error', ' | '), '') from public.device_events where device_id = '${deviceId}' and kind = 'rejected'`);
  assert(r === "", `the server rejected events from this box: ${r}`);
}

// ======================================================= shared journeys ==
async function journeys(box: Box, serial: string) {
  const tag = `${box.kind} ${serial}`;
  section(`${tag}: setup over the Bluetooth stand-in`);
  await freshSerial(serial);
  await box.reset();
  const F = await newFamily(box.kind);
  let c!: { device_id: string; device_secret: string };

  await check("identity is unreadable until the physical confirmation; advert says 'not in a family'", async () => {
    await box.pairMode();
    const adv = await box.req("/ble/advert");
    eq([adv.status, adv.claimed, adv.name], [200, false, `Music Box ${serial}`], "advert");
    eq((await box.req("/ble/identity")).status, 403, "identity before confirm");
    eq((await box.provision({ ssid: "x", password: "long-enough" })).status, 403, "provision before confirm");
    await box.press();
    eq((await box.req("/ble/confirm")).confirmed, true, "confirm");
    eq((await box.req("/ble/identity")).claim_code, serial.replace("MB-", "CLAIM-"), "claim code");
  });
  c = await claim(F, serial);
  await check("a wrong Wi-Fi password gives 0xE1 and the app can retry without pairing again", async () => {
    await box.provision({ ssid: "Casa_Maria", password: "short" });
    eq(await box.waitFinal(), 0xe1, "status");
    eq((await st(box)).pairing.active, true, "still pairing");
  });
  await check("credentials for another box's serial are refused with 0xE3", async () => {
    await box.provision({ ssid: "Casa_Maria", password: "long-enough", api_url: SYNC, serial: "MB-OTHER", secret: c.device_secret });
    eq(await box.waitFinal(), 0xe3, "status");
  });
  await check("a secret the server doesn't know: first sync 401 → 0xE3, nothing kept", async () => {
    await box.provision({ ssid: "Casa_Maria", password: "long-enough", api_url: SYNC, serial, secret: "f".repeat(64) });
    eq(await box.waitFinal(), 0xe3, "status");
    eq((await st(box)).cloud, null, "cloud link after a rejected secret");
  });
  await check("after 0xE3 the app can retry at once ('Try again in a moment'): still pairing and confirmed", async () => {
    const s = await st(box);
    eq([s.pairing.active, s.pairing.confirmed], [true, true], "pairing active, confirmed");
  });
  await check("a server address that doesn't answer device-sync: 0xE2", async () => {
    await box.provision({ ssid: "Casa_Maria", password: "long-enough", api_url: `${API}/functions/v1/nope`, serial, secret: c.device_secret });
    eq(await box.waitFinal(), 0xe2, "status");
  });
  await check("then the real credentials: status 5, box linked and seen online by the server", async () => {
    const s = await st(box);
    if (!s.pairing.active || !s.pairing.confirmed) {
      await box.pairMode();
      await box.press();
    }
    await box.provision({ ssid: "Casa_Maria", password: "long-enough", api_url: SYNC, serial, secret: c.device_secret });
    eq(await box.waitFinal(), 5, "status");
    const d = must(await F.app.from("devices").select("last_seen_at, software_version, wifi_name").eq("id", c.device_id).single(), "device") as Record<string, string>;
    assert(Date.now() - Date.parse(d.last_seen_at) < 30_000, `last seen ${d.last_seen_at}`);
    await until("pairing ends after setup", 8, async () => !(await st(box)).pairing.active);
    return `fw ${d.software_version}, wifi ${d.wifi_name}`;
  });

  section(`${tag}: what the family changes reaches the box`);
  await check("settings, dial, routines and cards arrive on the next sync", async () => {
    must(await F.app.from("box_settings").update({ max_volume: 40, quiet_hours: false, playback_order: "shuffle" }).eq("device_id", c.device_id), "settings");
    must(await F.app.from("dial_positions").update({ label: "Boleros" }).eq("device_id", c.device_id).eq("position", 0), "dial");
    must(await F.app.from("routines").insert({ family_id: F.familyId, device_id: c.device_id, name: "Morning", minute_of_day: 540, weekdays: [1, 2, 3, 4, 5], content_kind: "category", content_label: "Music", duration_min: 30 }), "routine");
    must(await F.app.from("nfc_cards").insert({ family_id: F.familyId, device_id: c.device_id, uid: "04:10:20:30", name: "Blue", mode: "category", category: "music" }), "card");
    await box.sync();
    const s = await st(box);
    eq([s.settings.max_volume, s.settings.quiet_hours, s.settings.playback_order], [40, false, "shuffle"], "settings on the box");
    assert(s.dial[0].label === "Boleros", `dial ${JSON.stringify(s.dial[0])}`);
    eq(s.routines.map((r: { name?: string; content_label?: string }) => r.name ?? r.content_label), ["Morning"], "routines");
    eq(s.cards.map((x: { uid: string }) => x.uid), ["04:10:20:30"], "cards");
  });

  section(`${tag}: messages and library`);
  await check("a message reaches the box (Delivered), a press plays it (Played)", async () => {
    const m = await sendMessage(F, c.device_id, "Hola mamá");
    await until("Delivered", 30, async () => (await status(F, m.id)) === "delivered");
    await box.press();
    await until("Played", 30, async () => (await status(F, m.id)) === "played");
  });
  await check("a message the family deletes after delivery is deleted on the box too", async () => {
    const m = await sendMessage(F, c.device_id, "Sent by mistake");
    await until("Delivered", 30, async () => (await status(F, m.id)) === "delivered");
    assert((await box.messages()).includes(m.id), "not on the box");
    must(await F.app.from("messages").delete().eq("id", m.id), "delete");
    await box.sync();
    await until("gone from the box", 20, async () => !(await box.messages()).includes(m.id));
  });
  await check("a library item sent to the box is stored (on_device)", async () => {
    const song = await addSong(F, "Bésame mucho");
    await sendToBox(F, c.device_id, song.id);
    await until("on_device", 30, async () => (await onDevice(F, c.device_id, song.id))?.state === "on_device");
    assert((await box.library()).includes(song.id), "not in the box's library");
  });
  await check("'Remove from the box' and deleting a song both delete it on the box", async () => {
    const removed = await addSong(F, "Remove me from the box"), deleted = await addSong(F, "Delete me");
    for (const s of [removed, deleted]) await sendToBox(F, c.device_id, s.id);
    for (const s of [removed, deleted]) await until("on_device", 30, async () => (await onDevice(F, c.device_id, s.id))?.state === "on_device");
    must(await F.app.from("device_audio").delete().eq("device_id", c.device_id).eq("audio_id", removed.id), "remove from box");
    must(await F.app.from("audio_items").delete().eq("id", deleted.id), "delete song");
    await box.sync();
    await until("both gone from the box", 20, async () => {
      const lib = await box.library();
      return !lib.includes(removed.id) && !lib.includes(deleted.id);
    });
  });

  section(`${tag}: factory reset and re-linking`);
  await check("after a reset the box advertises 'not in a family'; pairing again re-links it with a new secret", async () => {
    const waiting = await sendMessage(F, c.device_id, "Delivered, not played");
    await until("Delivered", 30, async () => (await status(F, waiting.id)) === "delivered");
    const lib = await addSong(F, "Comes back after reset", { category: "memories", ext: "m4a", type: "audio/mp4" });
    await sendToBox(F, c.device_id, lib.id);
    await until("on_device", 30, async () => (await onDevice(F, c.device_id, lib.id))?.state === "on_device");
    const old = c.device_secret;
    await box.reset();
    await box.pairMode();
    eq((await box.req("/ble/advert")).claimed, false, "advert after reset");
    await box.press();
    const again = await claim(F, serial);
    eq([again.relinked, again.device_id], [true, c.device_id], "relinked");
    await box.provision({ ssid: "Casa_Maria", password: "long-enough", api_url: SYNC, serial, secret: again.device_secret });
    eq(await box.waitFinal(), 5, "status");
    eq((await deviceSync(serial, old)).status, 401, "old secret");
    await until("message delivered again", 30, async () => (await status(F, waiting.id)) === "delivered");
    await until("memory on the box again", 30, async () => (await onDevice(F, c.device_id, lib.id))?.state === "on_device");
    const s = await st(box);
    assert(s.messages.some((m: { id: string }) => m.id === waiting.id) && s.library.some((a: { audio_id: string }) => a.audio_id === lib.id), "box state");
    eq(s.settings.max_volume, 40, "settings kept by the server and sent again");
    c = again;
  });
  await check("'Pair again' on a linked box only changes the Wi-Fi (no secret sent); it keeps syncing", async () => {
    await box.pairMode();
    eq((await box.req("/ble/advert")).claimed, true, "advert");
    await box.press();
    await box.provision({ ssid: "New_Router", password: "long-enough" });
    eq(await box.waitFinal(), 5, "status");
    const r = await box.sync();
    const s = await st(box);
    assert(r.ok && s.cloud, `sync ${JSON.stringify(r)}`);
    eq(s.wifi, "New_Router", "wifi");
  });
  await check("the server rejected none of this box's events", () => noRejected(c.device_id));

  section(`${tag}: removed from the family`);
  await check("an administrator removes it in the app: the box forgets the family and waits in pairing mode", async () => {
    must(await F.app.rpc("remove_device", { p_device: c.device_id }), "remove_device");
    await box.sync();
    await until("pairing after removal", 20, async () => {
      const x = await st(box);
      return x.cloud === null && x.pairing.active;
    });
    eq((await box.req("/ble/advert")).claimed, false, "advert");
  });
  await check("another family can set it up straight away", async () => {
    const G = await newFamily(`${box.kind}-next`, "Bob");
    const g = await box.link(G, serial);
    const m = await sendMessage(G, g.device_id, "Hello from the new family");
    await until("Delivered", 30, async () => (await status(G, m.id)) === "delivered");
  });
}

// ======================================================= firmware extras ==
async function firmwareExtras() {
  section("firmware: volume, auto-play, scheduled messages, quiet hours, offline, power cuts");
  const port = 19086, serial = "MB-QA16";
  await freshSerial(serial);
  let { box, proc } = await startBox("firmware", "extras", port, serial, { AUTO_PLAY: "1" });
  stops.push(() => proc.kill("SIGKILL"));
  const F = await newFamily("fwx");
  const c = await box.link(F, serial);
  must(await F.app.from("box_settings").update({ quiet_hours: false, max_volume: 50 }).eq("device_id", c.device_id), "settings");
  await box.sync();
  const quiet = async (on: boolean) => {
    must(await F.app.from("box_settings").update({ quiet_hours: on, quiet_from: 0, quiet_to: 1439 }).eq("device_id", c.device_id), "quiet hours");
    await box.sync();
  };

  await check("the volume knob never goes above max_volume", async () => {
    await box.req("/knob", "POST", { value: 100 });
    await sleep(300);
    const s = await st(box);
    assert(s.host.volume_out <= 50, `volume_out ${s.host.volume_out}`);
    return `knob 100 % → output ${s.host.volume_out} (max 50)`;
  });
  await check("auto-play: a message plays the moment it arrives; Played reaches the server", async () => {
    const m = await sendMessage(F, c.device_id, "Auto");
    await until("Played", 40, async () => (await status(F, m.id)) === "played");
  });
  await check("a scheduled message waits on the box until its time, then plays", async () => {
    const when = new Date(Date.now() + 40_000);
    const m = await sendMessage(F, c.device_id, "At its time", { scheduled_for: when.toISOString() });
    await until("Delivered", 30, async () => (await status(F, m.id)) === "delivered");
    await sleep(Math.max(0, when.getTime() - Date.now() - 8000));
    eq(await status(F, m.id), "delivered", "not played before its time");
    await until("Played after its time", 40, async () => (await status(F, m.id)) === "played");
    const at = Date.parse((await messageStatus(F, m.id))!.played_at!);
    assert(at >= when.getTime() - 1500, `played at ${new Date(at).toISOString()}, due ${when.toISOString()}`);
  });
  await check("quiet hours hold new messages silently; they play when quiet hours end", async () => {
    await quiet(true);
    const m = await sendMessage(F, c.device_id, "During quiet hours");
    await until("Delivered", 30, async () => (await status(F, m.id)) === "delivered");
    await sleep(4000);
    eq(await status(F, m.id), "delivered", "played during quiet hours");
    await quiet(false);
    await until("Played after quiet hours", 30, async () => (await status(F, m.id)) === "played");
  });
  await check("a message played with no Wi-Fi is reported on reconnection with its real play time", async () => {
    await quiet(true); // so auto-play doesn't play it on arrival
    const m = await sendMessage(F, c.device_id, "Offline play");
    await until("Delivered", 30, async () => (await status(F, m.id)) === "delivered");
    await box.req("/wifi", "POST", { up: false });
    await sleep(1500);
    const playedAt = Date.now();
    await box.req(`/play/message/${m.id}`, "POST");
    await until("played on the box", 15, async () => (await st(box)).messages.find((x: { id: string }) => x.id === m.id)?.played);
    await sleep(12_000);
    eq(await status(F, m.id), "delivered", "server while the box is offline");
    await box.req("/wifi", "POST", { up: true });
    const s = await until("Played on reconnection", 30, async () => {
      const x = await messageStatus(F, m.id);
      return x?.status === "played" ? x : null;
    });
    const drift = Math.abs(Date.parse(s.played_at!) - playedAt);
    assert(drift < 6000, `played_at ${s.played_at} vs real ${new Date(playedAt).toISOString()}`);
    await quiet(false);
    return `played_at off by ${drift} ms`;
  });
  await check("a power cut keeps the box's link, content and pending events (state saved every 2 s)", async () => {
    await box.req("/wifi", "POST", { up: false });
    await box.req("/nfc/tap", "POST", { uid: "04:DE:AD:01" });
    await sleep(2600);
    const before = await st(box);
    proc.kill("SIGKILL");
    await sleep(500);
    ({ box, proc } = await startBox("firmware", "extras", port, serial, { AUTO_PLAY: "1" }, { wipe: false }));
    stops.push(() => proc.kill("SIGKILL"));
    const after = await st(box);
    eq([!!after.cloud, after.messages.length, after.library.length], [true, before.messages.length, before.library.length], "link/messages/library");
    assert(after.queue.some((e: { type: string; uid?: string }) => e.type === "card_read" && e.uid === "04:DE:AD:01"), `queue after restart ${JSON.stringify(after.queue)}`);
    await box.req("/wifi", "POST", { up: true });
    await until("queue sent", 20, async () => (await st(box)).queued_events === 0);
  });
  await check("the server rejected none of this box's events", () => noRejected(c.device_id));
  stopParts();
}

// ========================================= a song deleted mid-download ==
// The family deletes a song while the box is still downloading it (slow
// Wi-Fi). The box then reports audio_stored for a song that no longer exists:
// that used to fail every later sync with HTTP 500, so the box looked offline
// for good. Now the event is skipped, the box deletes the song (it isn't in
// "keep" any more) and carries on.
async function deletedWhileDownloading(kind: BoxKind) {
  section(`${kind}: the family deletes a song while the box is downloading it (slow Wi-Fi)`);
  const port = kind === "deno" ? 19083 : 19085, serial = kind === "deno" ? "MB-QA13" : "MB-QA15";
  let active = 0;
  const slow = proxy(port + 20, async (req, u) => {
    if (!u.pathname.startsWith("/storage/v1/object/sign/")) return null;
    const up = await fetch(API + u.pathname + u.search, { headers: req.headers });
    const data = new Uint8Array(await up.arrayBuffer());
    active++;
    let i = 0;
    const chunk = 10_000; // 100 KB/s
    const body = new ReadableStream<Uint8Array>({
      async pull(c) {
        if (i >= data.length) {
          active--;
          c.close();
          return;
        }
        await sleep(100);
        c.enqueue(data.slice(i, i + chunk));
        i += chunk;
      },
    });
    const h = new Headers(up.headers);
    h.set("content-length", String(data.length));
    return new Response(body, { status: up.status, headers: h });
  });
  try {
    await freshSerial(serial);
    const { box, proc } = await startBox(kind, `download-${kind}`, port, serial, { CLOUD_URL: slow.url });
    stops.push(() => proc.kill("SIGKILL"));
    const F = await newFamily(`dl${kind}`);
    const c = await box.link(F, serial, `${slow.url}/functions/v1/device-sync`);
    await check("the box finishes, the server skips the event, the box deletes the song and keeps syncing", async () => {
      const song = await addSong(F, "Big song", { bytes: new Uint8Array(1_000_000) });
      await sendToBox(F, c.device_id, song.id);
      box.sync(); // the Deno box downloads inside its sync: don't wait for it
      await until("download under way", 30, async () => active > 0);
      // What the app's "Delete" does (SupabaseBackend.deleteAudio): row first, then the file.
      must(await F.app.from("audio_items").delete().eq("id", song.id), "delete song");
      await F.app.storage.from("audio").remove([song.path]);
      await until("download finished", 40, async () => active === 0);
      const m = await sendMessage(F, c.device_id, "Can you hear me?");
      await until("the new message is delivered", 40, async () => (await status(F, m.id)) === "delivered");
      await until("the deleted song is gone from the box", 30, async () => !(await box.library()).includes(song.id));
      assert(await syncOk(box), `last sync: ${JSON.stringify((await st(box)).last_sync)}`);
      eq(await sql(`select count(*) from public.device_audio where device_id = '${c.device_id}'`), "0", "rows left on the server");
    });
    await check("the server rejected none of this box's events", () => noRejected(c.device_id));
  } finally {
    stopParts();
    slow.close();
  }
}

// ================================================ a 401 from the gateway ==
// device-sync deployed with JWT verification on (supabase functions deploy
// without --no-verify-jwt) answers every box with the gateway's 401. Boxes used
// to take any 401 as "removed from the family" and wiped their secret, so
// every box needed a new pairing. Now only device-sync's own
// invalid_device_credentials unlinks a box.
async function gateway401(kind: BoxKind) {
  section(`${kind}: device-sync answers the gateway's 401 for a while (JWT verification switched on)`);
  const port = kind === "deno" ? 19088 : 19089, serial = kind === "deno" ? "MB-QA18" : "MB-QA19";
  let broken = false;
  // send-invitation verifies JWTs, so the gateway refuses the box's call there
  // exactly as it would refuse a device-sync deployed with verification on.
  const gw = proxy(port + 20, (req, u) =>
    broken && u.pathname === "/functions/v1/device-sync"
      ? fetch(`${API}/functions/v1/send-invitation`, { method: req.method, headers: req.headers, body: req.body })
      : null
  );
  try {
    await freshSerial(serial);
    const { box, proc } = await startBox(kind, `gateway-${kind}`, port, serial, { CLOUD_URL: gw.url });
    stops.push(() => proc.kill("SIGKILL"));
    const F = await newFamily(`gw${kind}`);
    const c = await box.link(F, serial, `${gw.url}/functions/v1/device-sync`);
    await check("the box keeps its link while the gateway refuses it, and syncs again once it's fixed", async () => {
      broken = true;
      await box.sync();
      await until("the sync failed", 20, async () => (await st(box)).last_sync?.ok === false);
      await sleep(6000); // a few more attempts
      const s = await st(box);
      assert(s.cloud !== null && !s.pairing.active, `the box unlinked itself: cloud ${JSON.stringify(s.cloud)}, pairing ${s.pairing.active}`);
      broken = false;
      await box.sync();
      await until("syncing again", 30, () => syncOk(box));
      const m = await sendMessage(F, c.device_id, "After the redeploy");
      await until("Delivered", 30, async () => (await status(F, m.id)) === "delivered");
      return `while refused: "${String(s.last_sync?.error ?? "").slice(0, 70)}"`;
    });
  } finally {
    stopParts();
    gw.close();
  }
}

// ========================================== the ESP32's 1.9 MB of storage ==
// The ESP32 keeps audio in a 1,966,080-byte LittleFS partition. Library
// downloads leave 512 KB for family messages, anything that can't fit is
// skipped (device-sync gives each file's size), and "keep" frees the space of
// songs the family removes.
async function storage(kind: BoxKind) {
  section(`${kind}: a box with the ESP32's storage (1,966,080 bytes)`);
  const port = kind === "deno" ? 19094 : 19093, serial = kind === "deno" ? "MB-QA24" : "MB-QA23";
  await freshSerial(serial);
  const { box, proc } = await startBox(kind, `storage-${kind}`, port, serial, { STORAGE_TOTAL_BYTES: "1966080" });
  stops.push(() => proc.kill("SIGKILL"));
  const F = await newFamily(`st${kind}`);
  const c = await box.link(F, serial);
  const songs: { id: string; path: string }[] = [];
  let waiting!: { id: string };
  await check("songs download until 512 KB are left for messages; the next one waits", async () => {
    for (let i = 1; i <= 4; i++) {
      const s = await addSong(F, `Song ${i}`, { bytes: new Uint8Array(450_000).fill(i) });
      await sendToBox(F, c.device_id, s.id);
      songs.push(s);
    }
    await until("three songs on the box", 40, async () => (await box.library()).length === 3);
    await sleep(6000);
    const lib = await box.library();
    eq(lib.length, 3, "songs on the box");
    waiting = songs.find((s) => !lib.includes(s.id))!;
    eq((await onDevice(F, c.device_id, waiting.id))?.state, "not_on_device", "the one left");
    const line = (await logLines(box)).find((t) => t.includes("no room"));
    assert(line, "no 'no room' line in the box log");
    return line;
  });
  await check("a family message still arrives on the full box", async () => {
    const m = await sendMessage(F, c.device_id, "Happy birthday, mum");
    await until("Delivered", 30, async () => (await status(F, m.id)) === "delivered");
  });
  await check("a song bigger than the whole box is never downloaded (and doesn't block the others)", async () => {
    const huge = await addSong(F, "Whole album", { bytes: new Uint8Array(2_500_000) });
    await sendToBox(F, c.device_id, huge.id);
    await sleep(12_000);
    eq((await onDevice(F, c.device_id, huge.id))?.state, "not_on_device", "state");
    assert(await syncOk(box), "sync failing");
    must(await F.app.from("device_audio").delete().eq("device_id", c.device_id).eq("audio_id", huge.id), "take it back");
  });
  await check("removing two songs frees their space; the waiting song then downloads", async () => {
    const removed = songs.filter((s) => s !== waiting).slice(0, 2);
    for (const s of removed) must(await F.app.from("device_audio").delete().eq("device_id", c.device_id).eq("audio_id", s.id), "remove from box");
    await box.sync();
    await until("the waiting song on the box", 40, async () => (await onDevice(F, c.device_id, waiting.id))?.state === "on_device");
    const lib = await box.library();
    eq([lib.includes(removed[0].id), lib.includes(removed[1].id), lib.includes(waiting.id)], [false, false, true], "removed, removed, waiting");
    const used = Number(await sql(`select storage_used_bytes from public.devices where id = '${c.device_id}'`));
    assert(used < 1_966_080 - 512 * 1024, `storage_used_bytes ${used}`);
    return `${used} bytes used`;
  });
  await check("the server rejected none of this box's events", () => noRejected(c.device_id));
  stopParts();
}

// ================================================================= run ==
try {
  if (want("deno")) {
    const box = new Box(DENO_URL, "deno");
    const serial: string | undefined = await box.state().then((s) => s.serial).catch(() => undefined);
    if (serial) {
      await journeys(box, serial);
    } else {
      console.log(`(no Deno box at ${DENO_URL}: starting one as a local process)`);
      await freshSerial("MB-QA10");
      const started = await startBox("deno", "deno", 19080, "MB-QA10");
      stops.push(() => started.proc.kill("SIGKILL"));
      await journeys(started.box, "MB-QA10");
      stopParts();
    }
  }
  if (want("firmware")) {
    await freshSerial("MB-QA11");
    const { box, proc } = await startBox("firmware", "firmware", 19081, "MB-QA11");
    stops.push(() => proc.kill("SIGKILL"));
    await journeys(box, "MB-QA11");
    stopParts();
  }
  if (want("extras")) await firmwareExtras();
  for (const kind of ["firmware", "deno"] as const) {
    if (want("download")) await deletedWhileDownloading(kind);
    if (want("gateway")) await gateway401(kind);
    if (want("storage")) await storage(kind);
  }
} finally {
  stopAll();
}
Deno.exit(summary());
