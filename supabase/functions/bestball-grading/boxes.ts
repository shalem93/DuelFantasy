import type { Sport } from './calendar.ts';

export type Stats = Record<string, number>;
export type AthleteLine = { id: string; points: number; stats: Stats };
export type Loader = (url: string) => Promise<any>;

function tally(into: Stats, stats: Stats) {
  for (const [key, n] of Object.entries(stats)) into[key] = (into[key] ?? 0) + n;
}
function number(value: unknown): number {
  const n = Number(value ?? 0);
  return Number.isFinite(n) ? n : 0;
}
function seconds(value: unknown): number {
  const [m, s] = String(value ?? '').split(':');
  return number(m) * 60 + number(s);
}
const plus = (condition: boolean, score: number) => condition ? score : 0;

const footballFields: Record<string, Record<string, string>> = {
  passing: { YDS: 'PYDS', TD: 'PTD', INT: 'INT' },
  rushing: { CAR: 'CAR', YDS: 'RYDS', TD: 'RTD' },
  receiving: { REC: 'REC', YDS: 'RECYDS', TD: 'RECTD' },
  fumbles: { LOST: 'FUM' }, kickreturns: { TD: 'RETTD' }, puntreturns: { TD: 'RETTD' },
};
export function footballPoints(stats: Stats, dk: boolean): number {
  const n = (k: string) => stats[k] ?? 0;
  const base = 0.04 * n('PYDS') + 4 * n('PTD') - n('INT') + 0.1 * (n('RYDS') + n('RECYDS'))
    + 6 * (n('RTD') + n('RECTD') + n('RETTD')) + n('REC') - n('FUM') * (dk ? 1 : 2);
  return base + (dk ? 3 * ['PYDS', 'RYDS', 'RECYDS'].filter(k => n(k) >= (k === 'PYDS' ? 300 : 100)).length : 0);
}
function checkFootball(teams: any[], allowExtra: boolean) {
  for (const team of teams) for (const [name, label] of [['passing','C/ATT'],['rushing','CAR'],['receiving','REC']]) {
    const group = team.statistics?.find((g: any) => (g.name ?? g.type) === name);
    const col = group?.labels?.indexOf(label);
    if (col == null || col < 0 || !Array.isArray(group.totals) || !Array.isArray(group.athletes)) throw Error('Incomplete football categories');
    if (!group.totals.length && !group.athletes.length) continue;
    const count = (row: any) => {
      const raw = row?.[col];
      if (typeof raw !== 'string' || !raw.length) throw Error('Missing football totals');
      const n = Number(raw.split('/').at(-1));
      if (!Number.isFinite(n)) throw Error('Invalid football totals');
      return n;
    };
    const combined = group.athletes.reduce((n: number, a: any) => n + count(a.stats), 0);
    const expected = count(group.totals);
    if (allowExtra ? combined < expected : combined !== expected) throw Error('Incomplete football player rows');
  }
}
function footballLines(teams: any[], status: any, prefix: string, keep: Set<string>, dk: boolean, cfb: boolean): AthleteLine[] {
  checkFootball(teams, cfb);
  const perAthlete = new Map<string, Stats>();
  for (const team of teams) for (const group of team.statistics ?? []) {
    const kind = String(group.name ?? '').toLowerCase(), fields = footballFields[kind] ?? {};
    for (const a of group.athletes ?? []) {
      const id = prefix + a.athlete?.id;
      if (!keep.has(id)) continue;
      const stats = perAthlete.get(id) ?? {};
      const columns = new Map<string, string>(group.labels.map((l: string, i: number) => [l, a.stats?.[i] ?? '']));
      for (const [source, target] of Object.entries(fields)) tally(stats, { [target]: number(columns.get(source)) });
      if (kind === 'passing') {
        const [cmp, att] = String(columns.get('C/ATT') ?? '').split('/');
        tally(stats, { CMP: number(cmp), PATT: number(att) });
      }
      if (kind === 'receiving' && (columns.has('TGTS') || columns.has('TGT'))) tally(stats, { TGT: number(columns.get('TGTS') ?? columns.get('TGT')) });
      perAthlete.set(id, stats);
    }
  }
  return Array.from(perAthlete, ([id, stats]) => ({
    id, points: footballPoints(stats, dk),
    stats: { ...stats, _ST: 2, _P: number(status.period), _CK: seconds(status.displayClock), ...(cfb ? { _CFB_FINAL: 1 } : {}) },
  }));
}

