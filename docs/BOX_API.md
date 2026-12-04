# Box contract (firmware) · Music Box

What the box firmware must implement to work with the app and the server. The
sources of truth are `lib/data/ble_provisioning.dart` (Bluetooth) and
`supabase/migrations/…03_rpc_and_device_api.sql` (server). The tests in
`supabase/tests` exercise this contract.

---

## 1. Principles

- **Offline first.** The box keeps everything it needs in its **SQLite**
  database (routines, cards, dial, settings, downloaded audio) and works without
  Internet. The server only synchronises.
- **No screen.** All configuration comes from the app, over Bluetooth (setup) or
  through the server (afterwards).
- **Its own credentials.** The box never has a user account. It authenticates
  with **serial number + secret**. The server generates the secret when the box
  is claimed, and the app hands it to the box over Bluetooth exactly once.
- **States only move forward.** _Delivered_ means "stored on the box"; _Played_
  means "played". The server ignores any step backwards.

## 2. Bluetooth Low Energy setup

### 2.1 Pairing mode

Hold the **two outer buttons together for 3 s** → the lights chase red → the box
advertises the setup service for 5 minutes. **Any button** then confirms that
someone is next to the box. (The ESP32 box: BT1 + BT3, then any mood button.
The virtual box in `sandbox/box`: Hold Stop or `/buttons/pair-combo`, then Play
or Stop.)

- **Advertised name:** `Music Box <serial>` (e.g. `Music Box MB-4F21`).
- **Manufacturer data** (provisional id `0xFFFF`): byte 0, bit 0 = `1` if the
  box already belongs to a family.
- **Security:** require **LE Secure Connections** (encrypted pairing). The
  `identity` and `provision` characteristics are only exposed over an encrypted
  link.

### 2.2 GATT service `6d750001-6d62-4f78-8000-00805f9b34fb`

| UUID (suffix) | Name      | Properties | Content                                                                                                                     |
| ------------- | --------- | ---------- | --------------------------------------------------------------------------------------------------------------------------- |
| `…0002…`      | identity  | read       | JSON `{"serial":"MB-4F21","claim_code":"…","fw":"1.4.2"}`. **Only after** physical confirmation; before that, a read error. |
| `…0003…`      | confirm   | notify     | `[0x01]` when _Play_ is pressed during pairing.                                                                             |
| `…0004…`      | wifi_scan | read       | JSON `[{"ssid":"Home","rssi":-52,"secure":true}, …]`                                                                        |
| `…0005…`      | provision | write      | JSON in chunks of (MTU−3) bytes; ends with the byte `0x04`.                                                                 |
| `…0006…`      | status    | notify     | One byte with progress or error (table 2.4).                                                                                |

### 2.3 `provision` message

```json
{
    "ssid": "Maria_Home",
    "password": "********",
    "api_url": "https://<ref>.supabase.co/functions/v1/device-sync",
    "serial": "MB-4F21",
    "secret": "<64 hex characters>"
}
```

For local Wi-Fi setup or a Wi-Fi change on an already linked box, the app sends only `ssid` and `password`. The firmware keeps any existing cloud credentials and returns status `5` when Wi-Fi setup succeeds.

### 2.4 `status` codes

| Code   | Meaning                                      | What the app shows                 |
| ------ | -------------------------------------------- | ---------------------------------- |
| `1`    | Receiving credentials                        | "Sending Wi-Fi details…"           |
| `2`    | Joining the Wi-Fi                            | "The box is joining the Wi-Fi"     |
| `3`    | First server call (`device-sync`)            | "Linking the box to your account"  |
| `4`    | Downloading initial settings                 | "Downloading the first settings"   |
| `5`    | Ready (lights chase green)                   | "Setup completed" screen           |
| `0xE1` | Wrong Wi-Fi password                         | Error and retry without re-pairing |
| `0xE2` | Wi-Fi without Internet                       | "Check the router"                 |
| `0xE3` | The server rejected the box (invalid secret) | "Try again in a moment"            |

### 2.5 Sequence in the app

