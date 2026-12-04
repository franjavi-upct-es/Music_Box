// Music Box · Edge Function "device-sync"
//
// The single HTTPS endpoint the box calls (every 60 s while online, and right
// after boot). It applies the events the box reports, then returns everything
// the box must mirror locally, with short-lived signed URLs for audio files.
// It also deletes the box's voice messages played more than 24 h ago.
//
// Request  POST /functions/v1/device-sync
//   { "serial": "MB-4F21", "secret": "<64 hex>", "events": [ ... ] }
// Response 200 { ...device_sync payload, messages[].audio_url, downloads[].audio_url }
//          401 { "error": "invalid_device_credentials" }
//
// The box never holds a JWT: serial + secret are checked by the SQL functions.
// See docs/BOX_API.md for the full contract.
//
// Signed URLs point at the address the box itself used to reach this
// function (the gateway's X-Forwarded-* headers), or at PUBLIC_SUPABASE_URL
// when that secret is set. Storage signs them with SUPABASE_URL, which inside
// the stack is the internal gateway (http://kong:8000): no box can reach it.

import { createClient } from "npm:@supabase/supabase-js@2";

const SIGNED_URL_TTL_SECONDS = 60 * 60;

const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    {
        auth: { persistSession: false },
    },
);

type WithAudio = { audio_path?: string | null; audio_url?: string | null };

/** The origin the box reached the server at, e.g. http://192.168.1.20:54321. */
function publicOrigin(req: Request): string | null {
    const fixed = Deno.env.get("PUBLIC_SUPABASE_URL");
    if (fixed) return new URL(fixed).origin;
    const host = req.headers.get("x-forwarded-host");
    if (!host) return null;
    const proto = req.headers.get("x-forwarded-proto")?.split(",")[0].trim() || "http";
    const port = req.headers.get("x-forwarded-port")?.split(",")[0].trim();
    const defaultPort = port === (proto === "https" ? "443" : "80");
    const withPort = port && !defaultPort && !host.includes(":");
    return `${proto}://${host}${withPort ? `:${port}` : ""}`;
}

/** The same URL on another origin (path and query kept). */
function withOrigin(url: string | null, origin: string | null): string | null {
    if (!url || !origin) return url;
    const u = new URL(url);
    return origin + u.pathname + u.search;
}

async function sign<T extends WithAudio>(
    items: T[] | null | undefined,
    origin: string | null,
): Promise<T[]> {
    if (!items?.length) return [];
    return Promise.all(
        items.map(async (item) => {
            if (!item.audio_path) return { ...item, audio_url: null };
            const { data } = await admin.storage
                .from("audio")
                .createSignedUrl(item.audio_path, SIGNED_URL_TTL_SECONDS);
            return { ...item, audio_url: withOrigin(data?.signedUrl ?? null, origin) };
        }),
    );
}

Deno.serve(async (req) => {
    if (req.method !== "POST")
        return Response.json({ error: "method_not_allowed" }, { status: 405 });

    let body: { serial?: string; secret?: string; events?: unknown[] };
    try {
        body = await req.json();
    } catch {
        return Response.json({ error: "invalid_json" }, { status: 400 });
    }
    const { serial, secret, events = [] } = body;
    if (!serial || !secret)
        return Response.json({ error: "missing_credentials" }, { status: 400 });

    let report: unknown = null;
    if (events.length) {
        const r = await admin.rpc("device_report", {
            p_serial: serial,
            p_secret: secret,
            p_events: events,
        });
        if (r.error) return errorResponse(r.error.message);
        report = r.data;
    }

    // Voice messages expire 24 h after they're played: drop the rows, then
    // their files (Storage only deletes through its API). A failed cleanup
    // never blocks the sync; the next one retries.
    const purge = await admin.rpc("device_purge_expired_messages", {
        p_serial: serial,
        p_secret: secret,
    });
    if (purge.error) {
        if (purge.error.message.includes("invalid_device_credentials"))
            return errorResponse(purge.error.message);
        console.error("purge expired messages:", purge.error.message);
    } else if ((purge.data as string[] | null)?.length) {
        const { error } = await admin.storage
            .from("audio")
            .remove(purge.data as string[]);
        if (error) console.error("remove expired audio:", error.message);
    }

    const s = await admin.rpc("device_sync", {
        p_serial: serial,
        p_secret: secret,
    });
    if (s.error) return errorResponse(s.error.message);

    const payload = s.data as Record<string, unknown> & {
        messages?: WithAudio[];
        downloads?: WithAudio[];
    };
    const origin = publicOrigin(req);
    return Response.json({
        ...payload,
        report,
        messages: await sign(payload.messages, origin),
        downloads: await sign(payload.downloads, origin),
    });
});

function errorResponse(message: string) {
    const unauthorized = message.includes("invalid_device_credentials");
    return Response.json(
        { error: unauthorized ? "invalid_device_credentials" : "server_error" },
        { status: unauthorized ? 401 : 500 },
    );
}
