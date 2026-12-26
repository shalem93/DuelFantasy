import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { type Scope, type Signal, type Player, type Bot, rotowireNBA, draftKingsFacts, espnFacts, signalsFor, repairBots, effectiveProjection, materialKey, footballOpportunity, fits, officialGame, newsRoleFacts, nflDepthFacts, mergeFacts } from './core.ts';
const start = '2026-11-03T00:30:00Z';
const now = new Date('2026-11-03T00:15:00Z');
function player(id: string, projection = 15, salary = 4000, position = 'PG', team = 'IND'): Player {
  return { id, name: id, team, position, salary, projection, game_id: '401909909' };
}
function scope(players: Player[], sport = 'NBA'): Scope {
  return { tournament_id: 'test', sport, games: [{ id: '401909909', start, away: 'ATL', home: 'IND' }], players, slots: null, salary_cap: 50000, is_single_game: false };
}
const braden = { ...player('nba-4433213', 1.5, 3100), name: 'Braden Smith' };
const html = readFileSync(new URL('../../../GameOnTests/Fixtures/nba-pregame-atl-ind-20261102.html', import.meta.url), 'utf8');

test('reported minimum-price starter gets a role estimate without using his final 47 FPTS', () => {
  const s = scope([braden]);
  const facts = rotowireNBA(html, s, now);
  assert.equal(facts[braden.id].starter, true);
  const signals = signalsFor(s, facts, now);
  assert.equal(signals[braden.id].projection, 24);
  assert.equal(effectiveProjection(braden, signals, s.games), 24);
  assert.equal(braden.salary, 3100);
  assert.equal(braden.projection, 1.5);
});

test('same name on another team, date, game or ambiguous identity never receives the role', () => {
  assert.deepEqual(rotowireNBA(html, scope([{ ...braden, team: 'ATL' }]), now), {});
  assert.deepEqual(rotowireNBA(html.replace('data-gamedate="2026-11-02"','data-gamedate="2026-11-01"'), scope([braden]), now), {});
  assert.deepEqual(rotowireNBA(html, { ...scope([braden]), games: [{ id: 'other', start, away: 'ATL', home: 'IND' }] }, now), {});
  assert.deepEqual(rotowireNBA(html, scope([braden, { ...braden, id: 'same-name' }]), now), {});
});

test('expected lineups are not confirmed and post-lock reads produce no new facts', () => {
  const expected = rotowireNBA(html.replaceAll('is-confirmed','is-expected'), scope([braden]), now);
  assert.notEqual(expected[braden.id].starter, true);
  assert.deepEqual(rotowireNBA(html, scope([braden]), new Date(start)), {});
});

test('fresh inactives win over a conflicting confirmed lineup', () => {
  const s = scope([braden]);
  const sig = signalsFor(s, { [braden.id]: { starter: true, out: true, source: 'draftkings-board' } }, now);
  assert.equal(sig[braden.id].projection, 0);
  assert.equal(sig[braden.id].out, true);
});

test('a failed/empty feed retains the last good snapshot, and missing availability cannot clear OUT', () => {
  const s = scope([braden]);
  s.signals = signalsFor(s, { [braden.id]: { out: true, source: 'espn-pregame' } }, now);
  assert.deepEqual(signalsFor(s, {}, new Date(now.getTime() + 30000)), s.signals);
  assert.equal(signalsFor(s, { [braden.id]: { average: 3, source: 'draftkings-board' } }, now)[braden.id].out, true);
  assert.equal(signalsFor(s, { [braden.id]: { available: true, out: false, source: 'draftkings-board' } }, now)[braden.id].out, false);
  const oldOut = scope([{ ...braden, injury: 'O' }]);
  assert.equal(signalsFor(oldOut, { [braden.id]: { out: false, source: 'draftkings-board' } }, now)[braden.id].out, true);
});

test('injury opportunity lifts the replacement starter without a salary-based prediction', () => {
  const injured = player('injured');
  const s = scope([braden, injured]);
  const sig = signalsFor(s, { [braden.id]: { starter: true, source: 'rotowire-confirmed-lineups' }, injured: { out: true, source: 'draftkings-board' } }, now);
  assert.equal(sig[braden.id].projection, 25);
  assert.equal(s.players[0].salary, 3100);
});