1. Scan → pick a box → connect (and _bond_ on Android).
2. Subscribe to `confirm` → the user presses a button on the box → read `identity`.
3. The app calls `claim_device(family, serial, claim_code, profile, name)` and
   receives `device_secret`.
4. Read `wifi_scan` → the user picks a network → write `provision` → follow
   `status` until `5`.

**Re-linking after a factory reset.** A reset wipes the secret and the audio;
the box then advertises bit 0 = `0` again. The app runs the same sequence,
including `claim_device` and the full `provision` message: the server
recognises the serial as one of the caller's family's boxes, issues a **new**
secret (the old one stops working) and returns `"relinked": true`. Unplayed
messages and library downloads come back in the next `device-sync`. A box that
still has its credentials (bit 0 = `1`) only gets `ssid` + `password`.

## 3. Server synchronisation

### 3.1 Single endpoint

`POST {api_url}` (Edge Function `device-sync`, no JWT)

```json
{ "serial": "MB-4F21", "secret": "…", "events": [ … ] }
```

- **Frequency:** at boot, every **60 s** while there is a network, and right
  after any important event (playback, card read).
- **Presence:** the server considers the box online if it has called within the
  last **2 minutes**. There is no separate heartbeat.
- **Errors:** `401` with the body `{"error":"invalid_device_credentials"}` →
  the box was removed from its family or reset on the server: forget the link
  and go back to pairing mode. **Any other `401`** (the gateway in front of the
  function answers one if it is ever deployed with JWT checks on), `5xx` or a
  network error → keep the link and retry with exponential backoff (max 5 min).

### 3.2 Response (summary)

```json
{
  "server_time": "2026-11-17T09:30:00Z",
  "device": { "id": "…", "name": "Maria's Music Box", "card_registration_open": false },
  "settings": { "max_volume": 70, "spoken_hints": true, "quiet_hours": true, "quiet_from": 1320, "quiet_to": 480,
                "playback_order": "in_order", "missed_policy": "skip", "messages_first": true, "auto_updates": true },
  "dial": [ { "position": 0, "label": "Music", "kind": "category", "category": "music" }, … ],
  "routines": [ { "id": "…", "minute_of_day": 540, "weekdays": [1,2,3,4,5,6,7], "content_kind": "playlist",
                  "content_label": "Sunday mornings", "duration_min": 30, "missed_policy": "skip", "paused_until": null } ],
  "cards": [ { "id": "…", "uid": "04:A3:5B:1C", "mode": "direct", "content_label": "Sunday mornings", "category": null } ],
  "messages": [ { "id": "…", "title": "Hi Mum", "sender_name": "Anna", "duration_ms": 32000, "size_bytes": 25397,
                  "scheduled_for": null, "audio_url": "https://…signed…" } ],
  "downloads": [ { "audio_id": "…", "title": "Moon River", "category": "music", "size_bytes": 3145728,
                   "audio_url": "https://…signed…" } ],
  "keep": { "messages": [ "…", … ], "audio": [ "…", … ] },
  "report": { "accepted": 3, "rejected": 0, "cards_created": [] }
}
```

- The box **replaces** its local copy of settings, dial, routines and cards with
  the one received (idempotent).
- The signed URLs in `messages` and `downloads` expire after **1 hour**:
  download, then report with an event when finished.
- **Download from the address you reach `device-sync` at:** take the path and
  query of `audio_url` and put them on the origin of `api_url` (Storage is
  behind the same gateway). The server builds `audio_url` from the address the
  request came in on, or from the `PUBLIC_SUPABASE_URL` secret, but inside
  Docker the gateway can't tell (it reports its published port).
- **`keep`** lists every message and library item the box may hold. Delete
  anything else (the family deleted it, or removed it from this box), except
  what is playing right now: the next sync deletes that. A server without
  `keep` (older) means: delete nothing.
- **Storage:** `size_bytes` is the file's size (`null` if unknown). Library audio
  never takes the last **512 KB**, kept for family messages; messages may fill
  the storage up to the last 32 KB. Skip a download that doesn't fit instead of
  starting it; it is listed again on every sync and comes down once deleting
  something has made room.
