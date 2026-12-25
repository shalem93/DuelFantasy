import { type Scope, type Fact, paths, eligibleGames, etDay, mergeFacts, rotowireNBA, espnFacts, draftKingsFacts, signalsFor, materialKey, repairBots, footballOpportunity, officialGame, newsRoleFacts, nflDepthFacts } from './core.ts';
import { ncaamSeasonFacts } from './ncaam-season.ts';

const base = Deno.env.get('SUPABASE_URL')!;
const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const auth = { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' };
async function rest(path: string, method = 'GET', body?: unknown): Promise<any> {
  const response = await fetch(`${base}/rest/v1/${path}`, { method, headers: auth,
    body: body === undefined ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(12000) });
  if (!response.ok) throw new Error(`Database request failed (${response.status})`);
  const text = await response.text(); return text ? JSON.parse(text) : null;
}
async function mapLimit<T, R>(values: T[], limit: number, action: (value: T) => Promise<R>): Promise<R[]> {
  const output = new Array<R>(values.length); let next = 0;
  await Promise.all(Array.from({ length: Math.min(limit, values.length) }, async () => {
    while (next < values.length) { const i = next++; output[i] = await action(values[i]); }
  })); return output;
}
function sourceLoader() {
  const cache = new Map<string, Promise<any>>();
  return (url: string, html = false): Promise<any> => {
    if (!cache.has(url)) cache.set(url, (async () => {
      try {
        const response = await fetch(url, { headers: { 'User-Agent': 'DuelFantasy pregame lineup refresh', 'Accept': html ? 'text/html' : 'application/json', 'Cache-Control': 'no-cache' }, signal: AbortSignal.timeout(8000) });
        if (!response.ok) return null;
        return html ? await response.text() : await response.json();
      } catch { return null; }
    })());
    return cache.get(url)!;
  };
}
// Reuse season logs across ticks; each parser still applies its exact game
// cutoff. A transient ESPN failure can retain the same athlete's prior log.
const seasonCache = new Map<string, { at: number; payload: any }>();
async function seasonLog(url: string, load: (url: string) => Promise<any>): Promise<any> {
  const old = seasonCache.get(url);
  if (old && Date.now() - old.at < 600000) return old.payload;
  const payload = await load(url);
  if (!payload) return old?.payload ?? null;
  if (seasonCache.size >= 512) seasonCache.delete(seasonCache.keys().next().value!);
  seasonCache.set(url, { at: Date.now(), payload });
  return payload;
}
const rgPaths: Record<string, string> = { NBA: 'nba', WNBA: 'wnba', NCAAM: 'cbb', NFL: 'nfl', CFB: 'cfb', NHL: 'nhl', MLB: 'mlb', PGA: 'pga', UFC: 'mma', NASCAR: 'nas', EPL: 'soc', UCL: 'soc', WC: 'soc' };

Deno.serve(async request => {
  if (request.method !== 'POST') return new Response('POST required', { status: 405 });
  let tournamentID: string | null = null;
  const jobToken = request.headers.get('x-dfs-job-token');
  if (jobToken) {
    if (!await rest('rpc/authorize_dfs_pregame_job', 'POST', { p_token: jobToken })) return new Response('Unauthorized', { status: 401 });
    try { tournamentID = (await request.json()).tournament_id; } catch { /* invalid below */ }
    if (typeof tournamentID !== 'string' || tournamentID.length > 200) return new Response('Tournament required', { status: 400 });
  } else {
    // On-demand refresh is scoped to a contest the signed-in user actually entered.
    const bearer = request.headers.get('Authorization');
    if (!bearer?.startsWith('Bearer ')) return new Response('Unauthorized', { status: 401 });
    const userResponse = await fetch(`${base}/auth/v1/user`, { headers: { apikey: key, Authorization: bearer }, signal: AbortSignal.timeout(8000) });
    if (!userResponse.ok) return new Response('Unauthorized', { status: 401 });
    const user = await userResponse.json();
    try { tournamentID = (await request.json()).tournament_id; } catch { /* invalid below */ }
    if (typeof tournamentID !== 'string' || tournamentID.length > 200) return new Response('Tournament required', { status: 400 });
    const entered = await rest(`dfs_entries?select=id&limit=1&tournament_id=eq.${encodeURIComponent(tournamentID)}&user_id=eq.${encodeURIComponent(user.id)}`);
    if (!entered?.length) return new Response('Entry required', { status: 403 });
  }
  try {
    const scopes: Scope[] = await rest('rpc/claim_dfs_pregame_scopes', 'POST', { p_id: tournamentID, p_limit: 1 });
    const load = sourceLoader();
    const index = scopes.length ? await load('https://api.draftkings.com/draftgroups/v1/') : null;
    const now = new Date(); let changed = 0; let failures = 0;
    await mapLimit(scopes, 3, async scope => {
      try {
        const games = eligibleGames(scope.games, now);
        if (!games.length) return;
        const factLists: Record<string, Fact>[] = [];
        const summaries = await mapLimit(games, 4, async game => ({ game,
          payload: await load(`https://site.api.espn.com/apis/site/v2/sports/${paths[scope.sport]}/summary?event=${encodeURIComponent(game.id)}`) }));
        const verified = new Set<string>();
        const teamNews: { teamID: string; team: string; game: Scope['games'][number] }[] = [];
        let fallback: any = null;
        for (const { game, payload } of summaries) {
          let official = officialGame(payload, game.id);
          if (!official) {
            fallback ??= await load(`https://site.api.espn.com/apis/site/v2/sports/${paths[scope.sport]}/scoreboard`);
            official = officialGame(fallback, game.id);
          }
          if (!official) continue;
          // Correct an accidentally late registered start, and never extend a lock.
          const actual = scope.games.find(g => g.id === game.id)!;
          actual.start = new Date(Math.min(Date.parse(actual.start), Date.parse(official.start))).toISOString();
          if (official.state !== 'pre' || Date.parse(actual.start) <= Date.now()) continue;
          verified.add(game.id);
          if (payload) {
            factLists.push(espnFacts(payload, scope, actual, new Date()));
            factLists.push(newsRoleFacts(payload.news, scope, actual, new Date()));
            if (scope.sport === 'NFL' || scope.sport === 'CFB') {
              for (const competitor of payload.header?.competitions?.[0]?.competitors ?? []) {
                if (!competitor.team?.id) continue;
                teamNews.push({ teamID: String(competitor.team.id), team: competitor.team.abbreviation ?? '', game: actual });
              }
            }
          }
        }
        if (!verified.size) throw new Error('No verified unstarted games');
        await rest(`dfs_pregame_scopes?tournament_id=eq.${encodeURIComponent(scope.tournament_id)}`, 'PATCH', { games: scope.games });
        const dataScope = { ...scope, games: scope.games.filter(g => verified.has(g.id)) };
        // Keep slow team feeds from serializing an entire Sunday slate.
        for (const facts of await mapLimit(teamNews, 4, async ({ teamID, team, game }) => {
          const baseURL = `https://site.api.espn.com/apis/site/v2/sports/${paths[scope.sport]}`;
          const [news, chart] = await Promise.all([
            load(`${baseURL}/news?team=${encodeURIComponent(teamID)}&limit=20`),
            scope.sport === 'NFL' ? load(`${baseURL}/teams/${encodeURIComponent(teamID)}/depthcharts`) : null,
          ]);
          const observed = new Date();
          return mergeFacts(newsRoleFacts(news, dataScope, game, observed), nflDepthFacts(chart, dataScope, game, team, observed));
        })) factLists.push(facts);
        if (scope.sport === 'NBA') {
          const html = await load('https://www.rotowire.com/basketball/nba-lineups.php', true);
          if (html) factLists.push(rotowireNBA(html, dataScope, new Date()));
        }
        // DK's own published season averages and current injury designations.
        // Its index can drop a whole classic group at the FIRST game, so RG's
        // day master supplies those draft-group IDs for later games too.
        const groupIDs = new Set<number>();
        const sportNames: Record<string, string[]> = { NCAAM: ['NCAAB', 'CBB'], CFB: ['NCAAF', 'CFB'], PGA: ['GOLF', 'PGA'], UFC: ['MMA', 'UFC'], EPL: ['SOCCER', 'EPL'], UCL: ['SOCCER', 'UCL'], WC: ['SOCCER', 'WC'] };
        for (const group of index?.draftGroups ?? []) {
          const name = String(group.contestType?.sport ?? '').toUpperCase();
          if (!(sportNames[scope.sport] ?? [scope.sport]).includes(name)) continue;
          if ((group.games ?? []).some((g: any) => games.some(game => Math.abs(Date.parse(g.startDate) - Date.parse(game.start)) < 600000))) groupIDs.add(group.draftGroupId);
        }
        for (const day of new Set(games.map(g => etDay(g.start)))) {
          const master = await load(`https://s3.amazonaws.com/json.rotogrinders.com/v2.00/${day.replaceAll('-', '/')}/slates/${rgPaths[scope.sport]}-master.json`);
          for (const [id, entry] of Object.entries(master?.draftkings ?? {}) as [string, any][]) {
            if (!['classic', 'showdown'].includes(entry.type)) continue;
            if ((entry.games ?? []).some((g: any) => games.some(game => Math.abs(Date.parse(`${String(g.date).replace(' ', 'T')}Z`) - Date.parse(game.start)) < 600000))) groupIDs.add(Number(id));
          }
        }
        for (const facts of await mapLimit([...groupIDs].filter(Number.isFinite).slice(0, 16), 4, async id => {
          const payload = await load(`https://api.draftkings.com/draftgroups/v1/draftgroups/${id}/draftables`);
          return payload ? draftKingsFacts(payload, dataScope, new Date()) : {};
        })) factLists.push(facts);
        if (scope.sport === 'NCAAM') {
          const byGame = new Map(dataScope.games.map(g => [g.id, g]));
          const eligible = scope.players.filter(p => byGame.has(p.game_id) && /^ncaam-\d+$/.test(p.id));
          for (const facts of await mapLimit(eligible, 8, async p => {
            const game = byGame.get(p.game_id)!;
            const season = Number(etDay(game.start).slice(0, 4)) + (Number(etDay(game.start).slice(5, 7)) >= 8 ? 1 : 0);
            const payload = await seasonLog(`https://site.web.api.espn.com/apis/common/v3/sports/basketball/mens-college-basketball/athletes/${p.id.slice(6)}/gamelog?season=${season}`, load);
            const summary = summaries.find(s => s.game.id === game.id)?.payload;
            const team = summary?.header?.competitions?.[0]?.competitors?.map((c: any) => c.team)
              .find((t: any) => String(t?.abbreviation).toUpperCase() === p.team.toUpperCase());
            const schedule = team?.id ? await seasonLog(`https://site.api.espn.com/apis/site/v2/sports/basketball/mens-college-basketball/teams/${team.id}/schedule?season=${season}`, load) : null;
            const verifiedSchedule = schedule?.team?.id === team?.id ? schedule : null;
            return ncaamSeasonFacts(payload, p, game, new Date(), verifiedSchedule);
          })) factLists.push(facts);
        }
        const facts = footballOpportunity(dataScope, mergeFacts(...factLists));
        if (!Object.keys(facts).length) throw new Error('No usable pregame data');
        // Recheck time AFTER network I/O; crossed game locks cannot enter a snapshot.
        const observed = new Date();
        const signals = signalsFor(scope, facts, observed);
        if (materialKey(signals) === materialKey(scope.signals ?? {})) {
          await rest(`dfs_pregame_scopes?tournament_id=eq.${encodeURIComponent(scope.tournament_id)}`, 'PATCH', {
            observed_at: observed.toISOString(), next_refresh_at: new Date(observed.getTime() + 25000).toISOString(), lease_until: null, last_error: null });
          return;
        }
        const rows = await rest(`dfs_tournaments?select=bot_field&id=eq.${encodeURIComponent(scope.tournament_id)}`);
        const expected = rows?.[0]?.bot_field ?? null;
        const repairScope = { ...scope, games: scope.games.map(g => verified.has(g.id) ? g : { ...g, start: '1970-01-01T00:00:00Z' }) };
        const bots = expected ? repairBots(repairScope, expected, signals, new Date()) : null;
        if (await rest('rpc/publish_dfs_pregame_update', 'POST', { p_id: scope.tournament_id, p_expected: expected, p_bots: bots, p_signals: signals, p_observed_at: observed.toISOString() })) changed++;
      } catch (error) {
        failures++;
        // Preserve the last good snapshot on source failures; retry on the next tick.
        await rest(`dfs_pregame_scopes?tournament_id=eq.${encodeURIComponent(scope.tournament_id)}`, 'PATCH', {
          lease_until: null, next_refresh_at: new Date(Date.now() + 25000).toISOString(), last_error: error instanceof Error ? error.message.slice(0, 160) : 'Pregame refresh failed' }).catch(() => {});
      }
    });
    return Response.json({ checked: scopes.length, changed, failures });
  } catch { return new Response('Pregame refresh unavailable', { status: 503 }); }
});
