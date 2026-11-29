import type { Sport } from './calendar.ts';

export type League = {
  id: string; sport: Sport; season: string; created_at: string; starts_on?: string | null;
  scoring_mode: string; scoring_slots: number; roster_size: number; schedule?: string[][][];
  playoff_version: number; total_weeks: number; scoring_start_week: number;
} & Partial<Record<`${'nba' | 'epl' | 'nfl'}_${string}_starters` | 'pitcher_slots' | 'batter_slots', number | null>>;
export type Pick = { player_id: string; player_position: string; player_team: string; member_id: string };
export type Bracket = { seeds: string[]; regular_end_week: number; round_winners: Record<string, string>; member_count: number };
type Slot = readonly string[];
export const usesDK = (league: League) => ['NHL', 'EPL', 'NCAAB'].includes(league.sport)
  || Date.parse(league.created_at) >= (league.sport === 'NBA' ? 1785542400000 : 1792324800000);
export const scorerVersion = (league: League) => Date.parse(league.created_at) >= (league.sport === 'NBA' ? 1785542400000 : 1792324800000)
  ? league.sport === 'NBA' ? 4 : 3 : 2;

export function slotRequirements(l: League): Slot[] {
  const slots: Slot[] = [];
  const add = (n: number, ...eligible: string[]) => {
    if (!Number.isInteger(n) || n < 0 || n > l.roster_size) throw Error('Invalid roster slots');
    for (let i = 0; i < n; i++) slots.push(eligible);
  };
  const bats = l.batter_slots ?? 6, pitchers = l.pitcher_slots ?? 2, standard = l.nba_pg_starters == null;
  switch (l.sport) {
    case 'NFL': case 'CFB':
      add(l.nfl_qb_starters ?? 1, 'QB'); add(l.nfl_rb_starters ?? 2, 'RB');
      add(l.nfl_wr_starters ?? 2, 'WR'); add(l.nfl_te_starters ?? 1, 'TE');
      add(l.nfl_flex_starters ?? 2, 'RB', 'WR', 'TE');
      add(l.nfl_sflex_starters ?? 0, 'QB', 'RB', 'WR', 'TE');
      break;
    case 'NBA': case 'NCAAB':
      add(l.nba_pg_starters ?? 1, 'PG', 'G'); add(standard ? 1 : l.nba_sg_starters ?? 1, 'SG', 'G');
      add(standard ? 1 : l.nba_sf_starters ?? 1, 'SF', 'F'); add(standard ? 1 : l.nba_pf_starters ?? 1, 'PF', 'F');
      add(standard ? 1 : l.nba_c_starters ?? 1, 'C');
      add(standard ? Math.max(0, bats + pitchers - 5) : l.nba_flex_starters ?? 3, 'PG', 'SG', 'SF', 'PF', 'C', 'G', 'F');
      break;
    case 'NHL':
      add(l.nba_pg_starters ?? 2, 'C'); add(standard ? 2 : l.nba_sg_starters ?? 2, 'W');
      add(standard ? 2 : l.nba_sf_starters ?? 2, 'D'); add(standard ? 1 : l.nba_pf_starters ?? 1, 'G');
      add(standard ? Math.max(0, bats + pitchers - 7) : l.nba_flex_starters ?? 2, 'C', 'W', 'D');
      break;
    case 'MLB':
      if (l.scoring_mode !== 'dingers_only') add(pitchers, 'SP', 'P');
      add(bats, 'C', '1B', '2B', '3B', 'SS', 'LF', 'CF', 'RF', 'OF', 'DH');
      break;
    case 'EPL':
      add(l.epl_gk_starters ?? 1, 'GK'); add(l.epl_def_starters ?? 3, 'DEF');
      add(l.epl_mid_starters ?? 4, 'MID'); add(l.epl_fwd_starters ?? 2, 'FWD');
      add(l.epl_flex_starters ?? 1, 'DEF', 'MID', 'FWD');
      break;
  }
  return slots;
}

export function scoreLineup(roster: Pick[], points: Record<string, number>, slots: Slot[], fallback: number): string[] {
  const players = roster.filter(p => points[p.player_id] !== undefined)
    .sort((a, b) => points[b.player_id] - points[a.player_id] || a.player_id.localeCompare(b.player_id));
  if (!slots.length) return players.slice(0, fallback).map(p => p.player_id);
  // Highest-scoring players first. Move earlier picks to another legal slot
  // when it allows one more rostered player to contribute.
  const owners: (Pick | undefined)[] = new Array(slots.length);
  function place(p: Pick, seen: Set<number>): boolean {
    const eligible = p.player_position.split('/');
    const fits = (s: Slot) => s.includes(p.player_position) || eligible.some(pos => s.includes(pos));
    const free = slots.findIndex((s, i) => !seen.has(i) && !owners[i] && fits(s));
    if (free >= 0) {
      seen.add(free); owners[free] = p; return true;
    }
    for (let i = 0; i < slots.length; i++) {
      if (seen.has(i) || !fits(slots[i])) continue;
      seen.add(i);
      const current = owners[i];
      if (!current || place(current, seen)) { owners[i] = p; return true; }
    }
    return false;
  }
  for (const player of players) place(player, new Set());
  // The app's fallback uses ordered position, then flex, for single-tag rosters.
  if (owners.filter(Boolean).length < slots.length && !players.some(p => p.player_position.includes('/'))) {
    const remaining = players.slice();
    return slots.flatMap(s => {
      const i = remaining.findIndex(p => s.includes(p.player_position));
      return i < 0 ? [] : [remaining.splice(i, 1)[0].player_id];
    });
  }
  return owners.flatMap(p => p ? [p.player_id] : []);
}

export function weekPairs(league: League, bracket: Bracket | null, week: number): string[][] {
  const count = bracket?.member_count ?? 0;
  if (!bracket || week <= bracket.regular_end_week) {
    return league.scoring_mode === 'dingers_only' ? [] : league.schedule?.[week - 1] ?? [];
  }
  const [a,b,c,d,e,f] = bracket.seeds;
  const wins = bracket.round_winners;
  if (count <= 6) return [[a,b],[c,d]];
  const first = bracket.regular_end_week + 1;
  const q1 = wins['quarter-1'], q2 = wins['quarter-2'];
  if (count >= 14 && week === first) return [[d,e],[c,f]];
  const semis = count >= 14 ? [[a,q1],[b,q2]] : [[a,d],[b,c]];
  if (semis.flat().some(id => !id)) throw Error('Quarterfinals still pending');
  if (week === league.total_weeks - 1) return semis;
  const s1 = wins['semi-1'], s2 = wins['semi-2'];
  if (!s1 || !s2) throw Error('Semifinals still pending');
  return [[s1,s2],[semis[0].find(id => id !== s1)!,semis[1].find(id => id !== s2)!]];
}
