import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { ncaamSeasonFacts, seasonEstimate } from './ncaam-season.ts';
import { type Scope, type Player, signalsFor, mergeFacts, repairBots, materialKey } from './core.ts';
const start = '2026-11-08T00:30:00Z', now = new Date('2026-11-08T00:00:00Z');
const game = { id: '401909513', start, away: 'MD', home: 'GTWN' };
const players: Player[] = [{ id: 'ncaam-5142725', name: 'Kaden House', salary: 4800, projection: 6.912 },
  { id: 'ncaam-5315585', name: 'Tomislav Buljan', salary: 2000, projection: 2.88 }].map(p => ({ ...p, team: 'MD', position: 'G/F', game_id: game.id }));
const scope: Scope = { tournament_id: 'college', sport: 'NCAAM', games: [game], players, slots: null, salary_cap: 50000, is_single_game: true };
const fixture = (name: string) => JSON.parse(readFileSync(new URL(`../../../GameOnTests/Fixtures/ncaam-${name}-pregame-form-2027.json`, import.meta.url), 'utf8'));

test('both reported players use the opener, never the now-completed Georgetown game', () => {
  for (const [i, name, avg, minutes] of [[0,'house',23.75,18],[1,'buljan',22.25,20]] as const) {
    const facts = ncaamSeasonFacts(fixture(name), players[i], game, now);
    const form = facts[players[i].id].season_form!;
    assert.equal(form.games, 1); assert.equal(form.average, avg); assert.equal(form.minutes, minutes);
    const merged = mergeFacts({ [players[i].id]: { average: 1, out: false, source: 'draftkings-board' } }, facts);
    const signal = signalsFor(scope, merged, now)[players[i].id];
    assert.equal(signal.season_rotation, true); assert.ok(signal.projection > 16);
    assert.equal(signal.starter, false); // Historical minutes do not confirm tonight's starters.
    assert.ok(signal.sources.includes('espn-current-season'));
    assert.deepEqual(ncaamSeasonFacts(fixture(name), players[i], game, new Date(start)), {});
  }
});

test('first-game evidence is discounted and established samples gain confidence', () => {
  const form = ncaamSeasonFacts(fixture('house'), players[0], game, now)[players[0].id].season_form!;
  assert.ok(seasonEstimate(form, 5) < 23.75);
  assert.ok(seasonEstimate({ ...form, games: 10 }, 5) > seasonEstimate(form, 5));
});

test('only exact-season completed regular appearances with usable minutes are included', () => {
  const payload = fixture('house'); const row = payload.seasonTypes[0].categories[0].events[1];
  const category = payload.seasonTypes[0].categories[0];
  for (const mode of ['prior-season','future','live','dnp','blank','exhibition']) {
    const p = structuredClone(payload), e = p.events[row.eventId], r = p.seasonTypes[0].categories[0].events[1];
    if (mode === 'prior-season') p.filters.find((f: any) => f.name === 'season').value = '2026';
    if (mode === 'future') e.gameDate = start;
    if (mode === 'live') e.gameResult = '';
    if (mode === 'dnp') r.stats[p.labels.indexOf('MIN')] = 'DNP';
    if (mode === 'blank') r.stats[p.labels.indexOf('PTS')] = '';
    if (mode === 'exhibition') p.seasonTypes[0].categories[0].splitType = '1';
    assert.deepEqual(ncaamSeasonFacts(p, players[0], game, now), {}, mode);
  }
  category.events.push(structuredClone(row));
  assert.equal(ncaamSeasonFacts(payload, players[0], game, now)[players[0].id].season_form!.games, 1);
});

test('availability wins over production and source failure retains valid prior season evidence', () => {
  const facts = ncaamSeasonFacts(fixture('house'), players[0], game, now);
  const prior = signalsFor(scope, facts, now);
  const out = signalsFor(scope, mergeFacts(facts, { [players[0].id]: { out: true, source: 'injury' } }), now);
  assert.equal(out[players[0].id].projection, 0);
  const retained = signalsFor({ ...scope, signals: prior }, { [players[0].id]: { average: 1, source: 'draftkings-board' } }, now);
  assert.equal(retained[players[0].id].projection, prior[players[0].id].projection);
  assert.notEqual(materialKey(prior), materialKey({ [players[0].id]: { ...prior[players[0].id], season_rotation: false } }));
});

test('pregame repairs can find these values without changing humans, prices or locked entries', () => {
  const controls: Player[] = Array.from({ length: 6 }, (_, i) => ({ id: `control-${i}`, name: `Control ${i}`, salary: 6000,
    projection: 10, team: 'GTWN', position: 'G', game_id: game.id }));
  const s = { ...scope, players: [...players, ...controls] };
  const facts = mergeFacts(ncaamSeasonFacts(fixture('house'), players[0], game, now), ncaamSeasonFacts(fixture('buljan'), players[1], game, now));
  const bots = [{ name: 'Bot', player_ids: controls.map(p => p.id) }];
  const updated = repairBots(s, bots, signalsFor(s, facts, now), now);
  assert.ok(players.every(p => updated[0].player_ids.includes(p.id)));
  assert.equal(new Set(updated[0].player_ids).size, 6);
  assert.ok(updated[0].player_ids.reduce((sum, id, i) => sum + s.players.find(p => p.id === id)!.salary * (i === 0 ? 1.5 : 1), 0) <= 50000);
  assert.deepEqual(repairBots(s, bots, signalsFor(s, facts, now), new Date(start)), bots);
  assert.deepEqual(bots[0].player_ids, controls.map(p => p.id));
});