test('DraftKings captain duplicates use one identity, one average, and never current FPTS', () => {
  const s = scope([braden]);
  const row = { playerId: 123, displayName: 'Braden Smith', teamAbbreviation: 'IND', competition: { startTime: start }, status: 'None', draftStatAttributes: [{ id: 745, value: '1.5' }, { id: 0, value: 47 }] };
  const payload = { draftStats: [{ id: 745, abbr: 'FPPG' }], draftables: [row, { ...row, salary: 4650 }] };
  assert.equal(draftKingsFacts(payload, s, now)[braden.id].average, 1.5);
  assert.deepEqual(draftKingsFacts({ ...payload, draftables: [row, { ...row, playerId: 456 }] }, s, now), {});
  assert.deepEqual(draftKingsFacts({ ...payload, draftables: [{ ...row, teamAbbreviation: 'ATL' }] }, s, now), {});
  assert.deepEqual(draftKingsFacts({ ...payload, draftables: [{ ...row, competition: { startTime: '2026-11-04T00:30:00Z' } }] }, s, now), {});
});

test('ESPN final/live stats never supply a pregame role; wrong event IDs are rejected', () => {
  const s = scope([braden]);
  const payload = { header: { id: '401909909', competitions: [{ date: start, status: { type: { state: 'post' } } }] }, boxscore: { players: [] } };
  assert.deepEqual(espnFacts(payload, s, s.games[0], now), {});
  payload.header.competitions[0].status.type.state = 'pre'; payload.header.id = 'other';
  assert.deepEqual(espnFacts(payload, s, s.games[0], now), {});
});

test('replacement quarterbacks gain opportunity after an inactive ahead of them', () => {
  const first = { ...player('qb1', 20, 8000, 'QB'), nfl_depth_rank: 1 };
  const backup = { ...player('qb2', 0, 3000, 'QB'), nfl_depth_rank: 2 };
  const s = scope([first, backup], 'NFL');
  const facts = footballOpportunity(s, { qb1: { out: true, source: 'draftkings-board' } });
  const sig = signalsFor(s, facts, now);
  assert.equal(sig.qb1.projection, 0); assert.equal(sig.qb2.projection, 16);
  assert.equal(sig.qb2.starter, false); // inferred opportunity, not fabricated confirmation
});

test('announced NHL goalie replaces the earlier probable and preserves OUT designations', () => {
  const old = { ...player('nhl-1', 18, 8000, 'G'), starting_goalie: true };
  const replacement = player('nhl-2', 0, 7000, 'G');
  const s = scope([old, replacement], 'NHL');
  const data = { header: { id: '401909909', competitions: [{ date: start, status: { type: { state: 'pre' } }, competitors: [{ probables: [{ athlete: { id: '2' } }] }] }] } };
  const facts = espnFacts(data, s, s.games[0], now); const sig = signalsFor(s, facts, now);
  assert.equal(sig['nhl-1'].out, true); assert.equal(sig['nhl-2'].starter, true); assert.equal(sig['nhl-2'].projection, 10);
});

test('open slots improve, expensive downgrades do not, and output is deterministic', () => {
  const players = [player('a', 15), player('b', 16), player('c', 17), player('d', 18), braden, player('expensive-bad', 2, 20000)];
  const s = scope(players); const sig = signalsFor(s, { [braden.id]: { starter: true, source: 'fixture' } }, now);
  const bots = [{ name: 'bot', player_ids: ['a','b','c','d'] }];
  const repaired = repairBots(s, bots, sig, now);
  assert.ok(repaired[0].player_ids.includes(braden.id));
  assert.ok(!repaired[0].player_ids.includes('expensive-bad'));
  assert.deepEqual(repairBots(s, bots, sig, now), repaired);
  assert.deepEqual(bots[0].player_ids, ['a','b','c','d']);
});

