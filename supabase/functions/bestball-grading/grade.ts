import { daysOf, scoringWindow, type Fixture, type Sport, type Window } from './calendar.ts';
import { finalBox, type AthleteLine, type Loader, type Stats } from './boxes.ts';
import { scoreLineup, scorerVersion, slotRequirements, usesDK, weekPairs, type Bracket, type League, type Pick } from './lineup.ts';

const paths: Record<Sport, string> = {
  CFB:'football/college-football', NFL:'football/nfl', MLB:'baseball/mlb', NBA:'basketball/nba',
  NHL:'hockey/nhl', NCAAB:'basketball/mens-college-basketball', EPL:'soccer/eng.1',
};
const base = 'https://site.api.espn.com/apis/site/v2/sports';
const ncaabConferences = new Set(['2','4','7','8','23']);
const ncaabTeams = new Set(['2250','2608','21','235']);
const ncaabPool = (event: any) => event.competitions?.[0]?.competitors?.some((c: any) =>
  ncaabConferences.has(String(c.team?.conferenceId)) || ncaabTeams.has(String(c.team?.id)));

async function mapLimit<T, U>(items: T[], max: number, action: (item: T) => Promise<U>): Promise<U[]> {
  const results: U[] = new Array(items.length);
  let i = 0;
  await Promise.all(Array.from({length: Math.min(max, items.length)}, async () => {
    while (i < items.length) {
      const next = i++;
      results[next] = await action(items[next]);
    }
  }));
  return results;
}

export type Scope = {
  league: League; member_ids: string[]; picks: Pick[]; bracket: Bracket | null;
  week: number; frozen?: { member_id: string; total_points: number }[];
};
type MemberRow = {
  member_id: string; total_points: number; scoring_player_ids: string[];
  player_points: Stats; player_stats: Record<string,Stats>; opponent_member_id?: string; matchup_result: string;
};
type DailyRow = { member_id: string; game_date: string; player_points: Stats; player_stats: Record<string,Stats> };
export type Grade = { week_ends_at: string; members: MemberRow[]; daily: DailyRow[]; event_ids: string[] };
type Event = { id: string; date: string; kickoff: string; seasonType?: number };

async function gamesInWindow(sport: Sport, window: Window, load: Loader, fixtures?: Fixture[], week?: number): Promise<Event[]> {
  const days = daysOf(window);
  const boards = await mapLimit(days, 4, async date => {
    const extra = sport === 'CFB' ? '&groups=80&limit=400' : sport === 'NCAAB' ? '&groups=50&limit=400' : '&limit=150';
    const board = await load(`${base}/${paths[sport]}/scoreboard?dates=${date.replaceAll('-','')}${extra}`);
    if (!Array.isArray(board?.events)) throw Error(`Missing schedule for ${date}`);
    return { date, events: board.events };
  });
  const expectedKickoffs = sport === 'EPL' ? fixtures?.filter(f => f.event === week).map(f => Date.parse(f.kickoff_time!)) ?? [] : null;
  const games = new Map<string, Event>();
  for (const { date, events } of boards) for (const event of events) {
    if (sport === 'NCAAB' && !ncaabPool(event)) continue;
    if (expectedKickoffs && !expectedKickoffs.includes(Date.parse(event.date))) continue;
    const status = event.competitions?.[0]?.status?.type ?? event.status?.type;
    // ESPN leaves a closed postponement on the old date with no box data.
    // The actual game is scored on the new date if it belongs to this week.
    if (status?.name === 'STATUS_CANCELED' || (status?.name === 'STATUS_POSTPONED' && status.state === 'post')) continue;
    if (status?.state !== 'post' || !event.id) throw Error('Games still in progress or missing from the schedule');
    if (!games.has(String(event.id))) games.set(String(event.id), { id:String(event.id),date,kickoff:event.date });
  }
  if (!games.size) throw Error('No finished game boxes for this week');
  if (expectedKickoffs && [...games.values()].map(g => Date.parse(g.kickoff)).sort().join()
      !== expectedKickoffs.sort().join()) throw Error('ESPN schedule differs from the official EPL matchweek');
  return [...games.values()];
}