export function boxPoints(sport: Sport, stats: Stats, dk: boolean, pitcherWin = false, completeGame = false, goalieWin = false, goalieOTLoss = false): number {
  const n = (key: string) => stats[key] ?? 0;
  if (sport === 'NBA' || sport === 'NCAAB') {
    if (!dk) return n('PTS') + 1.2 * n('REB') + 1.5 * n('AST') + 3 * (n('STL') + n('BLK')) - n('TO');
    return n('PTS') + 0.5 * n('3PM') + 1.25 * n('REB') + 1.5 * n('AST') + 2 * (n('STL') + n('BLK'))
      - 0.5 * n('TO') + (n('TD') ? 3 : n('DD') ? 1.5 : 0);
  }
  if (sport === 'NHL') {
    if ('SV' in stats || 'SA' in stats) {
      const saves = n('SV'), ga = n('GA');
      return 0.7 * saves - 3.5 * ga + plus(ga === 0 && saves >= 15, 4) + plus(saves >= 35, 3) + plus(goalieWin, 6) + plus(goalieOTLoss, 2);
    }
    const g = n('G'), a = n('A'), shots = stats.S ?? n('SOG'), blocks = stats.BS ?? n('BLK');
    return 8.5 * g + 5 * a + 1.5 * shots + 1.3 * blocks + 2 * (n('SHG') + n('SHA'))
      + plus(g >= 3, 3) + plus(shots >= 5, 3) + plus(blocks >= 3, 3) + plus(g + a >= 3, 3);
  }
  if (sport !== 'MLB') throw Error('Unsupported box score');
  const k = stats.K ?? n('SO');
  if ('IP' in stats) {
    if (!dk) return 3 * n('IP') + 2 * k + 5 * n('W') - 2 * n('ER') + 5 * n('SV');
    const [whole, partial] = String(n('IP')).split('.');
    const ip = Number(whole) + number(partial) / 3;
    return 2.25 * ip + 2 * k + plus(pitcherWin, 4) - 2 * n('ER') - 0.6 * (n('H') + n('BB'))
      + plus(completeGame && ip >= 5, 2.5 + plus(n('R') === 0, 2.5) + plus(n('H') === 0, 5));
  }
  return 3 * Math.max(0,n('H')-n('2B')-n('3B')-n('HR')) + 5 * n('2B') + 8 * n('3B') + 10 * n('HR')
    + 2 * (n('RBI')+n('R')+n('BB')) + 5 * n('SB') - (dk ? 0 : 0.5 * k);
}

function soccerPosition(raw: string): string {
  const full = raw.trim().toUpperCase(), base = full.split('-')[0];
  if (['G','GK'].includes(base) || full.includes('KEEPER')) return 'GK';
  if (['D','DEF','CB','CD','LB','RB','LWB','RWB','WB','SW'].includes(base) || /DEFENDER|BACK/.test(full)) return 'DEF';
  if (['F','FWD','ST','CF','LW','RW','SS'].includes(base) || /FORWARD|STRIKER|WINGER/.test(full)) return 'FWD';
  return 'MID';
}

async function soccerLines(summary: any, comp: any, event: string, keep: Set<string>, load: Loader): Promise<AthleteLine[]> {
  if (summary.rosters?.length !== 2 || comp.competitors?.length !== 2) throw Error('Missing soccer roster box');
  const lines: AthleteLine[] = [];
  for (const team of summary.rosters) {
    if (!Array.isArray(team.roster) || !team.roster.length || !team.team?.id) throw Error('Missing soccer players');
    const own = comp.competitors.find((c: any) => c.homeAway === team.homeAway);
    const other = comp.competitors.find((c: any) => c.homeAway !== team.homeAway);
    if (own?.score == null || other?.score == null) throw Error('Missing soccer result');
    for (const player of team.roster) {
      const athlete = player.athlete?.id, id = 'epl-' + athlete;
      if (!keep.has(id) || !(player.active || player.starter || player.subbedIn)) continue;
      if (!Array.isArray(player.stats)) throw Error('Missing soccer player statistics');
      const position = soccerPosition(player.position?.abbreviation ?? player.position?.displayName ?? 'M');
      const stats: Stats = Object.fromEntries(player.stats.map((s: any) => [s.name, number(s.value ?? s.displayValue)]));
      const detail = await load(`https://sports.core.api.espn.com/v2/sports/soccer/leagues/eng.1/events/${event}/competitions/${event}/competitors/${team.team.id}/roster/${athlete}/statistics/0`);
      if (!Array.isArray(detail?.splits?.categories)) throw Error('Missing soccer detail statistics');
      const data: Stats = Object.fromEntries(detail.splits.categories.flatMap((c: any) => (c.stats ?? []).map((s: any) => [s.name, number(s.value)])));
      const s = (key: string) => stats[key] ?? 0, d = (key: string) => data[key] ?? 0;
      const out: Stats = { G:s('totalGoals'), A:s('goalAssists'), SOT:s('shotsOnTarget'), SH:s('totalShots'), SV:s('saves'),
        YC:s('yellowCards'), RC:s('redCards'), TKL:d('effectiveTackles'), INT:d('interceptions'), CRS:d('accurateCrosses'),
        PAS:d('accuratePasses'), FD:s('foulsSuffered'), FC:s('foulsCommitted') };
      let points = out.G*10 + out.A*6 + out.SOT + out.SH + out.CRS*0.7 + d('shotAssists') + out.PAS*0.02
        + out.FD - out.FC*0.5 + out.TKL + out.INT*0.5 - out.YC*1.5 - out.RC*3;
      if (position === 'DEF' || position === 'GK') out.CS = Number(number(other.score) === 0);
      if (position === 'DEF') points += 3*out.CS;
      if (position === 'GK') {
        out.GA = s('goalsConceded'); out.W = Number(number(own.score) > number(other.score));
        points += 2*out.SV - 2*out.GA + 5*out.CS + 5*out.W;
      }
      lines.push({ id, points, stats:out });
    }
  }
  return lines;
}

