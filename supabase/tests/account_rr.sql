begin;
select '1..1';
do $$
declare
  owner_id uuid:=gen_random_uuid(); other_id uuid:=gen_random_uuid();
  game text:='nfl-'||owner_id; hoops text:='ncaam-'||owner_id;
  active text:='nba-'||owner_id; tiers text:='cfb-playoffs-'||owner_id;
  board jsonb;
begin
  assert not has_function_privilege('anon','public.my_rr_breakdown(boolean,boolean)','execute');
  insert into auth.users(id) values(owner_id),(other_id);
  insert into public.profiles(id,username,rr_score) values(owner_id,'rr1-'||owner_id,3000),(other_id,'rr2-'||other_id,3000)
    on conflict (id) do update set rr_score=3000;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  insert into public.dfs_tournaments(id,title,league,lock_time,total_entries,is_settled)
  select t,'RR test','NFL',now()-interval '2 days',2000,t<>active
  from unnest(array[game,hoops,active,tiers,tiers||'#group-private']) t;
  insert into public.dfs_entries(tournament_id,user_id,lineup_number,lineup_player_ids)
    values(game,owner_id,1,array['loss']), (game,owner_id,2,array['win']),
          (hoops,owner_id,1,array['same']), (hoops,owner_id,2,array['same']);
  insert into public.dfs_tournament_results(tournament_id,user_id,entry_name,lineup_player_ids,rr_delta,rank,created_at)
  values (game,owner_id,'User',array['win'],55,35,now()),
         (game,owner_id,'User (2)',array['loss'],-10,560,now()),
         (game,owner_id,'Old name #1',array['loss'],999,1,now()-interval '1 day'),
         (hoops,owner_id,'User #1',array['same'],20,300,now()),
         (hoops,owner_id,'User #2',array['same'],20,300,now()),
         (hoops,other_id,'Visitor',array['other'],500,3,now()),
         (active,owner_id,'User',array['x'],1000,1,now()),
         (tiers,owner_id,'User',array['y'],10,1,now()),
         (tiers||'#group-private',owner_id,'User',array['y'],10,1,now());
  insert into public.pickem_picks(user_id,match_id,picked_team,match_name,gain_rr,loss_rr,result,rr_delta)
    values(owner_id,'test','a','a @ b',10,10,'loss',-10);
  board:=public.my_rr_breakdown(false,true);
  assert (board->>'dfs')::int=85 and (board->>'dfs_count')::int=4;
  assert (board->>'pickem')::int=-10 and (board->>'fantasy')::int=10;
  assert jsonb_array_length(board->'history')=4;
  assert board->'history' @> jsonb_build_array(jsonb_build_object('tid',game,'slot',1,'rr',-10));
  assert (select rr_score=3000 from public.profiles where id=owner_id);
  assert public.my_rr_breakdown(true)=board-'history';
  assert public.my_rr_breakdown(true)=board-'history';
  assert (select rr_score=3085 from public.profiles where id=owner_id);
  assert (select rr_score=3000 from public.profiles where id=other_id);
  perform set_config('request.jwt.claim.sub',other_id::text,true);
  assert (public.my_rr_breakdown()->>'dfs')::int=500;
  -- The display window must never change lifetime totals or the profile.
  insert into public.dfs_tournaments(id,title,league,lock_time,total_entries,is_settled)
    select game||'-'||n,'Archive','NFL',now()-interval '1 year',2000,true
    from generate_series(1,5000) n;
  insert into public.dfs_tournament_results(tournament_id,user_id,entry_name,rr_delta,rank)
    select game||'-'||n,other_id,'Visitor',-10,900 from generate_series(1,5000) n;
  insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta)
    values(other_id,game,'survivor_entry',-10),(other_id,active,'bestball_entry',-250);
  board:=public.my_rr_breakdown(false,true);
  assert (board->>'dfs')::int=-49500 and (board->>'dfs_count')::int=5001;
  assert jsonb_array_length(board->'history')=5000;
  assert (board->>'fantasy')::int=-10;
  assert public.my_rr_breakdown()=board-'history';
end $$;
select 'ok 1 - same-account RR, legacy lineups, shared settlements and idempotent sync';
rollback;
