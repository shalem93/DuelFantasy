// supabase/functions/send-invite-push/index.ts
//
// Push "<inviter> invited you to <contest>" to every device the invitee has
// registered (device_tokens), deep-linking into that tournament's lineup
// builder: duelfantasy://contest?id=<tournament_id>.
//
// Called by the app right after it inserts a dfs_tournament_invites row.
// The caller's JWT identifies the inviter; the function re-checks that a
// pending invite from THIS user to the named invitee exists before sending
// anything, so nobody can push arbitrary text at another user.
//
// Deploy (JWT verification ON — the user's session token is required):
//   supabase functions deploy send-invite-push
//
// Secrets (Supabase → Edge Functions → Secrets):
//   APNS_TEAM_ID      Apple Developer team id (10 chars)
//   APNS_KEY_ID       Key id of the APNs auth key (.p8)
//   APNS_PRIVATE_KEY  The .p8 file contents (PEM, including BEGIN/END lines)
//   APNS_BUNDLE_ID    App bundle id (GameOn.GameOn7)
//
// POST { "tournament_id": "cfb-20260925-2000", "invitee_id": "<uuid>" }
//   → 200 { sent: n, failed: n }

// deno-lint-ignore-file no-explicit-any

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.0";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const APNS_TEAM_ID = Deno.env.get("APNS_TEAM_ID") ?? "";
const APNS_KEY_ID = Deno.env.get("APNS_KEY_ID") ?? "";
const APNS_PRIVATE_KEY = Deno.env.get("APNS_PRIVATE_KEY") ?? "";
const APNS_BUNDLE_ID = Deno.env.get("APNS_BUNDLE_ID") ?? "GameOn.GameOn7";

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

// ---- APNs provider token (ES256 JWT), cached for ~50 minutes ----------

let cachedJWT: { token: string; issuedAt: number } | null = null;

function base64url(bytes: Uint8Array | string): string {
  const raw = typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes;
  let s = "";
  for (const b of raw) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToPkcs8(pem: string): Uint8Array {
  const body = pem.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
  const bin = atob(body);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function apnsJWT(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedJWT && now - cachedJWT.issuedAt < 50 * 60) return cachedJWT.token;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToPkcs8(APNS_PRIVATE_KEY),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const header = base64url(JSON.stringify({ alg: "ES256", kid: APNS_KEY_ID }));
  const claims = base64url(JSON.stringify({ iss: APNS_TEAM_ID, iat: now }));
  const signingInput = `${header}.${claims}`;
  const sig = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(signingInput),
  );
  const token = `${signingInput}.${base64url(new Uint8Array(sig))}`;
  cachedJWT = { token, issuedAt: now };
  return token;
}

async function sendAPNs(
  deviceToken: string,
  environment: string,
  payload: unknown,
): Promise<{ ok: boolean; status: number; reason?: string; env: string }> {
  const hosts = environment === "sandbox"
    ? ["https://api.sandbox.push.apple.com", "https://api.push.apple.com"]
    : ["https://api.push.apple.com", "https://api.sandbox.push.apple.com"];
  const jwt = await apnsJWT();
  let last = { ok: false, status: 0, reason: "unsent", env: environment };
  for (const host of hosts) {
    const res = await fetch(`${host}/3/device/${deviceToken}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${jwt}`,
        "apns-topic": APNS_BUNDLE_ID,
        "apns-push-type": "alert",
        "apns-priority": "10",
        "content-type": "application/json",
      },
      body: JSON.stringify(payload),
    });
    const env = host.includes("sandbox") ? "sandbox" : "production";
    if (res.ok) return { ok: true, status: res.status, env };
    let reason = "";
    try {
      reason = ((await res.json()) as any)?.reason ?? "";
    } catch { /* no body */ }
    last = { ok: false, status: res.status, reason, env };
    // A token minted for the other environment → try the other host.
    if (reason !== "BadDeviceToken") break;
  }
  return last;
}

// ---- Handler ---------------------------------------------------------