test('salary/MVP cost, positions, uniqueness and pinned players survive all 13 sports', () => {
  for (const sport of ['NBA','WNBA','NCAAM','NFL','CFB','MLB','NHL','EPL','UCL','WC','PGA','UFC','NASCAR']) {
    const position = ['NFL','CFB'].includes(sport) ? 'WR' : sport === 'MLB' ? 'OF' : sport === 'NHL' ? 'W' : ['EPL','UCL','WC'].includes(sport) ? 'MID' : 'PG';
    const players = ['a','b','c','d'].map(id => player(id, 10, 4000, position));
    players.push(player('cheap-good', 30, 1000, position), player('too-expensive', 50, 60000, position));
    const s = { ...scope(players, sport), slots: [position,position,position,position], salary_cap: 20000, is_single_game: true };
    s.games.push({ id: 'started', start: '2026-11-02T23:00:00Z', away: 'X', home: 'Y' }); players[0].game_id = 'started';
    const bots = [{ name: 'bot', player_ids: ['a','b','c','d'] }];
    const result = repairBots(s, bots, {}, now)[0];
    assert.equal(result.player_ids[0], 'a', sport);
    assert.equal(new Set(result.player_ids).size, 4, sport);
    const cost = result.player_ids.reduce((sum,id,i) => sum + players.find(p=>p.id===id)!.salary*(i===0 ? 1.5:1),0);
    assert.ok(cost <= 20000, `${sport} cost ${cost}`);
    assert.deepEqual(repairBots(s, bots, {}, new Date('2026-11-03T01:00:00Z')), bots, sport);
  }
});

test('locked games retain their original pregame facts and late observations are ignored', () => {
  const s = scope([braden]); s.signals = signalsFor(s, { [braden.id]: { starter: true, source: 'fixture' } }, now);
  assert.deepEqual(signalsFor(s, { [braden.id]: { out: true, source: 'late' } }, new Date(start)), s.signals);
  const invalid = { ...s.signals[braden.id], observed_at: start, projection: 47 };
  assert.equal(effectiveProjection(braden, { [braden.id]: invalid }, s.games), 1.5);
  assert.equal(effectiveProjection(braden, { [braden.id]: { ...invalid, observed_at: 'invalid' } }, s.games), 1.5);
});

test('a refresh timestamp alone does not churn the field', () => {
  const s = signalsFor(scope([braden]), { [braden.id]: { starter: true, source: 'fixture' } }, now);
  assert.equal(materialKey(s), materialKey({ [braden.id]: { ...s[braden.id], observed_at: '2026-11-03T00:16:00Z' } }));
});

test('soccer FLEX excludes goalkeepers, college G/F slots and baseball pitcher slots stay legal', () => {
  assert.equal(fits(player('x', 20, 3000, 'GK'), 'FLEX', 'EPL'), false);
  assert.equal(fits(player('x', 20, 3000, 'G/F'), 'F', 'NCAAM'), true);
  assert.equal(fits(player('x', 20, 3000, 'SP'), 'UTIL', 'MLB'), false);
  assert.equal(fits(player('x', 20, 3000, 'QB'), 'SFLEX', 'CFB'), true);
  assert.equal(fits(player('x', 20, 3000, 'DST'), 'SFLEX', 'CFB'), false);
});

 test('official schedule verification requires the exact event and keeps started games closed', () => {
  const data = { header: { id: 'other', competitions: [{ id: 'g', date: start, status: { type: { state: 'in' } } }] } };
  assert.deepEqual(officialGame(data, 'g'), { start, state: 'in' });
  assert.equal(officialGame(data, 'missing'), null);
  assert.equal(officialGame({}, 'g'), null);
 });

 test('fresh availability can clear an old manifest OUT and mass scratches are all replaced', () => {
  const originals = ['a','b','c','d'].map(id => player(id));
  const replacements = ['e','f','g','h'].map(id => ({...player(id,24,3000),injury:'O'}));
  const s = scope([...originals,...replacements]);
  const facts = Object.fromEntries([...originals.map(p=>[p.id,{out:true,source:'fixture'}]),...replacements.map(p=>[p.id,{starter:true,available:true,source:'fixture'}])]);
  const sig = signalsFor(s,facts,now);
  const bot = repairBots(s,[{name:'bot',player_ids:originals.map(p=>p.id)}],sig,now)[0];
  assert.ok(bot.player_ids.every(id=>replacements.some(p=>p.id===id)));
 });

 test('timestamped explicit replacement announcements can promote a cheap rookie in any sport', () => {
  const qb={...player('new-qb',0,1000,'QB'),name:'Austin Murray'}; const s=scope([qb],'CFB');
  const data={articles:[{published:'2026-11-03T00:10:00Z',headline:'Austin Murray will start against Indiana'}]};
  const facts=newsRoleFacts(data,s,s.games[0],now);
  assert.equal(signalsFor(s,facts,now)[qb.id].projection,16);
  assert.deepEqual(newsRoleFacts({...data,articles:[{...data.articles[0],published:start}]},s,s.games[0],now),{});
  assert.deepEqual(newsRoleFacts({articles:[{...data.articles[0],headline:'Austin Murray scored 47 points last night'}]},s,s.games[0],now),{});
 });

