begin;
select '1..1';
do $$
declare tid text:='dfs-payout-test-'||gen_random_uuid(); first_user uuid:=gen_random_uuid(); second_user uuid:=gen_random_uuid(); curve int[];
begin
  curve:=dfs_settlement_private.payout_table(2000);
  assert curve[68]=45 and curve[423]=20 and curve[424]=-10 and curve[570]=-10;
  assert dfs_settlement_private.payout_table(10)=array[40,20,10,-10,-10,-10,-10,-10,-10,-10];
  assert (select sum(n)=0 from unnest(dfs_settlement_private.payout_table(43)) n);
  insert into auth.users(id) values(first_user),(second_user);
  insert into public.dfs_tournaments(id,title,league,lock_time,total_entries) values(tid,'DFS fixture','NBA',now()-interval '1 day',3);
  insert into public.dfs_entries(tournament_id,user_id,lineup_player_ids)
    values(tid,first_user,array['a']), (tid,second_user,array['b']);
  insert into public.dfs_tournament_results(tournament_id,user_id,entry_name,lineup_player_ids,total_points,rank,rr_delta,is_bot,is_current_user)
    values(tid,first_user,'first',array['a'],20,1,0,false,false), (tid,second_user,'other',array['b'],15,2,0,false,false);
  update public.dfs_tournaments set is_settled=true where id=tid;
  assert dfs_settlement_private.repair_saved_payouts(tid)=0, 'Partial field changed a payout';
  insert into public.dfs_tournament_results(tournament_id,entry_name,lineup_player_ids,total_points,rank,is_bot)
    values(tid,'bot',array['c'],20,1,true);
  assert dfs_settlement_private.repair_saved_payouts(tid)=0, 'Inconsistent tie group accepted';
  update public.dfs_tournament_results set rank=3 where tournament_id=tid and entry_name='other';
  update public.dfs_tournaments set is_settled=false where id=tid;
  update public.dfs_tournaments set is_settled=true where id=tid;
  assert (select rr_delta=5 from public.dfs_tournament_results where tournament_id=tid and user_id=first_user), 'Shared tie payout missing';
  assert (select rr_delta=-10 from public.dfs_tournament_results where tournament_id=tid and user_id=second_user), 'Human loss missing';
  assert (select rr_delta=0 from public.dfs_tournament_results where tournament_id=tid and is_bot), 'Bot received RR';
  assert dfs_settlement_private.repair_saved_payouts(tid)=0, 'Second repair altered awards';
  assert not has_schema_privilege('authenticated','dfs_settlement_private','usage');
end $$;
select 'ok 1 - verified full-field payout, tie pools, personal-settler independence and retries';
rollback;
