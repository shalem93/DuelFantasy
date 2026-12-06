import { eventIDs, gradeCFBPlayoffs } from './grade.ts';

const bracket = [
  ['251','68'], ['252','84'], ['2633','2294'], ['2390','2641'],
  ['254','2390'], ['87','2633'], ['61','252'], ['154','251'],
  ['61','154'], ['254','87'], ['61','254'],
];

function game(id: string, teams: string[]) {
  const players = teams.map(team => ({
    team:{ id:team },
    statistics: [
      { name:'passing',labels:['C/ATT','YDS','TD','INT'],totals:['25/35','305','2','1'],
        athletes:[{ athlete:{ id:team },stats:['25/35','305','2','1'] }] },
      { name:'rushing',labels:['CAR'],totals:[],athletes:[] },
      { name:'receiving',labels:['REC'],totals:[],athletes:[] },
    ],
  }));
  return {
    header: { id, competitions:[{ id, competitors:teams.map((team,i)=>({ team:{id:team},winner:i===0 })),
      status:{ type:{state:'post',completed:true,name:'STATUS_FINAL'} } }] },
    boxscore:{ players },
  };
}

async function load(url: string) {
  const id = new URL(url).searchParams.get('event')!;
  return game(id,bracket[eventIDs.findIndex(event => event===id)]);
}

Deno.test('CFP scoring accumulates through all rounds and respects first-round byes', async () => {
  const points = await gradeCFBPlayoffs(load);
  if (points['cfb-61'] !== 66.6 || points['cfb-68'] !== 22.2 || points['cfb-251'] !== 44.4) throw Error('Unexpected CFP totals');
});

Deno.test('CFP grading rejects mismatched rounds and incomplete finals', async () => {
  const badLoaders = [
    (url: string) => url.endsWith(eventIDs[10]) ? Promise.resolve(game(eventIDs[10],['61','87'])) : load(url),
    async (url: string) => {
      const summary = await load(url);
      if (url.endsWith(eventIDs[10])) summary.boxscore.players[1].statistics[0].athletes = [];
      return summary;
    },
  ];
  for (const loader of badLoaders) {
    let rejected = false;
    try { await gradeCFBPlayoffs(loader); } catch { rejected = true; }
    if (!rejected) throw Error('Invalid CFP final was accepted');
  }
});
