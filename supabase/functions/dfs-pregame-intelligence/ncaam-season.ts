import type { Fact, Game, Player } from './core.ts';

export type SeasonForm = { games: number; average: number; minutes: number; season: number; game_id: string; as_of: string; played_events?: string[]; recent_team_games?: string[] };
function seasonAt(start: string): number {
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/New_York', year: 'numeric', month: '2-digit' }).formatToParts(new Date(start));
  return Number(parts.find(p => p.type === 'year')!.value) + (Number(parts.find(p => p.type === 'month')!.value) >= 8 ? 1 : 0);
}
export function validSeasonForm(form: SeasonForm | undefined, game: Game, now: Date): form is SeasonForm {
  return !!form && form.game_id === game.id && form.season === seasonAt(game.start) && Number.isInteger(form.games) && form.games >= 0
    && (form.recent_team_games === undefined || Array.isArray(form.recent_team_games) && form.recent_team_games.every(id => typeof id === 'string'))
    && (form.played_events === undefined || Array.isArray(form.played_events) && form.played_events.every(id => typeof id === 'string'))
    && Number.isFinite(form.average) && Number.isFinite(form.minutes) && form.minutes >= 0
    && Number.isFinite(Date.parse(form.as_of)) && Date.parse(form.as_of) < Date.parse(game.start) && Date.parse(form.as_of) <= now.getTime();
}
export function seasonEstimate(form: SeasonForm, baseline: number): number {
  const confidence = Math.min(0.9, 0.6 + Math.min(form.games, 3) * 0.1);
  return Math.max(0, form.average * confidence + Math.max(0, Number.isFinite(baseline) ? baseline : 0) * (1 - confidence));
}

/** The team's last completed games strictly before the target, never its
 * current box score. Unknown schedules supply no negative eligibility proof. */
export function recentTeamGames(payload: any, game: Game, now: Date): string[] | undefined {
  const season = seasonAt(game.start), cutoff = Math.min(now.getTime(), Date.parse(game.start) - 1);
  if (payload?.season?.year !== season || !Array.isArray(payload.events)) return undefined;
  return payload.events.filter((e: any) => String(e.id) !== game.id && Number.isFinite(Date.parse(e.date))
    && Date.parse(e.date) < cutoff && Date.parse(e.date) >= Date.parse(`${season - 1}-08-01T04:00:00Z`)
    && e.competitions?.[0]?.status?.type?.state === 'post')
    .sort((a: any,b: any) => Date.parse(b.date)-Date.parse(a.date)).slice(0,3).map((e: any) => String(e.id));
}
export function missedRecentGames(form: SeasonForm | undefined): number {
  let count = 0;
  for (const id of form?.recent_team_games ?? []) {
    if (form?.played_events?.includes(id)) break;
    count++;
  }
  return count;
}

/** Full completed current-season appearances, never the target game, live rows,
 * last year's FPPG, exhibitions or DNPs. ESPN's ending-year season is explicit. */
export function ncaamSeasonFacts(payload: any, player: Player, game: Game, now: Date, schedule?: any): Record<string, Fact> {
  if (!/^ncaam-\d+$/.test(player.id) || player.game_id !== game.id || Date.parse(game.start) <= now.getTime()) return {};
  const season = seasonAt(game.start);
  const seasonFilter = (payload?.filters ?? []).find((f: any) => f.name === 'season');
  if (String(seasonFilter?.value) !== String(season) || !Array.isArray(payload.seasonTypes)
    || !payload.events || typeof payload.events !== 'object' || Array.isArray(payload.events)) return {};
  const labels: string[] = payload?.labels ?? [];
  if (!['PTS','MIN','REB','AST','STL','BLK','TO','3PT'].every(label => labels.includes(label))) return {};
  const cutoff = Math.min(now.getTime(), Date.parse(game.start) - 1);
  const seen = new Set<string>();
  let count = 0, fantasy = 0, minutes = 0;
  const played: string[] = [], recent = recentTeamGames(schedule, game, now);
  for (const type of payload.seasonTypes ?? []) for (const category of type.categories ?? []) {
    const name = `${type.displayName ?? ''} ${category.displayName ?? ''}`.toLowerCase();
    if (/preseason|all-star|exhibition/.test(name) || ['1','4'].includes(String(category.splitType))) continue;
    if (!/regular season|postseason/.test(name) && !['2','3'].includes(String(category.splitType))) continue;
    for (const row of category.events ?? []) {
      const id = String(row.eventId ?? '');
      const event = payload.events?.[id];
      const date = Date.parse(event?.gameDate ?? '');
      if (!id || id === game.id || seen.has(id) || !['W','L','T'].includes(String(event?.gameResult).toUpperCase())
        || !Number.isFinite(date) || date > cutoff || date < Date.parse(`${season - 1}-08-01T04:00:00Z`)) continue;
      if (!Array.isArray(row.stats) || row.stats.length !== labels.length) continue;
      const value = (label: string) => row.stats[labels.indexOf(label)];
      const min = String(value('MIN'));
      if (!/^\d+(?:\.\d+|:\d{2})?$/.test(min)) continue;
      const raw = ['PTS','REB','AST','STL','BLK','TO'].map(label => String(value(label)).trim());
      if (raw.some(v => !/^\d+$/.test(v))) continue;
      const numbers = raw.map(Number);
      if (numbers.some(n => !Number.isFinite(n)) || !/^\d+-\d+$/.test(String(value('3PT')))) continue;
      const [pts, reb, ast, stl, blk, tov] = numbers;
      const threes = Number(String(value('3PT')).split('-')[0]);
      const doubles = [pts,reb,ast,stl,blk].filter(n => n >= 10).length;
      fantasy += pts + threes * 0.5 + reb * 1.25 + ast * 1.5 + stl * 2 + blk * 2 - tov * 0.5 + (doubles >= 3 ? 3 : doubles >= 2 ? 1.5 : 0);
      const parts = min.split(':').map(Number);
      minutes += parts[0] + (parts.length === 2 ? parts[1] / 60 : 0);
      if (parts[0] > 0 || parts[1] > 0 || numbers.some(n => n > 0)) played.push(id);
      count++; seen.add(id);
    }
  }
  if (!count && (recent?.length ?? 0) < 2) return {};
  return { [player.id]: { season_form: { games: count, average: count ? fantasy / count : 0, minutes: count ? minutes / count : 0,
    season, game_id: game.id, as_of: new Date(cutoff).toISOString(), played_events: played, recent_team_games: recent }, source: 'espn-current-season' } };
}
