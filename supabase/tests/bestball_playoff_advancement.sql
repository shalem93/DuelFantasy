begin;
select '1..1';
do $$
declare lid uuid:=gen_random_uuid(); uid uuid:=gen_random_uuid(); mids uuid[]:='{}';
  i integer; w integer; takes integer;
begin
  insert into auth.users(id) values(uid);
  insert into public.bestball_leagues(id,title,sport,season,status,total_weeks,current_week,max_members,created_by,entry_fee,playoff_version)
    values(lid,'Stalled bracket regression','CFB','test','active',4,4,8,uid,10,1);
  for i in 1..8 loop
    mids:=array_append(mids,gen_random_uuid());
    insert into public.bestball_members(id,league_id,user_id,slot_index,display_name,is_bot)
      values(mids[i],lid,case when i=1 then uid end,i-1,'Team '||i,i<>1);
    for w in 1..4 loop
      insert into public.bestball_weekly_scores(league_id,member_id,week,total_points,matchup_result,is_final,week_ends_at)
        values(lid,mids[i],w,100-i,'tie',w<>3 or i<>4,now()-interval '2 days');
    end loop;
  end loop;
  takes:=bestball_postseason.reconcile_ready_leagues(lid);
  assert takes=1, 'Final regular season did not seed';
  assert (select not (round_winners ? 'semi-1') and completed_at is null
          from public.bestball_playoffs where league_id=lid), 'Provisional semifinal advanced';
  update public.bestball_weekly_scores set is_final=true where league_id=lid and member_id=mids[4] and week=3;
  takes:=bestball_postseason.reconcile_ready_leagues(lid);
  assert takes=1, 'Failed to settle a bracket behind the league cursor';
  assert (select completed_at is not null and final_order[1]=mids[1] and final_order[3]=mids[3]
          from public.bestball_playoffs where league_id=lid), 'Stored final scores did not advance and settle';
  assert (select status='completed' and current_week=4 from public.bestball_leagues where id=lid), 'Wrong finished league state';
  assert bestball_postseason.reconcile_ready_leagues(lid)=0, 'Completed league retried';
  assert (select count(*)=1 from public.fantasy_rr_ledger where ref_id=lid::text and kind='bestball_payout'), 'Missing or duplicate payout';
  assert not has_function_privilege('authenticated','bestball_postseason.reconcile_ready_leagues(uuid)','execute'),
    'Settlement scheduler exposed to clients';
end $$;
select 'ok 1 - provisional round blocked, lagging bracket advanced, payout issued once';
rollback;
