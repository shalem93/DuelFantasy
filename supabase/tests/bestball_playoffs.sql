-- Transaction-only regression fixtures: run after the migration with ON_ERROR_STOP.
begin;
select '1..1';
do $$
declare teams integer; lid uuid; uid uuid; outsider uuid:=gen_random_uuid(); mids uuid[]; users uuid[]; member uuid;
  i integer; w integer; duration integer; last_week integer; first_week integer:=1; state jsonb; initial_seeds jsonb;
  pool integer; awards integer[]; rows_count integer; bonus integer; champion_award integer;
begin
  insert into auth.users(id) values(outsider);
  foreach teams in array array[4,6,8,10,12,14,16] loop
    lid:=gen_random_uuid(); mids:='{}'; users:='{}'; duration:=case when teams>=14 then 3 else 2 end; last_week:=2+duration; pool:=10*teams;
    for i in 1..teams loop
      uid:=gen_random_uuid(); member:=gen_random_uuid(); users:=array_append(users,uid); mids:=array_append(mids,member);
      insert into auth.users(id) values(uid);
    end loop;
    insert into public.bestball_leagues(id,title,sport,season,status,total_weeks,current_week,max_members,created_by,entry_fee,playoff_version)
      values(lid,'Playoff regression','NBA','test','active',last_week,1,teams,users[1],10,1);
    for i in 1..teams loop
      insert into public.bestball_members(id,league_id,user_id,slot_index,display_name,is_bot)
        values(mids[i],lid,users[i],i-1,'Team '||i,false);
    end loop;
    perform set_config('request.jwt.claim.role','authenticated',true);
    perform set_config('request.jwt.claim.sub',users[1]::text,true);
    for w in 1..2 loop
      for i in 1..teams loop
        insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,matchup_result,is_final,week_ends_at)
          values(lid,mids[i],w,1000-i,'tie',not(w=2 and i=teams),now()-interval '30 days');
      end loop;
    end loop;
    assert public.refresh_bestball_playoffs(lid) is null, 'Seeded before every regular-season score was final';
    assert not exists(select 1 from public.fantasy_rr_ledger where ref_id=lid::text and kind<>'bestball_entry'), 'Awarded before regular season was final';
    update public.bestball_weekly_scores set is_final=true where league_id=lid and week=2 and member_id=mids[teams];
    state:=public.refresh_bestball_playoffs(lid); initial_seeds:=state->'seeds';
    assert state->>'regular_season_winner_id'=mids[1]::text, 'Wrong regular-season winner';
    assert (state->>'playoff_weeks')::integer=duration, 'Wrong playoff length';
    assert (select sum(rr_delta)=pool/4 from public.fantasy_rr_ledger where ref_id=lid::text and kind in ('bestball_season_bonus','bestball_points_bonus')), 'Wrong split 25% bonuses';
    -- A correction after seeding must not change who qualified.
    update public.bestball_weekly_scores set total_points=90000 where league_id=lid and member_id=mids[teams] and week=1;
    state:=public.refresh_bestball_playoffs(lid);
    assert state->'seeds'=initial_seeds, 'Regular-season seeds changed after they locked';
    perform set_config('request.jwt.claim.sub',outsider::text,true);
    begin
      perform public.refresh_bestball_playoffs(lid); raise exception 'Non-member settlement accepted';
    exception when raise_exception then if sqlerrm='Non-member settlement accepted' then raise; end if; end;
    perform set_config('request.jwt.claim.sub',users[1]::text,true);
    begin
      insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta) values(users[1],lid::text,'bestball_payout',pool/2);
      raise exception 'Old-app season-table award accepted';
    exception when raise_exception then if sqlerrm='Old-app season-table award accepted' then raise; end if; end;
    begin
      update public.bestball_leagues set status='completed' where id=lid;
      raise exception 'League completed before playoffs';
    exception when raise_exception then if sqlerrm='League completed before playoffs' then raise; end if; end;
    for w in 3..last_week loop
      for i in 1..teams loop
        insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,matchup_result,is_final,week_ends_at)
          values(lid,mids[i],w,100,'tie',false,now()-interval '2 days');
      end loop;
    end loop;
    state:=public.refresh_bestball_playoffs(lid);
    assert state->>'completed_at' is null, 'Live playoff totals advanced the bracket';
    begin
      update public.bestball_weekly_scores set is_final=true,week_ends_at=now()+interval '1 day' where league_id=lid and week=3;
      raise exception 'Future week finalized';
    exception when raise_exception then if sqlerrm='Future week finalized' then raise; end if; end;
    for w in 3..last_week loop
      update public.bestball_weekly_scores set is_final=true where league_id=lid and week=w;
      state:=public.refresh_bestball_playoffs(lid);
      if w<last_week then assert state->>'completed_at' is null, 'Championship finished early'; end if;
    end loop;
    assert state->>'completed_at' is not null, 'Completed playoff bracket did not settle';
    assert state->'final_order'->>0=mids[1]::text and state->'final_order'->>1=mids[2]::text
      and state->'final_order'->>2=mids[3]::text, 'Ties did not go to higher seed / third-place game incorrect';
    awards:=bestball_postseason.prizes(pool);
    assert awards[1]+awards[2]+awards[3]+pool/4=pool, 'RR rounding did not conserve the full pool';
    assert (select sum(rr_delta)=pool from public.fantasy_rr_ledger where ref_id=lid::text and kind<>'bestball_entry' ), 'Award total differs from pool';
    assert (select count(*)=5 from public.fantasy_rr_ledger where ref_id=lid::text and kind<>'bestball_entry' ), 'Expected two regular-season bonuses and three podium awards';
    perform public.refresh_bestball_playoffs(lid); perform public.refresh_bestball_playoffs(lid);
    assert (select count(*)=5 from public.fantasy_rr_ledger where ref_id=lid::text and kind<>'bestball_entry' ), 'Repeated settlement duplicated RR';
    assert (select count(*)=teams and sum(rr_delta)=-pool from public.fantasy_rr_ledger where ref_id=lid::text and kind='bestball_entry'), 'Entry fees not charged once per human';
    assert (select status='completed' from public.bestball_leagues where id=lid), 'League not completed';
    -- An old client cannot overwrite the championship ranking later.
    update public.bestball_standings set rank=999,total_points=0 where league_id=lid and member_id=mids[1];
    assert (select rank=1 and total_points>0 from public.bestball_standings where league_id=lid and member_id=mids[1]), 'Final standings overwritten';
  end loop;
  assert not has_function_privilege('anon','public.refresh_bestball_playoffs(uuid)','execute'), 'Anonymous settlement allowed';
  assert not has_schema_privilege('authenticated','bestball_postseason','usage'), 'Private helper schema exposed';
  assert bestball_postseason.prizes(3000)=array[1125,675,450], '12-team 250 RR example incorrect';
  assert bestball_postseason.prizes(60)=array[23,13,9], 'Largest-remainder rounding incorrect';
  raise notice 'PASS: 4/6/8/10/12/14/16 teams, 2/3-week brackets, byes, bronze games, locked seeds, ties, live/future/missing data, 25/75 split, exact rounding, idempotency and old-app guards';
