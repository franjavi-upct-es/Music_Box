// Music Box · Edge Function "send-invitation"
//
// Called by the app right after inserting a row in `invitations` (RLS already
// guarantees the caller may invite). Emails the person a link that opens the
// app with the invitation token; accepting runs public.accept_invitation().
//
// Request  POST /functions/v1/send-invitation   (Authorization: Bearer <user JWT>)
//   { "invitation_id": "<uuid>" }
// Response 200 { "sent": true } | 200 { "sent": false, "token": "<uuid>" } when
//          the address already has an account (the app then shares the link).

import { createClient } from "npm:@supabase/supabase-js@2";

const url = Deno.env.get("SUPABASE_URL")!;
const appLink = Deno.env.get("APP_INVITE_URL") ?? "musicbox://app/join";

Deno.serve(async (req) => {
    if (req.method !== "POST")
        return Response.json({ error: "method_not_allowed" }, { status: 405 });
    const authorization = req.headers.get("Authorization") ?? "";

    // Read the invitation *as the caller*: RLS returns it only to people who may invite.
    const asCaller = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
        global: { headers: { Authorization: authorization } },
        auth: { persistSession: false },
    });
    const { invitation_id } = await req.json().catch(() => ({}));
    const { data: invitation, error } = await asCaller
        .from("invitations")
        .select("email, token, accepted_at")
        .eq("id", invitation_id)
        .maybeSingle();
    if (error || !invitation)
        return Response.json({ error: "not_found" }, { status: 404 });
    if (invitation.accepted_at)
        return Response.json({ error: "already_accepted" }, { status: 409 });

    const admin = createClient(
        url,
        Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
        { auth: { persistSession: false } },
    );
    const redirectTo = `${appLink}?token=${invitation.token}`;
    const sent = await admin.auth.admin.inviteUserByEmail(invitation.email, {
        redirectTo,
    });
    if (!sent.error) return Response.json({ sent: true });

    // Existing account: no invite email from Auth; the app shares the link instead.
    return Response.json({ sent: false, token: invitation.token });
});
