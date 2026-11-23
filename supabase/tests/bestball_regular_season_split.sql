-- Transaction-only fixtures. Also reapply the migration twice to verify adoption
-- of already-paid active leagues without changing completed archives or budgets.
begin;
select '1..1';
create function pg_temp.regular_award_fixture(legacy boolean, same_winner boolean, finished boolean default false) returns uuid language plpgsql as $$
declare lid uuid:=gen_random_uuid(); users uuid[]:='{}'; mids uuid[]:='{}'; uid uuid; mid uuid; i integer; w integer;
begin
  for i in 1..12 loop
    uid:=gen_random_uuid(); mid:=gen_random_uuid(); users:=array_append(users,uid); mids:=array_append(mids,mid);
    insert into auth.users(id) values(uid);
  end loop;
  insert into public.bestball_leagues(id,title,sport,season,status,total_weeks,current_week,max_members,created_by,entry_fee,playoff_version)
    values(lid,'Regular award regression','NBA','test','active',13,12,12,users[1],10,1);
  for i in 1..12 loop
    insert into public.bestball_members(id,league_id,user_id,slot_index,display_name,is_bot) values(mids[i],lid,users[i],i-1,'Team '||i,false);
    for w in 1..11 loop
      insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,matchup_result,is_final,week_ends_at)
        values(lid,mids[i],w,case when i=2 and not same_winner then 120 else 100-i end,
          case when i=1 then 'win' else 'loss' end,true,now()-interval '30 days');
    end loop;
    -- A much larger playoff score cannot win the regular-season points award.
    insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,is_final)
      values(lid,mids[i],12,case when i=12 then 99999 else 100 end,false);
  end loop;
  perform set_config('request.jwt.claim.sub',users[1]::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);
  if legacy then
    insert into public.bestball_playoffs(league_id,seeds,regular_season_winner_id,member_count,regular_end_week,playoff_weeks,prize_pool,regular_award_version,completed_at,final_order)
      values(lid,mids,mids[1],12,11,2,120,1,case when finished then now() end,case when finished then mids end);
    insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta) values(users[1],lid::text,'bestball_season_bonus',30);
    if finished then update public.bestball_leagues set status='completed' where id=lid; end if;
  else
    perform public.refresh_bestball_playoffs(lid);
  end if;
  return lid;
end $$;
create temp table award_fixtures(kind text,league_id uuid);
insert into award_fixtures values('new_distinct',pg_temp.regular_award_fixture(false,false)),
  ('new_same',pg_temp.regular_award_fixture(false,true)),
  ('old_distinct',pg_temp.regular_award_fixture(true,false)),
  ('old_same',pg_temp.regular_award_fixture(true,true)),
  ('completed_legacy',pg_temp.regular_award_fixture(true,false,true));
\ir ../migrations/20261122010000_bestball_regular_season_split.sql
\ir ../migrations/20261122010000_bestball_regular_season_split.sql

do $$
declare f record; p public.bestball_playoffs; winner_user uuid; points_user uuid; expected_user uuid; n integer; a integer[]; pool integer;
begin
  for pool in 0..1000 loop
    a:=bestball_postseason.regular_prizes(pool);
    assert a[1]+a[2]=pool/4 and a[1]-a[2] between 0 and 1, 'Regular split rounding lost RR';
    assert a[1]+a[2]+(select sum(x) from unnest(bestball_postseason.prizes(pool)) x)=pool, 'Total pool changed';
  end loop;
  for f in select * from award_fixtures loop
    select * into p from public.bestball_playoffs where league_id=f.league_id;
    select user_id into winner_user from public.bestball_members where id=p.regular_season_winner_id;
    if f.kind='completed_legacy' then
      assert p.regular_award_version=1 and p.regular_points_winner_id is null,'Completed archive adopted new rules';
      assert (select count(*)=1 and sum(rr_delta)=30 from public.fantasy_rr_ledger where ref_id=f.league_id::text),'Completed RR changed';
      continue;
    end if;
    assert p.regular_award_version=2, 'Active award policy not upgraded';
    select user_id into points_user from public.bestball_members where id=p.regular_points_winner_id;
    select user_id into expected_user from public.bestball_members where league_id=f.league_id and slot_index=case when f.kind like '%same' then 0 else 1 end;
    assert points_user=expected_user, 'Wrong points winner or playoff points included';
    assert (select sum(rr_delta)=30 from public.fantasy_rr_ledger where ref_id=f.league_id::text and kind<>'bestball_entry'), 'Regular award budget changed';
    assert (select sum(rr_delta)=case when points_user=winner_user then 30 else 15 end from public.fantasy_rr_ledger where ref_id=f.league_id::text and user_id=winner_user and kind<>'bestball_entry'), 'Wrong record-winner net award';
    assert (select rr_delta=15 from public.fantasy_rr_ledger where ref_id=f.league_id::text and user_id=points_user and kind='bestball_points_bonus'), 'Points award missing';
    if f.kind like 'old_%' then
      assert (select rr_delta=30 from public.fantasy_rr_ledger where ref_id=f.league_id::text and kind='bestball_season_bonus'), 'Original ledger row rewritten';
      assert (select rr_delta=-15 from public.fantasy_rr_ledger where ref_id=f.league_id::text and kind='bestball_season_split_adjustment'), 'Original 25% not reconciled';
    end if;
    select count(*) into n from public.fantasy_rr_ledger where ref_id=f.league_id::text and kind<>'bestball_entry';
    perform set_config('request.jwt.claim.sub',winner_user::text,true);
    perform public.refresh_bestball_playoffs(f.league_id); perform public.refresh_bestball_playoffs(f.league_id);
    assert (select count(*)=n from public.fantasy_rr_ledger where ref_id=f.league_id::text and kind<>'bestball_entry'), 'Repeated settlement duplicated awards';
    begin
      insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta) values(winner_user,f.league_id::text,'bestball_season_bonus',30);
      raise exception 'Old full-share claim accepted';
    exception when raise_exception then if sqlerrm='Old full-share claim accepted' then raise; end if; end;
    if points_user<>winner_user then
      begin
        insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta) values(winner_user,f.league_id::text,'bestball_points_bonus',15);
        raise exception 'Wrong user points claim accepted';
      exception when raise_exception then if sqlerrm='Wrong user points claim accepted' then raise; end if; end;
    end if;
    -- Once awarded, the points winner is frozen just like the seeds.
    update public.bestball_weekly_scores set total_points=999999 where league_id=f.league_id and member_id=p.seeds[12] and week=1;
    perform public.refresh_bestball_playoffs(f.league_id);
    assert (select regular_points_winner_id=p.regular_points_winner_id from public.bestball_playoffs where league_id=f.league_id), 'Award recipient changed after seeding';
  end loop;
  assert not has_function_privilege('authenticated','bestball_postseason.award_regular_season(uuid)','execute'), 'Private award writer exposed';
  raise notice 'PASS: distinct/same winners, already-paid active leagues, completed archives, exact budgets, duplicate/forged claims, frozen points leaders';
end $$;
select 'ok 1 - regular-season record and points awards';
rollback;