test('NFL Main promotes only the healthy lead back after the chart already omitted the starter', () => {
  const irving = { ...player('irving', 18.6, 7600, 'RB', 'TB'), injury: 'O', nfl_depth_rank: 0 };
  const tucker = { ...player('tucker', 4.8, 4200, 'RB', 'TB'), nfl_depth_rank: 1 };
  const reserve = { ...player('reserve', 5.2, 4000, 'RB', 'TB'), nfl_depth_rank: 2 };
  const s = scope([irving, tucker, reserve], 'NFL');
  const facts = footballOpportunity(s, {});
  assert.equal(facts.irving.out, true);
  assert.equal(facts.reserve, undefined);
  const sig = signalsFor(s, facts, now);
  assert.equal(sig.tucker.projection, 14.9);
  assert.equal(sig.tucker.starter, false);
  assert.equal(tucker.projection, 4.8);
  assert.deepEqual(footballOpportunity({ ...s, games: [] }, {}), {});
  assert.deepEqual(footballOpportunity(s, { irving: { available: true, source: 'board' } }).tucker, undefined);
  assert.equal(footballOpportunity(s, { tucker: { out: true, source: 'board' } }).tucker.lead_back_floor, undefined);
  assert.equal(footballOpportunity(s, { tucker: { questionable: true, source: 'board' } }).tucker.lead_back_floor, undefined);
  assert.equal(footballOpportunity({ ...s, is_single_game: true }, {}).tucker.lead_back_floor, facts.tucker.lead_back_floor);
  assert.equal(footballOpportunity(scope([{ ...irving, salary: 4000 }, tucker], 'NFL'), {}).tucker, undefined);
  assert.equal(footballOpportunity(scope([{ ...irving, game_id: 'other' }, tucker], 'NFL'), {}).tucker, undefined);
  assert.equal(footballOpportunity(scope([{ ...irving, team: 'NO' }, tucker], 'NFL'), {}).tucker, undefined);
});

test('NFL late scratch repairs unlocked RB slots, never the locked lineup or a healthy RB1', () => {
  const first = { ...player('first', 18, 7600, 'RB'), nfl_depth_rank: 1 };
  const backup = { ...player('backup', 4, 4200, 'RB'), nfl_depth_rank: 2 };
  const other = { ...player('other', 6, 4000, 'RB'), nfl_depth_rank: 3 };
  const s = { ...scope([first, backup, other], 'NFL'), slots: ['RB'] };
  const facts = footballOpportunity(s, { first: { out: true, source: 'board' }, backup: { average: 3, source: 'board' } });
  const sig = signalsFor(s, facts, now);
  assert.equal(sig.first.projection, 0);
  assert.equal(sig.backup.projection, 14.4);
  assert.equal(sig.other, undefined);
  assert.equal(footballOpportunity({ ...s, players: [first, other] }, { first: { out: true, source: 'board' } }).other, undefined);
  const bots = [{ name: 'bot', player_ids: ['first'] }];
  assert.deepEqual(repairBots(s, bots, sig, now)[0].player_ids, ['backup']);
  assert.deepEqual(repairBots(s, bots, sig, new Date(start)), bots);
  assert.deepEqual(signalsFor(s, facts, new Date(start)), {});
  assert.equal(footballOpportunity(s, { other: { out: true, source: 'board' } }).first, undefined);
  const restored = footballOpportunity({ ...s, signals: sig }, { first: { available: true, source: 'board' }, backup: { average: 4, source: 'board' } });
  assert.equal(signalsFor({ ...s, signals: sig }, restored, now).backup.projection, 4);
  const onlyFirst = footballOpportunity({ ...s, signals: sig }, { first: { available: true, source: 'board' } });
  assert.equal(signalsFor({ ...s, signals: sig }, onlyFirst, now).backup.projection, 4);
});

