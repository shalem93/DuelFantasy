import assert from 'node:assert/strict';
import test from 'node:test';
import { scoringWindow } from './calendar.ts';
import { boxPoints, finalBox, footballPoints } from './boxes.ts';
import { gradeWeek } from './grade.ts';
import { scoreLineup, slotRequirements, weekPairs, type League, type Pick } from './lineup.ts';

const now = new Date('2026-11-29T21:00:00Z');
const defaults = {
  id:'league',season:'2026-27',created_at:'2026-08-28T00:00:00Z',scoring_mode:'normal', roster_size:1,
  scoring_slots:1,playoff_version:1,total_weeks:13,scoring_start_week:1,
};

test('a past league keeps its original season and an in-flight week waits', () => {
  assert.deepEqual(scoringWindow('CFB','2026-27',13,null,undefined,now),
    {start:'2026-11-24',end:'2026-11-30',check:'2026-11-29T09:00:00.000Z'});
  assert.equal(scoringWindow('MLB','2025-26',26,null,undefined,now)?.end,'2026-09-20');
  assert.equal(scoringWindow('NFL','2026-27',12,null,undefined,now),undefined);
  assert.equal(scoringWindow('NBA','2026-27',6,null,undefined,now),undefined);
  assert.equal(scoringWindow('NHL','2026-27',7,null,undefined,now)?.start,'2026-11-09');
  assert.equal(scoringWindow('NCAAB','2026-27',2,null,undefined,now)?.start,'2026-11-09');
  assert.equal(scoringWindow('NFL','2026-27',8,'2026-10-30',undefined,now)?.start,'2026-10-30');
});

test('EPL uses the official matchweek and waits for rescheduled fixtures', () => {
  const fixtures = [{event:1,kickoff_time:'2026-08-21T19:00:00Z',finished:true},
    {event:1,kickoff_time:'2026-08-24T19:00:00Z',finished:true}];
  assert.equal(scoringWindow('EPL','2026-27',1,null,fixtures,now)?.end,'2026-08-24');
  assert.equal(scoringWindow('EPL','2025-26',1,null,fixtures,now),undefined);
  assert.equal(scoringWindow('EPL','2026-27',1,null,[...fixtures,{event:1,kickoff_time:null,finished:false}],now),undefined);
});

test('configured slots preserve combo positions, negative points and Superflex', () => {
  const roster = (positions: string[]) => positions.map((player_position,i)=>({
    player_id:String(i),player_position,member_id:'A',player_team:'TEAM',
  }));
  const nba = {...defaults,sport:'NBA',roster_size:3,nba_pg_starters:1,nba_sg_starters:1,nba_sf_starters:0,
    nba_pf_starters:0,nba_c_starters:0,nba_flex_starters:0} satisfies League;
  assert.deepEqual(new Set(scoreLineup(roster(['PG/SG','PG','C']),{'0':30,'1':-1,'2':40},slotRequirements(nba),2)),new Set(['0','1']));
  const cfb = {...defaults,sport:'CFB',roster_size:4,nfl_qb_starters:1,nfl_rb_starters:1,nfl_wr_starters:0,
    nfl_te_starters:0,nfl_flex_starters:0,nfl_sflex_starters:1} satisfies League;
  assert.deepEqual(new Set(scoreLineup(roster(['QB','RB','QB','K']),{'0':30,'1':13,'2':20,'3':50},slotRequirements(cfb),3)),
    new Set(['0','1','2']));
});

test('scoring matches the app formulas for legacy and DraftKings seasons', () => {
  const football = {PYDS:300,PTD:2,INT:1,RYDS:20,FUM:1};
  assert.equal(footballPoints(football,false),19);
  assert.equal(footballPoints(football,true),23);
  const basketball = {PTS:20,'3PM':2,REB:10,AST:4,STL:1,BLK:1,TO:2,DD:1};
  assert.equal(boxPoints('NBA',basketball,true),44);
  assert.equal(boxPoints('NBA',basketball,false),42);
  assert.equal(boxPoints('NCAAB',basketball,true),44);
  assert.ok(Math.abs(boxPoints('NHL',{SV:36,SA:36,GA:0},true,false,false,true)-38.2)<1e-8);
  assert.equal(boxPoints('MLB',{IP:6.1,K:5,ER:2,H:6,BB:1},true,true),20.05);
  assert.equal(boxPoints('MLB',{H:3,'2B':1,HR:1,RBI:2,R:1,BB:1,SB:1,K:1},false),30.5);
});

test('the semifinal winners and losers populate both final pairings', () => {
  const league = {...defaults,sport:'CFB'} satisfies League;
  const bracket = {seeds:['a','b','c','d','e','f'],regular_end_week:11,member_count:10,round_winners:{'semi-1':'d','semi-2':'c'}};
  assert.deepEqual(weekPairs(league,bracket,12),[['a','d'],['b','c']]);
  assert.deepEqual(weekPairs(league,bracket,13),[['d','c'],['a','b']]);
  assert.throws(()=>weekPairs(league,{...bracket,round_winners:{}},13),/Semifinals still pending/);
});

const status = (state = 'post', name = 'STATUS_FINAL') => ({ type:{state,name} });
const box = (id: string, state = 'post') => ({
  header:{id,competitions:[{status:status(state)}]},
  boxscore:{players:[1,2].map(id=>({ team:{id}, statistics:[{
    labels:['PTS','REB','AST','STL','BLK','TO','3PT'],athletes:[{athlete:{id},stats:['20','1','0','0','0','0','0-2']}],
  }]}))},
});

test('the grader skips closed postponements, keeps daily scores, and fails closed on partial feeds', async () => {
  const pick = (id: string): Pick => ({ player_id:'nba-'+id,member_id:id,player_team:'TEAM',player_position:'PG' });
  const league = {...defaults,sport:'NBA',nba_pg_starters:1,nba_sg_starters:0,
    nba_sf_starters:0,nba_pf_starters:0,nba_c_starters:0,nba_flex_starters:0,schedule:[[['1','2']]]} satisfies League;
  const scope = {league,member_ids:['1','2'],picks:[pick('1'),pick('2')],bracket:null,week:1};
  const load = async (url: string) => {
    if (url.includes('summary')) {
      assert.ok(url.endsWith('event=101'));
      return box('101');
    }
    return {events:url.includes('20261020') ? [
      {id:'101',date:'2026-10-20T22:00Z',status:status()},
      {id:'102',date:'2026-10-20T22:00Z',status:status('post','STATUS_POSTPONED')},
    ] : []};
  };
  const result = await gradeWeek(scope,load,now);
  assert.deepEqual(result?.event_ids,['101']);
  assert.equal(result?.daily.length,2);
  assert.equal(result?.members[0].matchup_result,'tie');
  assert.equal(result?.members[0].total_points,21.25);
  await assert.rejects(gradeWeek(scope,async url=>url.includes('20261021')?null:load(url),now),/Missing schedule/);
  await assert.rejects(gradeWeek(scope,async url=>url.includes('summary')?box('101','in'):load(url),now),/unfinished/);
  await assert.rejects(finalBox('NBA','101',box('999'),new Set(),true,load),/Wrong or unfinished/);
});