- **`report`** answers the events: `rejected` counts events the server couldn't
  apply. They are dropped like accepted ones (logged on the server as
  `rejected` in `device_events`), so never resend them.
- Times (`minute_of_day`, `quiet_from/to`) are the **box's local time**. The
  time zone is set during setup (pending: a `timezone` field on `devices`).
- **`downloads` include files the family uploaded from their phones**, not only
  messages. Their format follows the extension at the end of the signed URL's
  path: `.mp3`, `.m4a`/`.aac` (AAC), `.wav`, `.ogg`/`.oga`/`.opus` (Vorbis or
  Opus), `.flac`. Files are at most **50 MB** and **2 hours** long. The firmware
  must decode all of them, or the app's list of accepted types
  (`supportedAudioTypes` in `lib/data/audio/picked_audio.dart`) must be narrowed
  to match.
- **`cards` may include cards the box has never seen.** Relatives can register a
  card by tapping it on their phone, even while the box is offline. When the box
  reads a UID, it looks it up in its local `cards` table first, whoever
  registered it.

### 3.2.1 NFC UID format

Both the box and the phone report a card's UID as **upper-case hex pairs
separated by colons**: `04:A3:5B:1C` (4, 7 or 10 bytes). The server normalises
whatever it receives (`public.normalize_uid`), so `04a35b1c` or `04-A3-5B-1C`
work too. The firmware should still send the canonical form, because it compares
UIDs against its local copy.

### 3.3 Events reported by the box

| `type`              | Fields                                                                       | Effect on the server                                                                                                |
| ------------------- | ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `heartbeat`         | `storage_used_bytes`, `storage_total_bytes`, `software_version`, `wifi_name` | Updates the box status                                                                                              |
| `message_delivered` | `message_id`                                                                 | _Uploaded/Pending_ → **Delivered** (audio stored)                                                                   |
| `message_played`    | `message_id`, `at`                                                           | → **Played**                                                                                                        |
| `audio_progress`    | `audio_id`, `progress` (0–1)                                                 | The app shows the %.                                                                                                |
| `audio_stored`      | `audio_id`                                                                   | Available offline (`on_device`)                                                                                     |
| `audio_removed`     | `audio_id`                                                                   | No longer on the box                                                                                                |
| `routine_ran`       | `routine_id`, `at`                                                           | "Last run" in the app                                                                                               |
| `card_read`         | `uid`                                                                        | If registration is open (2 min) and the card isn't registered yet (by the box or by a phone), creates an empty card |

Unknown events are ignored, so newer firmware versions don't break the server.
An event the server can't apply (an `audio_stored` for a song deleted while it
was downloading, a malformed value) is skipped and counted in
`report.rejected`; the rest of the batch still applies. `audio_stored` and
`audio_progress` only touch the family's own audio. With no network, the box
queues events and sends them in order when it reconnects.

### 3.4 Removing a box

An administrator removes a box in the app (Box settings → Remove this box from
the family, RPC `remove_device`). Its settings, routines, cards and messages
are deleted. On its next sync the box gets `401 invalid_device_credentials`,
forgets the family and waits in pairing mode; its claim code then works for
any family.

## 4. Behaviour rules on the box

- **Priorities** (spec §5): family message > NFC card > routine. If
  `messages_first` is on, a routine waits for a family message to finish.
- **Quiet hours:** no routines and no sounds. New messages wait until the
  morning.
- **Volume:** never above `max_volume`.
- **Missed routine:** `skip` = not played later; `play_late` = only within the
  following 30 min.
- **Card with no content or disabled:** a short, neutral sound, no spoken error.
- **Voice messages expire:** 24 hours after a family message is first played
  (the `at` of its `message_played` event), the box deletes its audio and its
  row, even while offline. Keep it if an NFC card plays it (the message's
  `nfc_card_id`, or a card with `content_kind: "message"` pointing at it).
  Unplayed messages never expire. The server deletes the same messages and
  their files on the next sync. Library items (Memories included) are kept.
- **Long press on the dial:** go back to the start. It never deletes or changes
  anything.
- **Wi-Fi lost:** keeps playing local content and retries every 60 s.