test('NFL team news keeps exact-game uniqueness on a multi-game board', () => {
  const rb = { ...player('rb', 4.8, 4200, 'RB', 'TB'), name: 'Sean Tucker' };
  const other = { ...rb, id: 'other', game_id: 'other-game' };
  const s = scope([rb, other], 'NFL');
  const news = [{ published: '2026-11-03T00:01:00Z', headline: 'Sean Tucker will start today' }];
  assert.equal(newsRoleFacts(news, s, s.games[0], now).rb.starter, true);
  s.players.push({ ...rb, id: 'duplicate' });
  assert.deepEqual(newsRoleFacts(news, s, s.games[0], now), {});
});

test('Dec 20 NFL pregame replay recognizes the price discount without a projection feed', () => {
  const rows = readFileSync(new URL('../../../GameOnTests/Fixtures/nfl-main-20261220.csv', import.meta.url), 'utf8').trim().split('\n').slice(1);
  const players = rows.map((line, index) => {
    const [team, position, salary, projection, rank, injury, game_id] = line.split(',');
    return { ...player(String(index), Number(projection), Number(salary), position, team), game_id, injury, nfl_depth_rank: Number(rank) };
  });
  const s = scope(players, 'NFL');
  s.games = [...new Set(players.map(p => p.game_id))].map(id => ({ ...s.games[0], id }));
  const sig = signalsFor(s, footballOpportunity(s, {}), now);
  const tb = players.filter(p => p.team === 'TB' && p.position === 'RB');
  const lead = tb.find(p => p.nfl_depth_rank === 1)!;
  assert.equal(lead.salary, 4200);
  assert.equal(sig[lead.id].projection, 14.9);
  assert.equal(tb.filter(p => sig[p.id]?.projection > 0).length, 1);
  assert.ok(tb.filter(p => p.injury).every(p => !sig[p.id] || sig[p.id].out));
});

test('NFL showdown uses the new RB1 workload over a low season average and only repairs before kickoff', () => {
  const rows = readFileSync(new URL('../../../GameOnTests/Fixtures/nfl-showdown-20261224.csv', import.meta.url), 'utf8').trim().split('\n').slice(1);
  const board: Record<string, { source: string; average: number; out: boolean }> = {};
  const players = rows.map((line, i) => {
    const [team, position, salary, projection, depth, injury, average, out] = line.split(',');
    const id = 'p' + i;
    if (average) board[id] = { source: 'board', average: Number(average), out: out === '1' };
    return { ...player(id, Number(projection), Number(salary), position, team), injury, nfl_depth_rank: Number(depth) };
  });
  const s = { ...scope(players, 'NFL'), is_single_game: true };
  const lead = players.find(p => p.team === 'PHI' && p.position === 'RB' && p.nfl_depth_rank === 1)!;
  assert.equal(lead.salary, 7600);
  assert.equal(board[lead.id].average, 3.3);
  const facts = footballOpportunity(s, board);
  const signals = signalsFor(s, facts, now);
  assert.equal(signals[lead.id].projection, 10);
  assert.equal(signals[lead.id].starter, false);
  assert.equal(Object.values(facts).filter(f => f.lead_back_floor).length, 1);
  assert.equal(signalsFor(s, footballOpportunity(s, { ...board, [lead.id]: { source: 'board', average: 19 } }), now)[lead.id].projection, 19);
  // Both flex and MVP can replace the now-inactive starter within budget.
  for (const prices of [[10400, 10000, 8600, 8200, 5400, 2000], [8600, 10400, 10000, 8200, 5400, 2000]]) {
    const ids = prices.map(price => players.find(p => p.salary === price)!.id);
    const bots = [{ name: 'bot', player_ids: ids }];
    const repaired = repairBots(s, bots, signals, now)[0].player_ids;
    assert.ok(repaired.includes(lead.id));
    assert.ok(repaired.every(id => !signals[id]?.out));
    assert.equal(new Set(repaired).size, 6);
    assert.ok(repaired.reduce((sum, id, i) => sum + players.find(p => p.id === id)!.salary * (i ? 1 : 1.5), 0) <= s.salary_cap);
    assert.deepEqual(repairBots(s, bots, signals, new Date(start)), bots);
  }
});