function addLine(totals: Map<string, AthleteLine>, line: AthleteLine) {
  const prior = totals.get(line.id);
  if (!prior) {
    totals.set(line.id, { ...line, stats: { ...line.stats } });
    return;
  }
  prior.points += line.points;
  for (const [k,n] of Object.entries(line.stats)) prior.stats[k] = k === '_CFB_FINAL' ? 1 : (prior.stats[k] ?? 0) + n;
}

export async function gradeWeek(scope: Scope, load: Loader, now = new Date(), fixtures?: Fixture[]): Promise<Grade | undefined> {
  const { league, picks, week, bracket, member_ids: memberIDs } = scope;
  const window = scoringWindow(league.sport, league.season, week, league.starts_on, fixtures, now);
  if (!window) return;
  if (memberIDs.length < 2 || new Set(picks.map(p=>p.player_id)).size !== picks.length) throw Error('Invalid draft roster');
  const rosters = new Map(memberIDs.map(id => [id, picks.filter(p => p.member_id === id)]));
  if ([...rosters.values()].some(roster => roster.length !== league.roster_size)) throw Error('Incomplete draft rosters');
  if (league.playoff_version === 1 && !bracket && week > league.total_weeks - (memberIDs.length >= 14 ? 3 : 2)) {
    throw Error('Regular-season seeds are not ready');
  }
  const keep = new Set(picks.map(p => p.player_id));
  const games = await gamesInWindow(league.sport,window,load,fixtures,week);
  const boxes = await mapLimit(games,league.sport === 'EPL' ? 5 : 8, async game => {
    const summary = await load(`${base}/${paths[league.sport]}/summary?event=${game.id}`);
    return finalBox(league.sport,game.id,summary,keep,usesDK(league),load);
  });
  const all = new Map<string,AthleteLine>(), byDay = new Map<string,Map<string,AthleteLine>>();
  for (let i = 0; i < games.length; i++) {
    const date = games[i].date, onDay = byDay.get(date) ?? new Map();
    byDay.set(date,onDay);
    for (const line of boxes[i]) { addLine(all,line); addLine(onDay,line); }
  }
  if (!all.size) throw Error('No rostered athletes in final data');
  const dingers = league.scoring_mode === 'dingers_only';
  const slots = slotRequirements(league), version = scorerVersion(league);
  function memberStats(roster: Pick[], source: Map<string,AthleteLine>, stamp = false) {
    const points: Stats = {}, stats: Record<string,Stats> = {};
    for (const {player_id:id} of roster) {
      const line = source.get(id);
      if (!line) continue;
      points[id] = dingers ? line.stats.HR ?? 0 : line.points;
      stats[id] = stamp ? {...line.stats,_V:version} : line.stats;
    }
    return { player_points:points, player_stats:stats };
  }
  const daily: DailyRow[] = [];
  const members = memberIDs.map(member_id => {
    const roster = rosters.get(member_id)!;
    for (const [game_date, lines] of byDay) {
      const row = memberStats(roster,lines);
      if (Object.keys(row.player_points).length) daily.push({ member_id,game_date,...row });
    }
    const row = memberStats(roster,all,true);
    const scoring_player_ids = scoreLineup(roster,row.player_points,slots,league.scoring_slots);
    const total_points = scoring_player_ids.reduce((sum,id) => sum + row.player_points[id], 0);
    return { member_id,total_points,scoring_player_ids,...row,matchup_result:'tie' } as MemberRow;
  });
  const rows = new Map(members.map(m=>[m.member_id,m]));
  const frozen = new Map(scope.frozen?.map(m=>[m.member_id,m.total_points]));
  const total = (m: MemberRow) => frozen.get(m.member_id) ?? m.total_points;
  for (const pair of weekPairs(league,bracket,week)) {
    const [a,b] = pair.map(id => rows.get(id));
    if (!a || !b || a === b) throw Error('Invalid head-to-head matchup');
    a.opponent_member_id = b.member_id; b.opponent_member_id = a.member_id;
    if (Math.abs(total(a)-total(b)) >= 1e-6) {
      a.matchup_result = total(a)>total(b) ? 'win' : 'loss';
      b.matchup_result = a.matchup_result === 'win' ? 'loss' : 'win';
    }
  }
  return { week_ends_at:window.check,members,daily,event_ids:games.map(g=>g.id) };
}