serve(async (req: Request) => {
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 });
  if (!APNS_TEAM_ID || !APNS_KEY_ID || !APNS_PRIVATE_KEY) {
    return json(503, { error: "APNs secrets not configured" });
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  if (!authHeader.startsWith("Bearer ")) return json(401, { error: "Missing bearer token" });

  let tournamentID = "";
  let inviteeID = "";
  try {
    const body = await req.json();
    tournamentID = String(body.tournament_id ?? "").trim();
    inviteeID = String(body.invitee_id ?? "").trim();
  } catch {
    return json(400, { error: "Bad JSON" });
  }
  if (!tournamentID || !inviteeID) return json(400, { error: "tournament_id and invitee_id required" });

  // Who is calling? Resolve the user from THEIR token (anon key + header).
  const asUser = createClient(SUPABASE_URL, ANON_KEY, {
    global: { headers: { Authorization: authHeader } },
  });
  const { data: userData, error: userError } = await asUser.auth.getUser();
  const inviterID = userData?.user?.id;
  if (userError || !inviterID) return json(401, { error: "Invalid session" });
  if (inviterID === inviteeID) return json(400, { error: "Can't invite yourself" });

  const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY);

  // The invite row must exist from this inviter to this invitee.
  const { data: invite } = await admin
    .from("dfs_tournament_invites")
    .select("id, status")
    .eq("tournament_id", tournamentID)
    .eq("inviter_id", inviterID)
    .eq("invitee_id", inviteeID)
    .maybeSingle();
  if (!invite) return json(404, { error: "No such invite" });
  if (invite.status !== "pending") return json(200, { sent: 0, failed: 0, skipped: invite.status });

  const [{ data: inviter }, { data: tournament }, { data: tokens }] = await Promise.all([
    admin.from("profiles").select("username").eq("id", inviterID).maybeSingle(),
    admin.from("dfs_tournaments").select("title, league").eq("id", tournamentID).maybeSingle(),
    admin.from("device_tokens").select("token, environment").eq("user_id", inviteeID),
  ]);
  if (!tokens || tokens.length === 0) return json(200, { sent: 0, failed: 0, skipped: "no devices" });

  // "2000" → "2K", "10" → "10-Man"… from the id suffix, like the app's lobby.
  const sizeRaw = tournamentID.split("-").pop() ?? "";
  const sizeLabel = sizeRaw === "2000" ? "2K" : sizeRaw === "2" ? "H2H" : /^\d+$/.test(sizeRaw) ? `${sizeRaw}-Man` : "";
  // Name the game or slate, with the sport once ("NFL PIT @ NO · 2K",
  // "NFL Main Slate · 2K") — same as the app's invite card. Main-slate
  // titles ("NFL Grand Tournament") repeated the sport after the league.
  const sport = tournament?.league ?? "";
  const windowLabel = tournamentID.includes("-aft-") ? "Afternoon Only"
    : tournamentID.includes("-night-") ? "Night Only"
    : tournamentID.includes("-early-") ? "Early Only"
    : tournamentID.includes("-late-") ? "Late Night"
    : tournamentID.includes("-eve") ? "Evening" : null;
  let name: string;
  if (tournamentID.includes("-sg-")) {
    name = `${sport} ${tournament?.title ?? "Single Game"}`;
  } else if ((sport === "PGA" || sport === "NASCAR") && tournament?.title && tournament.title !== "Heads Up") {
    name = tournament.title.startsWith(sport) ? tournament.title : `${sport} ${tournament.title}`;
  } else {
    name = `${sport} ${windowLabel ?? "Main Slate"}`;
  }
  const title = tournament ? name.trim() : "a DFS contest";
  const who = inviter?.username ?? "A friend";

  const payload = {
    aps: {
      alert: {
        title: `${who} invited you to compete`,
        body: `${title}${sizeLabel ? ` · ${sizeLabel}` : ""} — build your lineup before lock.`,
      },
      sound: "default",
      badge: 1,
    },
    url: `duelfantasy://contest?id=${encodeURIComponent(tournamentID)}`,
    tournament_id: tournamentID,
    kind: "dfs_invite",
  };

  let sent = 0;
  let failed = 0;
  const dead: string[] = [];
  for (const row of tokens) {
    try {
      const result = await sendAPNs(row.token, row.environment ?? "production", payload);
      if (result.ok) {
        sent++;
        // Remember which host accepted it so the next push goes straight there.
        if (result.env !== row.environment) {
          await admin.from("device_tokens").update({ environment: result.env }).eq("token", row.token);
        }
      } else {
        failed++;
        console.error(`APNs ${result.status} ${result.reason} for ${row.token.slice(0, 8)}…`);
        if (result.status === 410 || result.reason === "Unregistered" || result.reason === "BadDeviceToken") {
          dead.push(row.token);
        }
      }
    } catch (e) {
      failed++;
      console.error("APNs send threw", e);
    }
  }
  if (dead.length > 0) {
    await admin.from("device_tokens").delete().in("token", dead);
  }
  return json(200, { sent, failed });
});