end $$;
create function pg_temp.make_playoff_fixture(teams integer, mode text default 'normal', start_week integer default 1) returns uuid language plpgsql as $$
declare lid uuid:=gen_random_uuid(); uid uuid; mid uuid; i integer; w integer;
begin
  insert into auth.users(id) values(gen_random_uuid()) returning id into uid;
  insert into public.bestball_leagues(id,title,sport,season,status,max_members,total_weeks,entry_fee,created_by,playoff_version,scoring_mode,scoring_start_week)
    values(lid,'Upset/series fixture','NBA','test','active',teams,case when teams>=14 then 5 else 4 end,10,uid,1,mode,start_week);
  for i in 1..teams loop
    mid:=gen_random_uuid();
    insert into public.bestball_members(id,league_id,user_id,slot_index,display_name,is_bot) values(mid,lid,case when i=1 then uid else null end,i-1,'Seed '||i,i<>1);
    for w in start_week..2 loop
      insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,matchup_result,is_final,week_ends_at)
        values(lid,mid,w,1000-i,'tie',true,now()-interval '30 days');
    end loop;
  end loop;
  perform set_config('request.jwt.claim.sub',uid::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);
  perform public.refresh_bestball_playoffs(lid);
  return lid;
end $$;
do $$
declare lid uuid; mids uuid[]; i integer; w integer; pts double precision; state jsonb;
begin
  lid:=pg_temp.make_playoff_fixture(14);
  select array_agg(id order by slot_index) into mids from public.bestball_members where league_id=lid;
  for w in 3..5 loop
    for i in 1..14 loop
      pts:=case when w=3 and i in (5,6) then 200 when w=4 and i in (5,2) then 200 else 100 end;
      insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,matchup_result,is_final,week_ends_at)
        values(lid,mids[i],w,pts,'tie',true,now()-interval '2 days');
    end loop;
    state:=public.refresh_bestball_playoffs(lid);
    if w=3 then
      update public.bestball_weekly_scores set total_points=90000 where league_id=lid and week=3 and member_id=mids[4];
      state:=public.refresh_bestball_playoffs(lid);
      assert state->'round_winners'->>'quarter-1'=mids[5]::text, 'Quarterfinal winner changed after locking';
    elsif w=4 then
      assert state->'round_winners'->>'semi-1'=mids[5]::text and state->'round_winners'->>'semi-2'=mids[2]::text,
        'Semifinal winners were swapped while ordering finalists';
      update public.bestball_weekly_scores set total_points=90000 where league_id=lid and week=4 and member_id=mids[1];
      state:=public.refresh_bestball_playoffs(lid);
      assert state->'round_winners'->>'semi-1'=mids[5]::text, 'Semifinal winner changed after locking';
    end if;
  end loop;
  assert state->'final_order'->>0=mids[2]::text and state->'final_order'->>1=mids[5]::text
    and state->'final_order'->>2=mids[1]::text, 'Upset final/bronze seed tiebreak incorrect';
  lid:=pg_temp.make_playoff_fixture(4,'dingers_only',2);
  select array_agg(id order by slot_index) into mids from public.bestball_members where league_id=lid;
  for w in 3..4 loop
    for i in 1..4 loop
      pts:=case when w=3 and i in (1,3) then 100 when w=4 and i in (2,4) then 101 else 0 end;
      insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,matchup_result,is_final,week_ends_at)
        values(lid,mids[i],w,pts,'tie',true,now()-interval '2 days');
    end loop;
    state:=public.refresh_bestball_playoffs(lid);
    if w=3 then assert state->>'completed_at' is null,'Two-week series completed after one week'; end if;
  end loop;
  assert state->'final_order'->>0=mids[2]::text and state->'final_order'->>1=mids[1]::text
    and state->'final_order'->>2=mids[4]::text, 'Two-week final/bronze totals incorrect';
  raise notice 'PASS: upset final + bronze ties, two-week series, Dingers and mid-season start';
end $$;

select 'ok 1 - Best Ball playoffs and RR settlement';
rollback;
