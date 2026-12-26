// Pregame facts and role-adjusted estimates. No live box-score totals enter projections.
import { seasonEstimate, validSeasonForm, missedRecentGames, type SeasonForm } from './ncaam-season.ts';
export type Game = { id: string; start: string; away: string; home: string };
export type Player = { id: string; name: string; team: string; position: string; salary: number; projection: number; game_id: string; injury?: string; batting_order?: number; starting_goalie?: boolean; nfl_depth_rank?: number };
export type Fact = { nfl_depth_rank?: number; starter?: boolean; expected_starter?: boolean; lead_back_floor?: number; available?: boolean; out?: boolean; questionable?: boolean; average?: number; season_form?: SeasonForm; batting_order?: number; source: string };
export type Signal = { board_average?: number; nfl_depth_rank?: number; questionable?: boolean; projection: number; out: boolean; starter: boolean; role_known?: boolean; rotation_absent?: boolean; season_rotation?: boolean; season_form?: SeasonForm; batting_order?: number; observed_at: string; game_id: string; sources: string[] };
export type Bot = { name: string; player_ids: string[]; player_salaries?: Record<string, number> };
export type Scope = { tournament_id: string; sport: string; games: Game[]; players: Player[]; slots: string[] | null; salary_cap: number; is_single_game: boolean; signals?: Record<string, Signal>; revision?: number; bot_field?: Bot[] };
export const paths: Record<string, string> = { NBA: 'basketball/nba', WNBA: 'basketball/wnba', NCAAM: 'basketball/mens-college-basketball', NFL: 'football/nfl', CFB: 'football/college-football', NHL: 'hockey/nhl', MLB: 'baseball/mlb', EPL: 'soccer/eng.1', UCL: 'soccer/uefa.champions', WC: 'soccer/fifa.world', PGA: 'golf/pga', UFC: 'mma/ufc', NASCAR: 'racing/nascar-premier' };
const basketball = new Set(['NBA', 'WNBA', 'NCAAM']);
const soccer = new Set(['EPL', 'UCL', 'WC']);
export const nameKey = (s: string) => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]/g, '').replace(/(jr|sr|iii|ii|iv)$/, '');
export function teamKey(s: string): string {
  const k = s.toUpperCase().replace(/[^A-Z0-9]/g, '');
  return ({ GS: 'GSW', SA: 'SAS', NY: 'NYK', NO: 'NOP', PHO: 'PHX', UTAH: 'UTA', WSH: 'WAS', BKN: 'BKN', BRK: 'BKN', CHW: 'CWS', ATH: 'OAK', AZ: 'ARI', BAMA: 'ALA', IL: 'ILL', TEMP: 'TEM' } as Record<string, string>)[k] ?? k;
}
function decodeHTML(s: string): string {
  return s.replace(/&#(x[0-9a-f]+|\d+);/gi, (_, x) => String.fromCodePoint(x[0].toLowerCase() === 'x' ? parseInt(x.slice(1), 16) : Number(x)))
    .replace(/&amp;/g, '&').replace(/&apos;|&#039;/g, "'").replace(/&quot;/g, '"').replace(/&nbsp;/g, ' ');
}
export function etDay(instant: string): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'America/New_York', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(instant));
}
export function eligibleGames(games: Game[], now: Date): Game[] {
  const t = now.getTime();
  return games.filter(g => Number.isFinite(Date.parse(g.start)) && Date.parse(g.start) > t && Date.parse(g.start) - t <= 6 * 3600000);
}
export function mergeFacts(...lists: Record<string, Fact>[]): Record<string, Fact> {
  const result: Record<string, Fact> = {};
  for (const list of lists) for (const [id, f] of Object.entries(list)) {
    const old = result[id];
    result[id] = { ...old, ...f, out: old?.out === true || f.out === true, starter: f.starter ?? old?.starter,
      source: [...new Set([...(old?.source.split(',') ?? []), f.source])].join(',') };
  }
  return result;
}
// Public confirmed lineups only; projected minutes behind subscriptions are never requested.
export function rotowireNBA(html: string, scope: Scope, now: Date): Record<string, Fact> {
  const pageDay = /data-gamedate=["'](\d{4}-\d{2}-\d{2})["']/.exec(html)?.[1];
  if (!pageDay || scope.sport !== 'NBA') return {};
  const result: Record<string, Fact> = {};
  const games = eligibleGames(scope.games, now).filter(g => etDay(g.start) === pageDay);
  const blocks = html.split(/<div\s+class="lineup\s+is-nba"[^>]*>/).slice(1);
  for (const block of blocks) {
    const teams = [...block.matchAll(/class="lineup__abbr"[^>]*>\s*([^<]+)</g)].slice(0, 2).map(m => teamKey(decodeHTML(m[1])));
    if (teams.length !== 2) continue;
    const matches = games.filter(g => teamKey(g.away) === teams[0] && teamKey(g.home) === teams[1]);
    if (matches.length !== 1) continue;
    const game = matches[0];
    for (const list of block.matchAll(/<ul\s+class="lineup__list\s+is-(visit|home)"[^>]*>([\s\S]*?)<\/ul>/g)) {
      const team = teams[list[1] === 'visit' ? 0 : 1], body = list[2];
      const confirmed = /lineup__status\s+is-confirmed/.test(body);
      const starterArea = body.split(/<li[^>]*>\s*<button/)[0];
      const starters = [...starterArea.matchAll(/<li\s+class="lineup__player[^>]*>([\s\S]*?)<\/li>/g)].slice(0, 5);
      const starterNames = new Set(confirmed && starters.length === 5 ? starters.map(m => nameKey(decodeHTML(/<a\s+title="([^"]+)"/.exec(m[1])?.[1] ?? ''))) : []);
      for (const row of body.matchAll(/<li\s+class="lineup__player([^>]*)>([\s\S]*?)<\/li>/g)) {
        const name = decodeHTML(/<a\s+title="([^"]+)"/.exec(row[2])?.[1] ?? '');
        if (!name) continue;
        const injury = /lineup__inj[^>]*>\s*([^<]+)/.exec(row[2])?.[1]?.trim().toLowerCase();
        const out = injury === 'out' || injury === 'ofs';
        const candidate = scope.players.filter(p => p.game_id === game.id && teamKey(p.team) === team && nameKey(p.name) === nameKey(name));
        if (candidate.length !== 1) continue;
        result[candidate[0].id] = { starter: confirmed ? starterNames.has(nameKey(name)) : undefined, out, questionable: injury === 'ques' || injury === 'gtd', source: 'rotowire-confirmed-lineups' };
      }
    }
  }
  return result;
}
export function officialGame(payload: any, id: string): { start: string; state: string } | null {
  const candidates = [payload?.header, ...(payload?.events ?? [])].filter(Boolean);
  for (const event of candidates) {
    const competition = (event.competitions ?? []).find((c: any) => String(c.id) === id);
    const isEvent = String(event.id) === id;
    if (!isEvent && !competition) continue;
    const item = competition ?? event.competitions?.[0] ?? event;
    const start = competition?.date ?? event.date ?? item.date;
    const state = item.status?.type?.state ?? event.status?.type?.state;
    if (Number.isFinite(Date.parse(start)) && ['pre','in','post'].includes(state)) return { start, state };
  }
  return null;
}

export function espnFacts(payload: any, scope: Scope, game: Game, now: Date): Record<string, Fact> {
  if (!eligibleGames([game], now).length) return {};
  const header = payload?.header;
  const competition = header?.competitions?.[0];
  if (String(header?.id) !== game.id || competition?.status?.type?.state !== 'pre') return {};
  if (Math.abs(Date.parse(header?.competitions?.[0]?.date ?? header?.date) - Date.parse(game.start)) > 600000) return {};
  const result: Record<string, Fact> = {};
  const byESPN = (id: unknown) => scope.players.filter(p => p.game_id === game.id && (p.id === String(id) || p.id === `${scope.sport.toLowerCase()}-${id}`));
  const add = (athlete: any, fact: Omit<Fact, 'source'>) => {
    const hits = byESPN(athlete?.id);
    if (hits.length === 1) result[hits[0].id] = { ...result[hits[0].id], ...fact, source: 'espn-pregame' };
  };
  for (const team of payload?.injuries ?? []) for (const injury of team?.injuries ?? []) {
    const status = String(injury.status ?? '').toLowerCase();
    if (['out', 'doubtful', 'injured reserve', 'suspension', 'suspended'].includes(status)) add(injury.athlete, { out: true });
    else if (status === 'questionable') add(injury.athlete, { questionable: true });
  }
  // Zero/absent stats in a pregame summary only. Never infer a role from a final box score.
  for (const team of payload?.boxscore?.players ?? []) for (const group of team.statistics ?? []) {
    const rows = group.athletes ?? [];
    const starters = rows.filter((r: any) => r.starter === true);
    const required = basketball.has(scope.sport) ? 5 : scope.sport === 'MLB' ? 9 : 0;
    if (!required || starters.length < required) continue;
    if (basketball.has(scope.sport) && rows.some((r: any) => (r.stats ?? []).some((v: unknown) => Number.isFinite(Number(v)) && Number(v) !== 0))) continue;
    for (const row of rows) add(row.athlete, { starter: row.starter === true, batting_order: row.battingOrder ? (Number(row.battingOrder) > 9 ? Math.ceil(Number(row.battingOrder) / 100) : Number(row.battingOrder)) : undefined });
  }
  if (soccer.has(scope.sport) && Date.parse(game.start) - now.getTime() <= 75 * 60000) {
    for (const team of payload?.rosters ?? []) {
      const starters = (team.roster ?? []).filter((r: any) => r.starter === true);
      if (starters.length === 11) for (const row of starters) add(row.athlete, { starter: true });
    }
  }
  if (scope.sport === 'NHL' || scope.sport === 'MLB') {
    for (const team of competition?.competitors ?? []) {
      const athlete = team.probables?.[0]?.athlete;
      const hits = byESPN(athlete?.id);
      if (hits.length !== 1) continue;
      for (const p of scope.players.filter(p => p.game_id === game.id && p.team === hits[0].team
        && (scope.sport === 'NHL' ? p.position === 'G' : /^(SP|RP|P)$/.test(p.position)))) {
        result[p.id] = { ...result[p.id], starter: p.id === hits[0].id, source: 'espn-probables' };
      }
    }
  }
  // Explicit withdrawals/removals: no guessed status based on an absent athlete.
  for (const row of competition?.competitors ?? []) {
    const status = String(row.status?.type?.name ?? row.status?.type?.description ?? '').toLowerCase();
    if (/withdraw|disqualif|cancel|inactive|did.?not.?start/.test(status)) add(row.athlete, { out: true });
  }
  return result;
}
export function draftKingsFacts(payload: any, scope: Scope, now: Date): Record<string, Fact> {
  const games = new Map(eligibleGames(scope.games, now).map(g => [g.id, g]));
  // Main can have hundreds of players across many boards. Index names once
  // per feed so the worker can publish before the early Sunday games lock.
  const byName = new Map<string, any[]>();
  for (const row of payload?.draftables ?? []) {
    const key = nameKey(String(row.displayName ?? ''));
    const group = byName.get(key) ?? [];
    group.push(row);
    byName.set(key, group);
  }
  const stat = (payload?.draftStats ?? []).find((s: any) => String(s.abbr).toUpperCase() === 'FPPG')?.id;
  const result: Record<string, Fact> = {};
  for (const p of scope.players) {
    const game = games.get(p.game_id); if (!game) continue;
    const matching = (byName.get(nameKey(p.name)) ?? []).filter((r: any) => (!p.team || teamKey(String(r.teamAbbreviation ?? '')) === teamKey(p.team))
      && Number.isFinite(Date.parse(r.competition?.startTime))
      && (['PGA', 'UFC', 'NASCAR'].includes(scope.sport)
        ? etDay(r.competition.startTime) === etDay(game.start)
        : Math.abs(Date.parse(r.competition.startTime) - Date.parse(game.start)) < 600000));
    // Captain/UTIL duplicates of the same person are fine; two different identities are not.
    if (!matching.length || new Set(matching.map((r: any) => r.playerId)).size !== 1) continue;
    const status = matching.map((r: any) => String(r.status ?? '').toUpperCase());
    const values = matching.map((r: any) => (r.draftStatAttributes ?? []).find((a: any) => a.id === stat)?.value)
      .filter((v: any) => v !== null && v !== undefined && v !== '' && v !== '-').map(Number).filter(Number.isFinite);
    const averages = new Set<number>(values);
    result[p.id] = { out: status.some((s: string) => ['OUT', 'O', 'IR', 'PUP', 'NFI', 'SUSP', 'NA', 'D', 'DOUBTFUL', 'WD', 'WITHDRAWN', 'DQ', 'INACTIVE', 'DNQ', 'CANCELLED'].includes(s)),
      available: status.some((s: string) => ['NONE', 'ACTIVE', 'AVAILABLE'].includes(s)),
      questionable: status.some((s: string) => ['Q', 'QUESTIONABLE', 'GTD'].includes(s)),
      average: averages.size === 1 && values[0] >= 0 ? values[0] : undefined, source: 'draftkings-board' };
  }
  return result;
}
// Event-scoped or team news can announce a low-priced replacement before a
// depth chart changes. Require a recent, timestamped, explicit future role.
export function newsRoleFacts(payload: any, scope: Scope, game: Game, now: Date): Record<string, Fact> {
  if (!eligibleGames([game], now).length) return {};
  const articles = Array.isArray(payload) ? payload : payload?.articles ?? payload?.news?.articles ?? [];
  const result: Record<string, Fact> = {};
  // A full NFL slate can have 22 team news feeds. Resolve ambiguous
  // identities once per game, not again for every player in every story.
  const byName = new Map<string, Player | null>();
  for (const p of scope.players) {
    if (p.game_id !== game.id) continue;
    const key = nameKey(p.name);
    if (key) byName.set(key, byName.has(key) ? null : p);
  }
  for (const article of articles) {
    const published = Date.parse(article.published ?? article.lastModified ?? '');
    if (!Number.isFinite(published) || published > now.getTime() || published >= Date.parse(game.start)
      || published < Date.parse(game.start) - 4 * 3600000) continue;
    const text = `${article.headline ?? ''}. ${article.description ?? ''}`;
    const compact = text.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]/g,'');
    for (const [name, p] of byName) {
      if (!p) continue;
      const after = compact.split(name)[1]; if (!after) continue;
      const named = scope.sport === 'NFL' && (/^(willgetthestart|hasbeennamedthestarting(quarterback|runningback|tightend|widereceiver))/.test(after)
        || (p.position === 'RB' && /^willleadthebackfield/.test(after)));
      if (named || /^(willstart|hasbeennamedthestarter|willmoveintothestarting|willjointhefirst|willreturntothestarting|isstarting)/.test(after))
        result[p.id] = { starter: true, source: 'espn-role-announcement' };
      else if (/^(isexpectedtostart|isprojectedtostart|islikelytostart)/.test(after))
        result[p.id] = { expected_starter: true, source: 'espn-expected-role' };
    }
  }
  return result;
}

const nflOut = /^(O|OUT|IR|D|DOUBTFUL|INACTIVE|PUP|SUSP|SUSPENDED|SUSPENSION|NFI|NA|INJURED RESERVE|PHYSICALLY UNABLE TO PERFORM)$/i;
const nflLimits: Record<string, number> = { QB: 1, RB: 2, WR: 3, TE: 2 };

// Like NFLDFSDepthChart, rank the entire formation before looking up prices.
// A missing price cannot turn the second string into the starter.
export function nflDepthFacts(payload: any, scope: Scope, game: Game, team: string, now: Date): Record<string, Fact> {
  if (scope.sport !== 'NFL' || !team || !eligibleGames([game], now).length || !Array.isArray(payload?.depthchart)
      || ![game.home, game.away].some(t => teamKey(t) === teamKey(team))) return {};
  const day = etDay(game.start), month = Number(day.slice(5, 7));
  if (month === 8 || (payload.season?.year && Number(payload.season.year) !== Number(day.slice(0, 4)) - Number(month <= 2))) return {};
  const formation = payload.depthchart.find((c: any) =>
    Object.values(c?.positions ?? {}).some((row: any) => row?.position?.abbreviation === 'QB'));
  if (!formation) return {};
  const players = new Map(scope.players.filter(p => p.game_id === game.id && teamKey(p.team) === teamKey(team)).map(p => [p.id, p]));
  const result: Record<string, Fact> = {};
  for (const pos of Object.keys(nflLimits)) {
    const rows: string[][] = [];
    for (const key of Object.keys(formation.positions).sort()) {
      const row = formation.positions[key];
      if (row?.position?.abbreviation !== pos) continue;
      if (!Array.isArray(row.athletes) || !row.athletes.length) return {};
      const active: string[] = [];
      for (const athlete of row.athletes) {
        if (!/^\d+$/.test(athlete?.id ?? '')) return {};
        const id = 'nfl-' + athlete.id;
        if (Array.isArray(athlete.injuries) && athlete.injuries.some((i: any) => nflOut.test(i?.status ?? ''))) {
          if (players.get(id)?.position === pos) result[id] = { nfl_depth_rank: 0, out: true, source: 'espn-depth' };
        } else active.push(id);
      }
      rows.push(active);
    }
    if (!rows.length) return {};
    const seen = new Set<string>();
    for (let level = 0; level < Math.max(...rows.map(r => r.length)); level++) {
      for (const row of rows) {
        const id = row[level];
        if (!id || seen.has(id)) continue;
        seen.add(id);
        if (players.get(id)?.position === pos && !result[id]?.out) result[id] = { nfl_depth_rank: seen.size, source: 'espn-depth' };
      }
    }
  }
  return result;
}

function nflRoleFloor(p: Player, rank: number | undefined, showdown: boolean): number {
  if (!rank || rank < 1 || p.salary <= 0) return 0;
  if (rank === 1 && (p.position === 'QB' || p.position === 'RB')) return starterFloor('NFL', p.position);
  if ((p.position === 'TE' && rank === 1) || (p.position === 'WR' && rank <= 2)) {
    return Math.min(starterFloor('NFL', p.position), showdown ? Math.max(3, p.salary / 1000 * 1.35) : Math.max(6, p.salary / 1000 * 2));
  }
  return 0;
}

// Mirror NFLDFSBotPolicy for classic and showdown. ESPN can remove
// inactive players from its ranks before the board is registered.
function nflLeadBacks(scope: Scope, facts: Record<string, Fact>, result: Record<string, Fact>) {
  const groups = new Map<string, Player[]>();
  // August preseason rotations use a separate draft policy.
  const games = new Set(scope.games.filter(g => etDay(g.start).slice(5, 7) !== '08').map(g => g.id));
  for (const p of scope.players) {
    if (p.position !== 'RB' || !p.team || !games.has(p.game_id)) continue;
    const key = p.game_id + '|' + p.team;
    const group = groups.get(key) ?? [];
    group.push(p);
    groups.set(key, group);
  }
  const unavailable = (p: Player) => facts[p.id]?.out || (!facts[p.id]?.available && !facts[p.id]?.starter
    && (validatedSignal(p, scope.signals ?? {}, scope.games)?.out ?? nflOut.test(p.injury ?? '')));
  for (const backs of groups.values()) {
    // Revoke a previous opportunity when the starter is cleared even if
    // the feed did not also include a fresh average for his replacement.
    if (backs.some(p => facts[p.id]?.available || facts[p.id]?.starter)) {
      for (const p of backs) {
        if (!facts[p.id] && validatedSignal(p, scope.signals ?? {}, scope.games)?.sources.includes('depth-injury-opportunity')) {
          result[p.id] = { source: 'depth-update' };
        }
      }
    }
    const ranked = backs.filter(p => (p.nfl_depth_rank ?? 0) > 0 && !unavailable(p))
      .sort((a, b) => a.nfl_depth_rank! - b.nfl_depth_rank!);
    const lead = ranked[0];
    if (!lead || ranked[1]?.nfl_depth_rank === lead.nfl_depth_rank || facts[lead.id]?.questionable
        || (!facts[lead.id]?.available && !facts[lead.id]?.starter && /^(Q|GTD|QUESTIONABLE)$/i.test(lead.injury ?? ''))) continue;
    const ahead = new Set(backs.map(p => p.nfl_depth_rank ?? 0).filter(r => r > 0 && r < lead.nfl_depth_rank!));
    if (ahead.size !== lead.nfl_depth_rank! - 1) continue;
    let floor = 0;
    for (const absent of backs.filter(unavailable)) {
      const compressed = lead.nfl_depth_rank === 1 && absent.nfl_depth_rank === 0
        && absent.salary > lead.salary && absent.projection >= 10 && absent.projection > lead.projection;
      const promoted = lead.nfl_depth_rank! > 1 && absent.nfl_depth_rank === 1;
      if (!compressed && !promoted) continue;
      const minimum = scope.is_single_game ? starterFloor('NFL', 'RB') : 12;
      floor = Math.max(floor, minimum, Math.min(16, absent.projection * 0.8));
      // Preserve the pregame scratch for clients opening after kickoff,
      // when the unfiltered depth chart can list the starter again.
      if (!facts[absent.id]?.out) result[absent.id] = { ...facts[absent.id], out: true, source: 'pregame-inactive' };
    }
    if (floor) result[lead.id] = { ...facts[lead.id], lead_back_floor: floor,
      source: [facts[lead.id]?.source, 'depth-injury-opportunity'].filter(Boolean).join(',') };
  }
}

export function footballOpportunity(scope: Scope, facts: Record<string, Fact>): Record<string, Fact> {
  if (scope.sport !== 'NFL' && scope.sport !== 'CFB') return facts;
  const result = { ...facts };
  if (scope.sport === 'NFL') {
    scope = { ...scope, players: scope.players.map(p => ({ ...p, nfl_depth_rank:
      facts[p.id]?.nfl_depth_rank ?? validatedSignal(p, scope.signals ?? {}, scope.games)?.nfl_depth_rank ?? p.nfl_depth_rank })) };
    nflLeadBacks(scope, facts, result);
  }
  for (const p of scope.players) {
    // A scratch creates at most one new lead back, not two starters.
    if (scope.sport === 'NFL' && p.position === 'RB') continue;
    if (!p.nfl_depth_rank || facts[p.id]?.out) continue;
    const depth = scope.players.filter(q => q.game_id === p.game_id && q.team === p.team && q.position === p.position && (q.nfl_depth_rank ?? 0) > 0)
      .sort((a, b) => a.nfl_depth_rank! - b.nfl_depth_rank!);
    const missing = depth.filter(q => facts[q.id]?.out);
    if (!missing.length) continue;
    if (scope.sport === 'NFL') {
      const ahead = missing.filter(q => q.nfl_depth_rank! < p.nfl_depth_rank!).length;
      if (!ahead || p.nfl_depth_rank - ahead > (p.position === 'WR' ? 3 : 1)) continue;
    }
    const healthy = depth.filter(q => !facts[q.id]?.out && (facts[q.id]?.available || !/^(O|IR|D)$/.test(q.injury ?? '')));
    const starters = p.position === 'QB' ? 1 : p.position === 'WR' ? 3 : 2;
    if (healthy.slice(0, starters).some(q => q.id === p.id)) result[p.id] = {
      ...result[p.id], expected_starter: true, source: [...new Set([...(result[p.id]?.source.split(',') ?? []), 'depth-injury-opportunity'])].join(',') };
  }
  return result;
}

function starterFloor(sport: string, position: string): number {
  // Conservative role estimates, not purchased projections or a prediction of the final score.
  if (sport === 'NBA') return 24;
  if (sport === 'WNBA') return 20;
  if (sport === 'NCAAM') return 20;
  if (sport === 'MLB') return /^(SP|RP|P)$/.test(position) ? 14 : 6;
  if (sport === 'NHL') return position === 'G' ? 10 : 5;
  if (soccer.has(sport)) return position === 'GK' ? 5 : 6;
  if (sport === 'NFL' || sport === 'CFB') return ({ QB: 16, RB: 10, WR: 9, TE: 7, K: 7, DST: 6 } as Record<string, number>)[position] ?? 5;
  return 0;
}
export function signalsFor(scope: Scope, facts: Record<string, Fact>, now: Date): Record<string, Signal> {
  const games = new Map(scope.games.map(g => [g.id, g]));
  const result: Record<string, Signal> = { ...scope.signals };
  const regularGames = new Set(scope.games.filter(g => scope.sport === 'NFL' && etDay(g.start).slice(5, 7) !== '08').map(g => g.id));
  for (const p of scope.players) {
    const game = games.get(p.game_id), fact = facts[p.id];
    if (!game || Date.parse(game.start) <= now.getTime() || !fact) continue;
    const nfl = regularGames.has(game.id);
    const prior = nfl ? validatedSignal(p, scope.signals ?? {}, scope.games) : result[p.id];
    const rank = nfl ? fact.nfl_depth_rank ?? prior?.nfl_depth_rank : undefined;
    // A successful fresh role feed may revoke a previous starter; failed feeds retain it.
    const hasRole = fact.starter !== undefined;
    const starter = !(nfl && fact.out) && (hasRole ? fact.starter === true : prior?.starter === true);
    const questionable = nfl ? (fact.questionable ? true : fact.available || starter ? false : prior?.questionable) : undefined;
    let out = fact.out === true || (scope.sport === 'NHL' && p.position === 'G' && hasRole && !starter) || (prior?.out === true && prior.rotation_absent !== true && !starter && !fact.available) || (nfl ? nflOut : /^(O|IR|IL|D)$/).test(p.injury ?? '') && !starter && !fact.available;
    const priorForm = validSeasonForm(prior?.season_form, game, now) ? prior!.season_form : undefined;
    const freshForm = validSeasonForm(fact.season_form, game, now) ? fact.season_form : undefined;
    const form = scope.sport === 'NCAAM' ? freshForm
      ? { ...freshForm, recent_team_games: freshForm.recent_team_games ?? priorForm?.recent_team_games }
      : priorForm : undefined;
    const missed = missedRecentGames(form), rotationAbsent = missed >= 2 && !starter;
    const availabilityOut = out;
    out = out || rotationAbsent;
    // DK FPPG can still describe last year's roster. Current-season results
    // take precedence, with a conservative blend while the sample is small.
    // A chart-only poll must not erase a better board estimate or reuse
    // an old promotion bonus after the original starter returns.
    const average = Number.isFinite(fact.average) ? fact.average : nfl && fact.nfl_depth_rank != null ? prior?.board_average : undefined;
    const baseline = form ? seasonEstimate(form, p.projection) * (missed > 0 && !starter ? 0.5 : 1)
      : Math.max(0, Number.isFinite(average) ? average! : (Number.isFinite(p.projection) ? p.projection : 0));
    const opportunity = starter && basketball.has(scope.sport) ? scope.players.filter(q => q.game_id === p.game_id && teamKey(q.team) === teamKey(p.team)
      && facts[q.id]?.out === true && q.position.split('/').some(pos => p.position.split('/').includes(pos))).length : 0;
    let projection = starter || fact.expected_starter ? Math.max(baseline, starterFloor(scope.sport, p.position)) : baseline;
    if (nfl && !questionable && (!p.injury || questionable === false)) {
      projection = Math.max(projection, nflRoleFloor(p, rank ?? p.nfl_depth_rank, scope.is_single_game));
    }
    if (fact.lead_back_floor) projection = Math.max(projection, fact.lead_back_floor);
    if (starter && basketball.has(scope.sport)) projection *= 1 + Math.min(0.12, opportunity * 0.04);
    if ((questionable ?? fact.questionable) && !starter) projection *= 0.65;
    if (out) projection = 0;
    result[p.id] = { board_average: nfl ? average : undefined, nfl_depth_rank: rank, questionable, projection: Math.round(projection * 10) / 10, out, starter, role_known: hasRole || prior?.role_known === true,
      rotation_absent: rotationAbsent && !availabilityOut, season_form: form, season_rotation: form ? missed === 0 && form.games > 0 && form.minutes >= 10 && form.average >= 5 : undefined,
      batting_order: fact.batting_order, observed_at: now.toISOString(), game_id: p.game_id, sources: fact.source.split(',') };
  }
  return result;
}
function validatedSignal(p: Player, signals: Record<string, Signal>, games: Game[]): Signal | undefined {
  const s = signals[p.id], game = games.find(g => g.id === p.game_id);
  if (!s || !game || s.game_id !== game.id || !Number.isFinite(s.projection) || s.projection < 0
      || !Number.isFinite(Date.parse(s.observed_at)) || Date.parse(s.observed_at) >= Date.parse(game.start)
      || Date.parse(game.start) - Date.parse(s.observed_at) > 6 * 3600000) return undefined;
  return s;
}
export function effectiveProjection(p: Player, signals: Record<string, Signal>, games: Game[]): number {
  const s = validatedSignal(p, signals, games);
  return s ? (s.out ? 0 : s.projection) : Math.max(0, Number.isFinite(p.projection) ? p.projection : 0);
}
export function fits(p: Player, slot: string, sport: string): boolean {
  const positions = new Set(p.position.split('/'));
  if (slot === 'SFLEX' && (sport === 'NFL' || sport === 'CFB')) return ['QB', 'RB', 'WR', 'TE'].some(x => positions.has(x));
  if (slot === 'UTIL' || slot === 'FLEX') {
    if (sport === 'MLB') return !['SP', 'RP', 'P'].some(x => positions.has(x));
    if (soccer.has(sport)) return !positions.has('GK');
    if (sport === 'NHL') return !positions.has('G');
    if (sport === 'NFL' || sport === 'CFB') return ['RB', 'WR', 'TE'].some(x => positions.has(x));
    return true;
  }
  if (['NBA', 'WNBA', 'NCAAM'].includes(sport)) {
    if (positions.has('G')) { positions.add('PG'); positions.add('SG'); }
    if (positions.has('F')) { positions.add('SF'); positions.add('PF'); }
    if (slot === 'G') return positions.has('PG') || positions.has('SG');
    if (slot === 'F') return positions.has('SF') || positions.has('PF');
  }
  if (sport === 'NHL' && slot === 'W') return ['W', 'LW', 'RW'].some(x => positions.has(x));
  if (sport === 'MLB' && slot === 'C/1B') return positions.has('C') || positions.has('1B');
  if (sport === 'MLB' && slot === 'P') return ['SP', 'RP', 'P'].some(x => positions.has(x));
  if (soccer.has(sport) && slot === 'FLEX') return !positions.has('GK');
  return positions.has(slot);
}
function hash(s: string): number {
  let h = 2166136261; for (const c of s) { h ^= c.charCodeAt(0); h = Math.imul(h, 16777619); } return h >>> 0;
}
// Apply the same depth limits as the initial draft to unlocked swaps. A
// dated announcement can displace a listed starter. Never compress prices
// into ranks or count a depth-only update as confirmed availability.
function nflExclusions(scope: Scope, signals: Record<string, Signal>): Set<string> {
  const excluded = new Set<string>();
  if (scope.sport !== 'NFL') return excluded;
  const regular = new Set(scope.games.filter(g => etDay(g.start).slice(5, 7) !== '08').map(g => g.id));
  const groups = new Map<string, { player: Player; rank: number; announced: boolean; out: boolean }[]>();
  for (const player of scope.players) {
    if (!regular.has(player.game_id)) continue;
    const sig = validatedSignal(player, signals, scope.games);
    const out = sig?.out ?? nflOut.test(player.injury ?? '');
    if (out) excluded.add(player.id);
    if (!nflLimits[player.position] || !player.team) continue;
    const key = [player.game_id, player.team, player.position].join('|');
    const group = groups.get(key) ?? [];
    group.push({ player, rank: sig?.nfl_depth_rank ?? player.nfl_depth_rank ?? 0, announced: !!sig?.starter && !out, out });
    groups.set(key, group);
  }
  for (const group of groups.values()) {
    const position = group[0].player.position;
    const named = group.filter(p => p.announced);
    const starters = named.length <= (position === 'WR' ? 3 : 1) ? named : [];
    // Only legacy manifests with no role data can fall back to projections.
    if (!starters.length && group.every(p => p.player.nfl_depth_rank == null && signals[p.player.id]?.nfl_depth_rank == null)) continue;
    for (const p of group) {
      if (p.out || starters.includes(p)) continue;
      const movedUp = group.filter(q => q.out && q.rank > 0 && q.rank < p.rank).length;
      const movedDown = starters.filter(q => !q.rank || q.rank > p.rank).length;
      if (!p.rank || p.rank - movedUp + movedDown > nflLimits[position]) excluded.add(p.player.id);
    }
  }
  return excluded;
}

export function repairBots(scope: Scope, bots: Bot[], signals: Record<string, Signal>, now: Date): Bot[] {
  const byID = new Map(scope.players.map(p => [p.id, p]));
  const games = new Map(scope.games.map(g => [g.id, g]));
  const unlocked = (p: Player | undefined) => !!p && Date.parse(games.get(p.game_id)?.start ?? '') > now.getTime();
  const excluded = nflExclusions(scope, signals);
  const projections = new Map(scope.players.map(p => [p.id, excluded.has(p.id) ? 0 : effectiveProjection(p, signals, scope.games)]));
  const projectionOf = (p: Player) => projections.get(p.id) ?? 0;
  const pool = scope.players.filter(p => unlocked(p) && projectionOf(p) > 0
    && (validatedSignal(p, signals, scope.games) ? !signals[p.id]?.out : !/^(O|D|IR|IL)/.test(p.injury ?? '')));
  // A showdown has no positional barriers. Greedily re-optimizing all
  // six healthy slots on every update collapses the field onto the same
  // few lineups. Revisit healthy picks only for new pregame upside.
  const nflShowdown = scope.sport === 'NFL' && scope.is_single_game
    && scope.games.some(g => etDay(g.start).slice(5, 7) !== '08');
  const interest = new Map<string, number>();
  const newNBAStarters = new Set<string>();
  // A staggered NBA slate receives many updates between tips. Retrying
  // every possible upgrade at each poll used up all the flexible slots
  // and squeezed healthy starters out of the field before their games.
  const nba = scope.sport === 'NBA' && !scope.is_single_game;
  if ((nflShowdown || nba) && bots.length) {
    const previousExclusions = nflExclusions(scope, scope.signals ?? {});
    const drafted = new Map<string, number>();
    for (const bot of bots) for (const id of bot.player_ids) drafted.set(id, (drafted.get(id) ?? 0) + 1);
    for (const p of pool) {
      const gain = projectionOf(p) - (previousExclusions.has(p.id) ? 0 : effectiveProjection(p, scope.signals ?? {}, scope.games));
      if (nba) {
        const signal = validatedSignal(p, signals, scope.games);
        const prior = validatedSignal(p, scope.signals ?? {}, scope.games);
        if (!signal || signal.out) continue;
        const announced = signal.starter && (!prior?.starter || prior.out);
        if (announced) newNBAStarters.add(p.id);
        // Only fresh news can trigger a voluntary swap. A new starter
        // returning from a GTD can have the same FPPG as yesterday.
        if (!announced && gain <= Math.max(2, projectionOf(p) * 0.1)) continue;
        const value = projectionOf(p) / Math.max(1, p.salary / 1000);
        const newRole = announced ? Math.min(0.8, value / 10) : 0;
        const share = (drafted.get(p.id) ?? 0) / bots.length;
        interest.set(p.id, Math.max(0, Math.max(newRole, gain / projectionOf(p)) - share));
        continue;
      }
      if (gain <= 1) continue;
      // The fraction of the estimate attributable to new information,
      // discounted for bots that already recognized the opportunity.
      const share = (drafted.get(p.id) ?? 0) / bots.length;
      interest.set(p.id, Math.max(0, gain / projectionOf(p) - share));
    }
  }
  const charge = (p: Player, slot: number) => scope.is_single_game && slot === 0 ? Math.floor(p.salary * 1.5) : p.salary;
  // Position compatibility is invariant across the whole 2,000-entry field.
  // Compute it once rather than allocating a Set for every bot/candidate pair.
  const legalPools = new Map<string, Player[]>();
  for (const required of new Set(scope.is_single_game ? ['*'] : (scope.slots ?? ['*']))) {
    legalPools.set(required, pool.filter(p => (required === '*' || fits(p, required, scope.sport))
      && !(scope.sport === 'NHL' && p.position === 'G' && (signals[p.id]?.role_known ? !signals[p.id]?.starter : !p.starting_goalie))));
  }
  return bots.map(bot => {
    const ids = [...bot.player_ids];
    // Missing frozen salaries or identities are never filled with guessed prices.
    if (ids.some(id => !byID.has(id)) || new Set(ids).size !== ids.length) return bot;
    let cost = ids.reduce((sum, id, i) => sum + charge(byID.get(id)!, i), 0);
    if (cost > scope.salary_cap) return bot;
    const unavailableCount = ids.filter(id => unlocked(byID.get(id)) && projectionOf(byID.get(id)!) === 0).length;
    for (let pass = 0; pass < unavailableCount + 2; pass++) {
      let best: { slot: number; player: Player; gain: number; cost: number; priority: number } | undefined;
      for (let i = 0; i < ids.length; i++) {
        const current = byID.get(ids[i])!; if (!unlocked(current)) continue;
        if ((nflShowdown || nba) && ids[i] !== bot.player_ids[i]) continue; // One decision per slot per update.
        const currentProj = projectionOf(current);
        const required = scope.is_single_game ? '*' : (scope.slots?.[i] ?? '*');
        for (const p of legalPools.get(required) ?? []) {
          if (ids.includes(p.id)) continue;
          if ((scope.sport === 'NFL' || scope.sport === 'CFB') && p.position === 'QB'
            && ids.some((id, index) => index !== i && byID.get(id)?.position === 'QB' && byID.get(id)?.team === p.team)) continue;
          // Stable across polls. A scratched pick always gets a replacement
          // search, regardless of how popular the substitute already is.
          if ((nflShowdown || nba) && currentProj > 0 && hash(`${bot.name}|${p.id}`) / 2 ** 32 >= (interest.get(p.id) ?? 0)) continue;
          const nextCost = cost - charge(current, i) + charge(p, i); if (nextCost > scope.salary_cap) continue;
          const projection = projectionOf(p);
          let edge = projection - currentProj;
          if (currentProj > 0 && edge <= Math.max(1, currentProj * 0.08)) {
            // A newly confirmed starter can be competitive without beating
            // every incumbent by 8%. Break close calls by each entry's stable
            // preference for BOTH players, bounded to 4% of the lower estimate.
            // The news/interest gate above still prevents churn on later polls.
            if (!newNBAStarters.has(p.id)) continue;
            const lean = (hash(`${p.id}|${bot.name}`) - hash(`${current.id}|${bot.name}`)) / 2 ** 32;
            edge += Math.min(projection, currentProj) * 0.04 * lean;
            if (edge <= 0) continue;
          }
          const preference = 0.8 + (hash(`${bot.name}|${p.id}`) % 401) / 1000;
          const gain = edge * preference + Math.max(0, cost - nextCost) / 10000;
          // Cover the actual vacancy before spending on unrelated upgrades.
          // An announced or promoted replacement inherits the missing role.
          const inherits = nflShowdown && currentProj === 0 && p.game_id === current.game_id
            && p.team === current.team && p.position === current.position
            && (signals[p.id]?.starter || signals[p.id]?.sources.includes('depth-injury-opportunity'));
          const priority = inherits ? 2 : (scope.sport === 'NFL' || nba) && currentProj === 0 ? 1 : 0;
          if (!best || priority > best.priority || (priority === best.priority && gain > best.gain)) {
            best = { slot: i, player: p, gain, cost: nextCost, priority };
          }
        }
      }
      if (!best) break;
      ids[best.slot] = best.player.id; cost = best.cost;
    }
    if (ids.every((id, i) => id === bot.player_ids[i])) return bot;
    return { ...bot, player_ids: ids, player_salaries: Object.fromEntries(ids.map(id => [id, byID.get(id)!.salary])) };
  });
}
// Timestamps alone do not cause field churn.
export function materialKey(signals: Record<string, Signal>): string {
  return JSON.stringify(Object.entries(signals).sort(([a], [b]) => a.localeCompare(b)).map(([id, s]) => [id, s.projection, s.out, s.starter, s.role_known ?? false, s.rotation_absent ?? false, s.season_rotation ?? false, s.batting_order ?? null, s.nfl_depth_rank ?? null, s.questionable ?? null, s.board_average ?? null]));
}
