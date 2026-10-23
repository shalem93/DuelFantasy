// supabase/functions/refresh-dk-positions/index.ts
//
// Pulls DraftKings' NBA positions ("PG/SF") from every classic + showdown
// draft group on DK's lobby into public.dk_player_positions. DK revises
// positions during the season, and its lobby only lists the next day or two
// of slates, so the table remembers every team's latest DK position.
// Newest draft group wins. The app nudges this on Best Ball pool loads;
// it throttles itself to one refresh per 2 hours.
//
// Deploy:
//   supabase functions deploy refresh-dk-positions --no-verify-jwt

// deno-lint-ignore-file no-explicit-any

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.0";

const THROTTLE_MS = 2 * 3600 * 1000;
const VALID = new Set(["PG", "SG", "SF", "PF", "C"]);
const TEAM: Record<string, string> = { WAS: "WSH", NY: "NYK", GS: "GSW", SA: "SAS", NO: "NOP", UTAH: "UTA", BRK: "BKN", PHO: "PHX" };

function nameKey(name: string): string {
  let n = name.normalize("NFKD").replace(/[̀-ͯ]/g, "");
  n = n.replace(/[.']/g, "").toLowerCase().split(/\s+/).filter(Boolean).join(" ");
  for (const s of [" iii", " jr", " sr", " ii", " iv"]) {
    if (n.endsWith(s)) { n = n.slice(0, -s.length).trim(); break; }
  }
  return n;
}
const teamKey = (t: string) => TEAM[t.toUpperCase()] ?? t.toUpperCase();
const validPosition = (p: string) => { const parts = p.split("/"); return parts.length <= 2 && parts.every((x) => VALID.has(x)); };

serve(async () => {
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  const { data: latest } = await supabase.from("dk_player_positions").select("updated_at")
    .eq("sport", "NBA").order("updated_at", { ascending: false }).limit(1);
  if (latest?.[0] && Date.now() - new Date(latest[0].updated_at).getTime() < THROTTLE_MS) {
    return new Response(JSON.stringify({ skipped: "throttled" }), { headers: { "Content-Type": "application/json" } });
  }

  const lobby = await fetch("https://www.draftkings.com/lobby/getcontests?sport=NBA").then((r) => r.json()).catch(() => null);
  const ids: number[] = (lobby?.DraftGroups ?? [])
    .filter((g: any) => (g.GameTypeId === 70 || g.GameTypeId === 81) && !String(g.ContestStartTimeSuffix ?? "").includes("WNBA"))
    .map((g: any) => g.DraftGroupId);

  const best = new Map<string, any>();
  await Promise.all(ids.map(async (id) => {
    const json = await fetch(`https://api.draftkings.com/draftgroups/v1/draftgroups/${id}/draftables`).then((r) => r.json()).catch(() => null);
    for (const d of json?.draftables ?? []) {
      if (!d.displayName || !d.teamAbbreviation || !validPosition(d.position ?? "")) continue;
      const row = { sport: "NBA", name_key: nameKey(d.displayName), team: teamKey(d.teamAbbreviation), display_name: d.displayName, position: d.position, dk_group_id: id };
      const key = `${row.name_key}|${row.team}`;
      if (!best.has(key) || best.get(key).dk_group_id < id) best.set(key, row);
    }
  }));
  if (best.size === 0) return new Response(JSON.stringify({ error: "no DK data" }), { status: 502 });

  // Never let an older draft group overwrite a newer one.
  const { data: existing } = await supabase.from("dk_player_positions").select("name_key,team,dk_group_id").eq("sport", "NBA").limit(5000);
  const have = new Map((existing ?? []).map((r: any) => [`${r.name_key}|${r.team}`, r.dk_group_id]));
  const now = new Date().toISOString();
  const rows = [...best.entries()].filter(([k, r]) => !have.has(k) || (have.get(k) ?? 0) <= r.dk_group_id).map(([, r]) => ({ ...r, updated_at: now }));
  const { error } = await supabase.from("dk_player_positions").upsert(rows, { onConflict: "sport,name_key,team" });
  if (error) return new Response(JSON.stringify({ error: error.message }), { status: 500 });
  return new Response(JSON.stringify({ groups: ids.length, upserted: rows.length }), { headers: { "Content-Type": "application/json" } });
});