test('NFL showdown scratch on an unchanged chart promotes one healthy replacement and respects clearance', () => {
  const first = { ...player('first', 17, 9000, 'RB'), nfl_depth_rank: 1 };
  const second = { ...player('second', 3, 6500, 'RB'), nfl_depth_rank: 2 };
  const third = { ...player('third', 2, 1800, 'RB'), nfl_depth_rank: 3 };
  const s = { ...scope([first, second, third], 'NFL'), is_single_game: true };
  const scratch = { first: { out: true, source: 'board' } };
  const sig = signalsFor(s, footballOpportunity(s, scratch), now);
  assert.equal(sig.second.projection, 13.6);
  assert.equal(sig.third, undefined);
  const cleared = { ...s, signals: sig };
  const update = footballOpportunity(cleared, { first: { source: 'board', available: true } });
  assert.equal(signalsFor(cleared, update, now).second.projection, 3);
  assert.equal(footballOpportunity({ ...s, games: [{ ...s.games[0], start: '2026-08-15T20:00:00Z' }] }, scratch).second, undefined);
});

test('NFL showdown reacts to a promotion without repeatedly replacing healthy picks on each poll', () => {
  const starter = { ...player('out', 11.3, 8600, 'RB'), injury: 'IR', nfl_depth_rank: 0 };
  const next = { ...player('next', 5.9, 7600, 'RB'), nfl_depth_rank: 1 };
  const lineup = Array.from({ length: 6 }, (_, i) => player('wr' + i, i === 0 ? 15 : 8, 7000, 'WR'));
  const s = { ...scope([starter, next, ...lineup], 'NFL'), is_single_game: true };
  const bots = Array.from({ length: 2000 }, (_, i) => ({ name: 'team' + i, player_ids: lineup.map(p => p.id) }));
  const sig = signalsFor(s, footballOpportunity(s, {}), now);
  const changed = repairBots(s, bots, sig, now);
  const count = changed.filter(b => b.player_ids.includes(next.id)).length;
  assert.ok(count > 500 && count < 1400);
  assert.deepEqual(repairBots(s, bots, sig, now), changed);
  assert.deepEqual(repairBots({ ...s, signals: sig }, changed, sig, now), changed);
  // A real scratch is always replaceable even when the new back is popular.
  const injury = signalsFor({ ...s, signals: sig }, { wr1: { source: 'board', out: true } }, now);
  const replacements = repairBots({ ...s, signals: sig }, changed, injury, now);
  assert.ok(replacements.filter((_, i) => changed[i].player_ids.includes('wr1') && !changed[i].player_ids.includes(next.id))
    .every(b => b.player_ids.includes(next.id) && !b.player_ids.includes('wr1')));
});

test('NFL refresh ranks a full formation before pricing and uses only the correct team, season and pregame window', () => {
  const chart = JSON.parse(readFileSync(new URL('../../../GameOnTests/Fixtures/nfl-depth-17.json', import.meta.url), 'utf8'));
  const players = [['4240391', 'QB'], ['4047646', 'WR'], ['4361432', 'WR'], ['4427095', 'WR'], ['2991662', 'WR'],
    ['4432710', 'RB'], ['4431431', 'RB']].map(([id, pos]) => player('nfl-' + id, 3, 3600, pos, 'NE'));
  const s = scope(players, 'NFL');
  const game = s.games[0] = { ...s.games[0], home: 'NE' };
  const facts = nflDepthFacts(chart, s, game, 'NE', now);
  assert.deepEqual(players.map(p => facts[p.id].nfl_depth_rank), [2, 1, 2, 3, 4, 0, 2]);
  assert.equal(facts['nfl-4432710'].out, true);
  assert.equal(facts['nfl-4047646'].starter, undefined);
  assert.deepEqual(nflDepthFacts(chart, s, game, 'ATL', now), {});
  assert.deepEqual(nflDepthFacts(chart, s, { ...game, id: 'other' }, 'NE', now), {});
  assert.deepEqual(nflDepthFacts(chart, s, game, 'NE', new Date(start)), {});
  assert.deepEqual(nflDepthFacts({ ...chart, season: { year: 2025 } }, s, game, 'NE', now), {});
  assert.deepEqual(nflDepthFacts(chart, { ...s, sport: 'CFB' }, game, 'NE', now), {});
  delete chart.depthchart[0].positions.qb;
  assert.deepEqual(nflDepthFacts(chart, s, game, 'NE', now), {});
});

