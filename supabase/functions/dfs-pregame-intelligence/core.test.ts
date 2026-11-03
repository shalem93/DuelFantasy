import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { type Scope, type Signal, type Player, type Bot, rotowireNBA, draftKingsFacts, espnFacts, signalsFor, repairBots, effectiveProjection, materialKey, footballOpportunity, fits, officialGame, newsRoleFacts } from './core.ts';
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