export async function finalBox(sport: Sport, id: string, payload: any, keep: Set<string>, dk: boolean, load: Loader): Promise<AthleteLine[]> {
  const competition = payload?.header?.competitions?.[0];
  if (String(payload?.header?.id ?? competition?.id) !== id || competition?.status?.type?.state !== 'post') {
    throw Error('Wrong or unfinished game summary');
  }
  if (sport === 'EPL') return soccerLines(payload, competition, id, keep, load);
  const teams = payload?.boxscore?.players;
  if (teams?.length !== 2) throw Error('Missing player box scores');
  const prefix = sport.toLowerCase() + '-';
  if (sport === 'NFL' || sport === 'CFB') return footballLines(teams, competition.status, prefix, keep, dk, sport === 'CFB');
  const lines: AthleteLine[] = [];
  for (const team of teams) {
    const groups = team.statistics;
    if (!Array.isArray(groups) || !groups.some((g: any) => g.athletes?.length)) throw Error('Empty player box');
    const competitor = competition.competitors?.find((c: any) => String(c.team?.id ?? c.id) === String(team.team?.id));
    for (const group of groups) {
      if (!Array.isArray(group.labels) || !Array.isArray(group.athletes)) continue;
      const toi = group.labels.indexOf('TOI');
      const goalieGroup = sport === 'NHL' && String(group.type ?? group.name ?? '').toLowerCase().includes('goal') && toi >= 0;
      const goalieID = goalieGroup ? group.athletes.reduce((best: any, a: any) =>
        !best || seconds(a.stats?.[toi]) > seconds(best.stats?.[toi]) ? a : best, null)?.athlete?.id : undefined;
      for (const row of group.athletes) {
        const player = prefix + row.athlete?.id;
        if (!keep.has(player) || row.didNotPlay) continue;
        if (!Array.isArray(row.stats) || row.stats.length === 0) continue;
        const stats: Stats = Object.fromEntries(group.labels.slice(0,row.stats.length).map((label: string, i: number) => [label, number(row.stats[i])]));
        if (sport === 'NBA' || sport === 'NCAAB') {
          stats['3PM'] = number(String(row.stats[group.labels.indexOf('3PT')] ?? '').split('-')[0]);
          const double = ['PTS','REB','AST','STL','BLK'].filter(k => (stats[k] ?? 0) >= 10).length;
          stats.DD = Number(double >= 2); stats.TD = Number(double >= 3);
        }
        if (sport === 'NHL' && 'S' in stats) stats.SOG = stats.S;
        const decision = row.notes?.find((n: any) => n.type === 'pitchingDecision')?.text ?? '';
        const goalieWin = goalieID != null && row.athlete?.id === goalieID && competitor?.winner === true;
        const goalieOTLoss = goalieID != null && row.athlete?.id === goalieID && competitor?.winner === false && competition.status.period > 3;
        const points = boxPoints(sport, stats, dk, decision.startsWith('W'), group.athletes.length === 1, goalieWin, goalieOTLoss);
        lines.push({ id: player, points, stats });
      }
    }
  }
  return lines;
}