test('a new QB announcement takes precedence over price and depth until lock, but an inactive report wins', () => {
  const old = { ...player('old', 23, 8000, 'QB'), nfl_depth_rank: 1 };
  const fresh = { ...player('new', 1, 4000, 'QB'), name: 'Next Player', nfl_depth_rank: 0 };
  const s = { ...scope([old, fresh], 'NFL'), slots: ['QB'] };
  const bots = [{ name: 'bot', player_ids: ['old'] }];
  const news = newsRoleFacts([{ published: now.toISOString(), headline: 'Next Player will get the start tonight' }], s, s.games[0], now);
  const signals = signalsFor(s, footballOpportunity(s, news), now);
  assert.equal(signals.new.projection, 16);
  assert.deepEqual(repairBots(s, bots, signals, now)[0].player_ids, ['new']);
  assert.deepEqual(repairBots(s, bots, signals, new Date(start)), bots);
  const injured = signalsFor(s, mergeFacts(news, { new: { out: true, source: 'board' } }), now);
  assert.equal(injured.new.projection, 0);
  assert.equal(injured.new.starter, false);
  assert.deepEqual(repairBots(s, bots, injured, now), bots);
  const projected = signalsFor(s, { new: { expected_starter: true, source: 'expected' } }, now);
  assert.deepEqual(repairBots(s, bots, projected, now), bots);
});

test('a rank-only update triggers pregame swaps and does not promote a lone priced QB2', () => {
  const first = { ...player('one', 20, 7700, 'QB'), nfl_depth_rank: 1 };
  const next = { ...player('two', 20, 6000, 'QB'), nfl_depth_rank: 2 };
  const s = { ...scope([first, next], 'NFL'), slots: ['QB'] };
  const old = signalsFor(s, { one: { nfl_depth_rank: 1, source: 'espn-depth' }, two: { nfl_depth_rank: 2, source: 'espn-depth' } }, now);
  const fresh = signalsFor(s, { one: { nfl_depth_rank: 2, source: 'espn-depth' }, two: { nfl_depth_rank: 1, source: 'espn-depth' } }, now);
  assert.notEqual(materialKey(old), materialKey(fresh));
  const bots = [{ name: 'bot', player_ids: ['one'] }];
  assert.deepEqual(repairBots({ ...s, signals: old }, bots, fresh, now)[0].player_ids, ['two']);
  const partial = signalsFor({ ...s, signals: fresh }, { two: { available: true, source: 'board' } }, now);
  assert.equal(partial.two.nfl_depth_rank, 1);
  const other = { ...first, team: 'ATL', projection: 18 };
  assert.deepEqual(repairBots({ ...s, players: [other, next] }, bots, old, now), bots);
});

test('season averages cannot erase healthy roles, inflate a bench scratch or override a questionable report', () => {
  const players = ['RB', 'WR', 'TE'].map(pos => ({ ...player(pos, 0.5, 3800, pos), nfl_depth_rank: 1 }));
  const bench = { ...player('bench', 3, 2000, 'TE'), nfl_depth_rank: 3 };
  const s = { ...scope([...players, bench], 'NFL'), is_single_game: true };
  const facts = footballOpportunity(s, { RB: { average: 2, source: 'board' }, WR: { source: 'board' },
    TE: { source: 'board' }, bench: { out: true, source: 'board' } });
  assert.equal(facts.TE.expected_starter, undefined);
  const sig = signalsFor(s, facts, now);
  assert.deepEqual(players.map(p => sig[p.id].projection), [10, 5.1, 5.1]);
  assert.equal(sig.RB.starter, false);
  const concern = signalsFor(s, { RB: { source: 'board', average: 4, questionable: true } }, now);
  assert.equal(concern.RB.questionable, true);
  assert.equal(concern.RB.projection, 2.6);
  const strong = signalsFor(s, { RB: { source: 'board', average: 18 } }, now);
  assert.equal(strong.RB.projection, 18);
  const chartOnly = signalsFor({ ...s, signals: strong }, { RB: { source: 'espn-depth', nfl_depth_rank: 1 } }, now);
  assert.equal(chartOnly.RB.projection, 18);
});

