-- Run with psql -v ON_ERROR_STOP=1 after the migration. Every fixture rolls back.
begin;
select '1..1';
do $$
declare league uuid := gen_random_uuid(); u1 uuid:=gen_random_uuid(); u2 uuid:=gen_random_uuid();
  h1 uuid:=gen_random_uuid(); h2 uuid:=gen_random_uuid(); bot uuid:=gen_random_uuid();
  board jsonb:='{}'; n integer; p text; order_ids text[]; saved_deadline timestamptz;
begin
  insert into auth.users(id) values(u1),(u2);
  insert into public.bestball_leagues(id,title,sport,season,created_by,max_members,roster_size,scoring_slots)
    values(league,'Draft clock regression','NFL','test',u1,3,2,2);
  insert into public.bestball_members(id,league_id,user_id,slot_index,display_name,is_bot)
    values(h1,league,u1,0,'First drafter',false),(bot,league,null,1,'Bot',true),(h2,league,u2,2,'Second drafter',false);
  for n in 1..10 loop
    p:='player-'||n;
    board:=board || jsonb_build_object(p,jsonb_build_object('name',p,'team','TEST','position',case when n%2=0 then 'WR' else 'QB' end,
      'slots',jsonb_build_array(n%2),'risk',case when n<3 then 5 else 0 end,'rank',n,'group',case when n%2=0 then 'WR' else 'QB' end,'group_limit',1));
  end loop;
  perform set_config('request.jwt.claim.sub',u2::text,true);
  begin
    perform public.prepare_bestball_draft(league,board,2,array[h1::text,bot::text,h2::text]);
    raise exception 'Non-host started an unscheduled draft';
  exception when raise_exception then
    if sqlerrm='Non-host started an unscheduled draft' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',u1::text,true);
  perform public.prepare_bestball_draft(league,board,2,array[h1::text,bot::text,h2::text]);
  assert (select pick_timer_seconds=30 and draft_automation_enabled from public.bestball_leagues where id=league), '30-second clock not armed';
  update public.bestball_leagues set draft_start_time=clock_timestamp()-interval '1 second' where id=league;
  perform public.set_bestball_draft_preferences(league,true,array['player-4']);
  perform public.set_bestball_draft_preferences(league,null,array['player-6']);
  assert (select auto_pick from public.bestball_members where id=h1), 'Queue edit disabled auto-pick';
  perform public.set_bestball_draft_preferences(league,false,array['player-6']);
  assert (select draft_pick_deadline=draft_start_time+interval '30 seconds' from public.bestball_leagues where id=league), 'Resume restarted the clock';
  update public.bestball_leagues set draft_pick_deadline=clock_timestamp()-interval '1 second' where id=league;
  begin
    insert into public.bestball_picks(league_id,member_id,pick_number,round,player_id,player_name,player_team,player_position)
      values(league,h1,1,1,'player-3','','','');
    raise exception 'Expired manual pick succeeded';
  exception when raise_exception then
    if sqlerrm='Expired manual pick succeeded' then raise; end if;
  end;
  update public.bestball_leagues set draft_pick_deadline=clock_timestamp()+interval '30 seconds' where id=league;
  insert into public.bestball_picks(league_id,member_id,pick_number,round,player_id,player_name,player_team,player_position)
    values(league,h1,1,1,'player-3','wrong name','','');
  assert (select player_name='player-3' from public.bestball_picks where league_id=league and pick_number=1), 'Canonical player data not saved';
  begin
    insert into public.bestball_picks(league_id,member_id,pick_number,round,player_id,player_name,player_team,player_position)
      values(league,h1,2,1,'player-4','','','');
    raise exception 'Wrong member picked';
  exception when raise_exception then
    if sqlerrm='Wrong member picked' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',u2::text,true);
  perform public.set_bestball_draft_preferences(league,true,array['player-2','player-8']);
  assert public.get_bestball_draft_board(league)->'queue'=to_jsonb(array['player-2','player-8']), 'Member cannot restore their saved queue';
  perform set_config('request.jwt.claim.sub',u1::text,true);
  assert public.get_bestball_draft_board(league)->'queue'=to_jsonb(array['player-6']), 'Another member queue leaked';
  perform set_config('request.jwt.claim.sub','',true);
  -- No phones: the worker alone completes every remaining turn.
  for n in 2..6 loop
    update public.bestball_leagues set draft_pick_deadline=clock_timestamp()-interval '1 second' where id=league;
    assert bestball_draft.bb_advance_due_drafts()>=1, 'Worker stalled';
  end loop;
  assert (select count(*)=6 from public.bestball_picks where league_id=league), 'Draft did not finish';
  assert (select status='active' and draft_pick_deadline is null from public.bestball_leagues where id=league), 'Draft not marked active';
  assert (select count(distinct player_id)=6 from public.bestball_picks where league_id=league), 'Duplicate player drafted';
  assert not exists(select 1 from public.bestball_picks where league_id=league and player_id in ('player-1','player-2')), 'Auto-pick selected injured player over healthy option';
  assert (select player_id='player-8' from public.bestball_picks where league_id=league and pick_number=3), 'Healthy queue preference ignored';
  select array_agg(member_id::text order by pick_number) into order_ids from public.bestball_picks where league_id=league;
  assert order_ids=array[h1::text,bot::text,h2::text,h2::text,bot::text,h1::text], 'Snake order incorrect';
  assert (select bool_and(auto_pick) from public.bestball_members where league_id=league and not is_bot), 'Absent drafters not switched to auto-pick';
  for p in select id::text from public.bestball_members where league_id=league loop
    assert bestball_draft.bb_filled_slots((select array_agg(player_id) from public.bestball_picks where member_id=p::uuid),board,2)=2, 'Starting lineup unfillable';
  end loop;
  assert bestball_draft.bb_filled_slots(array['a','b'], '{"a":{"slots":[0,1]},"b":{"slots":[0]}}',2)=2, 'Combo-position matching failed';
  assert not has_function_privilege('anon','public.prepare_bestball_draft(uuid,jsonb,integer,text[])','execute'), 'Anonymous draft access';
  assert not has_schema_privilege('authenticated','bestball_draft','usage'), 'Private queues exposed';
  raise notice 'PASS: authorization, 30s clock, canonical picks, snake turns, queues, injuries, absent players, completion, positional matching and private queues';
end $$;
select 'ok 1 - durable draft behavior and private snapshot regressions';
rollback;
