import { finalBox, type Loader } from '../bestball-grading/boxes.ts';

export const eventIDs = [
  '401874295', '401874296', '401874297', '401874298',
  '401874299', '401874320', '401874342', '401874321',
  '401874300', '401874301', '401874322',
] as const;

const seed = ['61','254','87','154','251','2633','2390','252','84','2641','2294','68'];
const summary = 'https://site.api.espn.com/apis/site/v2/sports/football/college-football/summary?event=';

type Game = { teams: string[]; winner: string; points: Record<string, number> };
const matchWinner = (games: Game[], a: string, b: string): string => {
  const matches = games.filter(game => game.teams.includes(a) && game.teams.includes(b));
  if (matches.length !== 1) throw Error('The box scores do not match the CFP bracket');
  return matches[0].winner;
};

export async function gradeCFBPlayoffs(load: Loader): Promise<Record<string, number>> {
  const games: Game[] = [];
  // Limit simultaneous summary requests and stop immediately when a game is incomplete.
  for (let index = 0; index < eventIDs.length; index += 4) {
    const batch = await Promise.all(eventIDs.slice(index, index + 4).map(async id => {
      const payload = await load(summary + id);
      const competition = payload?.header?.competitions?.[0];
      const status = competition?.status?.type;
      const competitors = competition?.competitors;
      const groups = payload?.boxscore?.players;
      if (String(competition?.id) !== id || status?.state !== 'post' ||
          status?.completed !== true || !String(status?.name).startsWith('STATUS_FINAL') ||
          competitors?.length !== 2 || groups?.length !== 2) throw Error('A CFP final box score is unavailable');
      const teams: string[] = competitors.map((row: any) => String(row.team?.id));
      const boxTeams: string[] = groups.map((row: any) => String(row.team?.id));
      const winners = competitors.filter((row: any) => row.winner === true);
      if (new Set(teams).size !== 2 || !teams.every(team => seed.includes(team) && boxTeams.includes(team)) ||
          winners.length !== 1) throw Error('The box score has mismatched teams or winner');
      const playerIDs = new Set<string>();
      for (const group of groups) for (const stat of group.statistics ?? []) for (const entry of stat.athletes ?? []) {
        const athleteID = entry.athlete?.id;
        if (athleteID) playerIDs.add('cfb-' + athleteID);
      }
      const lines = await finalBox('CFB',id,payload,playerIDs,true,load);
      if (!lines.length) throw Error('A CFP player box score is empty');
      return { teams, winner: String(winners[0].team.id), points: Object.fromEntries(lines.map(line => [line.id,line.points])) };
    }));
    games.push(...batch);
  }

  const first = games.slice(0,4), quarter = games.slice(4,8), semifinal = games.slice(8,10);
  const firstWinners = [[12,5],[9,8],[11,6],[10,7]].map(([a,b]) => matchWinner(first,seed[a-1],seed[b-1]));
  const quarterWinners = [4,1,3,2].map((s,index) => matchWinner(quarter,firstWinners[index],seed[s-1]));
  const finalistA = matchWinner(semifinal,quarterWinners[0],quarterWinners[1]);
  const finalistB = matchWinner(semifinal,quarterWinners[2],quarterWinners[3]);
  matchWinner(games.slice(10),finalistA,finalistB);

  const totals: Record<string, number> = {};
  for (const game of games) for (const [id, points] of Object.entries(game.points)) totals[id] = (totals[id] ?? 0) + points;
  for (const id of Object.keys(totals)) totals[id] = Math.round(totals[id] * 100) / 100;
  return totals;
}