test('NBA staggered tips let a cleared starter back in without redrafting every healthy slot', () => {
  const early = { ...player('early', 8, 4000, 'PF'), game_id: 'locked' };
  const later = { ...player('later', 35, 8400, 'PG'), game_id: 'late' };
  const starter = { ...player('starter', 35.8, 7300, 'PF'), injury: 'GTD' };
  const sameSlot = player('forward', 28, 7500, 'PF');
  const unrelated = { ...player('guard', 41, 8300, 'PG'), game_id: 'late' };
  const s = { ...scope([early, later, starter, sameSlot, unrelated]), slots: ['PF','PG','F'] };
  s.games.push({ id: 'locked', start: '2026-11-02T22:00:00Z', away: 'B', home: 'C' },
    { id: 'late', start: '2026-11-03T02:30:00Z', away: 'D', home: 'E' });
  const bots = Array.from({ length: 1999 }, (_, i) => ({ name: 'Hoops #' + i, player_ids: ['early','later','forward'] }));
  s.signals = signalsFor(s, { starter: { average: 35.8, questionable: true, source: 'board' } }, now);
  const fresh = signalsFor(s, { starter: { average: 39, starter: true, source: 'confirmed' } }, now);
  const repaired = repairBots(s, bots, fresh, now);
  const drafted = repaired.filter(b => b.player_ids.includes('starter')).length;
  assert.ok(drafted > 100 && drafted < 1800);
  assert.ok(repaired.every(b => b.player_ids[0] === 'early' && b.player_ids[1] === 'later'));
  assert.deepEqual(repairBots({ ...s, signals: fresh }, repaired, fresh, now), repaired);
  assert.deepEqual(repairBots(s, bots, fresh, new Date(start)), bots);
  // Once the next tip is locked a different game's scratch still needs a replacement.
  const next = new Date('2026-11-03T02:00:00Z');
  const scratch = signalsFor({ ...s, signals: fresh }, { later: { out: true, source: 'board' } }, next);
  const swapped = repairBots({ ...s, signals: fresh }, repaired, scratch, next);
  assert.ok(swapped.every((b, i) => b.player_ids[1] === 'guard' && b.player_ids[2] === repaired[i].player_ids[2]));
});

test('NBA late clearance splits close calls across legal entries without changing locks or rerolling', () => {
  // Dec 25, DEN at GS. The late starter cleared a GTD tag with 25 minutes
  // left. The alternative at PG was just 0.5 FPTS behind, well inside 8%.
  const cleared = { ...player('cleared', 40.1, 8300), injury: 'GTD' };
  const incumbent = player('incumbent', 41.2, 8100);
  const early = { ...player('early', 20, 4000, 'SF'), game_id: 'locked' };
  const budget = { ...early, id: 'budget', salary: 4200 };
  const s = { ...scope([cleared, incumbent, early, budget]), slots: ['SF', 'PG'], salary_cap: 12300 };
  s.games.push({ id: 'locked', start: '2026-11-02T21:00:00Z', away: 'B', home: 'C' });
  const bots = Array.from({ length: 1999 }, (_, i) => ({
    name: 'Court #' + i, player_ids: [i < 514 ? 'early' : 'budget', 'incumbent']
  }));
  s.signals = signalsFor(s, {
    cleared: { average: 43.8, questionable: true, source: 'board' },
    incumbent: { average: 45.1, source: 'board' }
  }, now);
  const fresh = signalsFor(s, {
    cleared: { average: 45.6, starter: true, source: 'confirmed' },
    incumbent: { average: 45.1, starter: true, source: 'confirmed' }
  }, now);
  const repaired = repairBots(s, bots, fresh, now);
  const changed = repaired.filter(b => b.player_ids[1] === 'cleared');
  assert.ok(changed.length > 50 && changed.length < 450);
  assert.ok(repaired.every((b, i) => b.player_ids[0] === bots[i].player_ids[0]));
  assert.ok(repaired.slice(514).every(b => b.player_ids[1] === 'incumbent'));
  assert.ok(changed.every(b => b.player_salaries?.cleared === 8300 && b.player_salaries?.early === 4000));
  assert.deepEqual(repairBots(s, bots, fresh, now), repaired);
  assert.deepEqual(repairBots({ ...s, signals: fresh }, repaired, fresh, now), repaired);
  assert.deepEqual(repairBots(s, bots, fresh, new Date(start)), bots);
  for (const patch of [{ out: true }, { projection: 40 }, { starter: false }, { game_id: 'other' }]) {
    const changedSignal = { ...fresh, cleared: { ...fresh.cleared, ...patch } };
    assert.deepEqual(repairBots(s, bots, changedSignal, now), bots);
  }
});
