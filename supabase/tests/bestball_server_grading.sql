-- Run after deploying the grader schema; all fixtures roll back.
begin;
select '1..1';
do $$
declare lid uuid:=gen_random_uuid(); uid uuid:=gen_random_uuid(); members uuid[]:='{}';
  i integer; w integer; scope jsonb; lease uuid; scores jsonb;
begin
  insert into auth.users(id) values(uid);
  insert into public.bestball_leagues(id,title,sport,season,status,total_weeks,current_week,max_members,created_by,entry_fee,playoff_version)
    values(lid,'Unattended grading fixture','NBA','test','active',3,1,4,uid,10,1);
  for i in 1..4 loop
    members:=array_append(members,gen_random_uuid());
    insert into public.bestball_members(id,league_id,user_id,slot_index,display_name,is_bot)
    values(members[i],lid,case when i=1 then uid end,i-1,'Team '||i,i<>1);
  end loop;
  insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,is_final,week_ends_at)
    values(lid,members[2],1,99,true,now()-interval '2 days');
  select jsonb_agg(jsonb_build_object('member_id',id,'total_points',100-m.ordinal,'scoring_player_ids','[]'::jsonb,
    'player_points','{}'::jsonb,'player_stats','{}'::jsonb,'matchup_result','tie'))
  into scores from unnest(members) with ordinality m(id,ordinal);

  for w in 1..3 loop
    scope:=public.claim_bestball_grade(lid);
    assert (scope->>'week')::int=w, 'The grader skipped an incomplete week';
    lease:=(scope->>'lease')::uuid;
    assert public.claim_bestball_grade(lid) is null, 'Duplicate grading lease';
    assert not public.publish_bestball_grade(lid,gen_random_uuid(),w,now(),scores,'[]'), 'Unleased write accepted';
    assert not public.publish_bestball_grade(lid,lease,w,now()+interval '1 hour',scores,'[]'), 'Future week published';
    assert not public.publish_bestball_grade(lid,lease,w,now(),scores-3,'[]'), 'Partial week published';
    assert public.publish_bestball_grade(lid,lease,w,now()-interval '2 days',scores,'[]'), 'Verified week rejected';
    assert not public.publish_bestball_grade(lid,lease,w,now(),scores,'[]'), 'Replay wrote scores';
  end loop;

  assert (select total_points=99 from public.bestball_weekly_scores where league_id=lid and member_id=members[2] and week=1),
    'Previously finalized row was replaced';
  assert (select status='completed' and current_week=3 from public.bestball_leagues where id=lid), 'No automatic settlement';
  assert (select count(*)=1 from public.fantasy_rr_ledger where ref_id=lid::text and kind='bestball_payout'), 'Duplicate or missing RR';
  assert not has_function_privilege('authenticated','public.claim_bestball_grade(uuid)','execute'), 'Grading not private';
  assert not has_function_privilege('authenticated','public.publish_bestball_grade(uuid,uuid,integer,timestamptz,jsonb,jsonb)','execute'),
    'Grading write exposed';
end $$;
select 'ok 1 - server grading is sequential, private, and settles the league once';
rollback;
