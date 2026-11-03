-- Run after the migration; every fixture rolls back. No real contest or RR writes.
begin;
select '1..1';
do $$
declare uid uuid := gen_random_uuid(); tid text := 'nba-pregame-test-'||gen_random_uuid(); scope jsonb;
  g1 timestamptz := clock_timestamp()+interval '10 minutes'; g2 timestamptz := clock_timestamp()+interval '30 minutes';
  bots jsonb := '[{"name":"bot-a","player_ids":["p1","p2","p3","p4"],"player_salaries":{"p1":4000,"p2":4000,"p3":4000,"p4":4000}}]';
  changed jsonb; sig jsonb; stamp timestamptz; saved jsonb; claims integer; snapshots jsonb;
begin
  assert not has_function_privilege('anon','public.publish_dfs_pregame_update(text,jsonb,jsonb,jsonb,timestamptz)','execute'),'Anon can publish';
  assert not has_function_privilege('authenticated','public.publish_dfs_pregame_update(text,jsonb,jsonb,jsonb,timestamptz)','execute'),'Player can publish';
  assert not has_table_privilege('authenticated','public.dfs_pregame_scopes','update'),'Player can forge a snapshot';
  assert not has_table_privilege('anon','public.dfs_pregame_scopes','select'),'Anon can read registered scopes';
  insert into auth.users(id) values(uid);
  perform set_config('request.jwt.claim.sub',uid::text,true);
  insert into public.dfs_tournaments(id,title,league,lock_time,player_salaries,bot_field)
    values(tid,'Pregame guard test','NBA',g1,'{"p1":4000,"p2":4000,"p3":4000,"p4":4000,"rookie":1000,"expensive":15000}',bots);
  scope := jsonb_build_object('tournament_id',tid,'sport','NBA','salary_cap',20000,'is_single_game',false,
    'slots',jsonb_build_array('PG','SG','F','UTIL'),'games',jsonb_build_array(jsonb_build_object('id','early','start',g1,'away','A','home','B'),jsonb_build_object('id','late','start',g2,'away','C','home','D')),
    'players',jsonb_build_array(jsonb_build_object('id','p1','salary',4000,'game_id','early'),jsonb_build_object('id','p2','salary',4000,'game_id','late'),jsonb_build_object('id','p3','salary',4000,'game_id','late'),jsonb_build_object('id','p4','salary',4000,'game_id','late'),jsonb_build_object('id','rookie','salary',1000,'game_id','late'),jsonb_build_object('id','expensive','salary',15000,'game_id','late')));
  assert not public.register_dfs_pregame_scope(scope),'Non-entrant registered a contest';
  insert into public.dfs_entries(tournament_id,user_id,lineup_player_ids) values(tid,uid,array['p1','p2','p3','p4']);
  assert public.register_dfs_pregame_scope(scope),'Valid registration failed';
  assert not public.register_dfs_pregame_scope(jsonb_set(scope,'{players,0,salary}','1')),'Wrong canonical prices accepted';
  update public.dfs_tournaments set lock_time=clock_timestamp()-interval '1 minute' where id=tid;
  assert not public.register_dfs_pregame_scope(scope),'Post-lock registration accepted';
  update public.dfs_tournaments set lock_time=g1 where id=tid;
  stamp := clock_timestamp();
  sig := jsonb_build_object('rookie',jsonb_build_object('projection',24,'out',false,'starter',true,'game_id','late','observed_at',stamp));
  changed := jsonb_set(bots,'{0,player_ids,1}','"rookie"');
  assert public.publish_dfs_pregame_update(tid,bots,changed,sig,stamp),'Valid pre-lock update rejected';
  assert (select lineup_player_ids=array['p1','p2','p3','p4'] from public.dfs_entries where tournament_id=tid),'Human lineup changed';
  saved := changed;
  assert not public.publish_dfs_pregame_update(tid,bots,bots,sig,clock_timestamp()),'Stale compare-and-swap accepted';
  assert not public.publish_dfs_pregame_update(tid,saved,jsonb_set(saved,'{0,name}','"other"'),sig,clock_timestamp()),'Bot identity changed';
  assert not public.publish_dfs_pregame_update(tid,saved,jsonb_set(saved,'{0,player_ids,2}','"rookie"'),sig,clock_timestamp()),'Duplicate players accepted';
  assert not public.publish_dfs_pregame_update(tid,saved,jsonb_set(saved,'{0,player_ids,2}','"missing"'),sig,clock_timestamp()),'Unknown player accepted';
  assert not public.publish_dfs_pregame_update(tid,saved,jsonb_set(saved,'{0,player_ids,2}','"expensive"'),sig,clock_timestamp()),'Over-cap field accepted';
  assert not public.publish_dfs_pregame_update(tid,saved,saved,jsonb_set(sig,'{rookie,observed_at}',to_jsonb(g2+interval '1 minute')),clock_timestamp()),'Post-game fact accepted';
  assert not public.publish_dfs_pregame_update(tid,saved,saved,sig#-'{rookie,observed_at}',clock_timestamp()),'Missing observation time accepted';
  assert not public.publish_dfs_pregame_update(tid,saved,saved,jsonb_set(sig,'{rookie,projection}','"fake"'),clock_timestamp()),'Non-numeric projection accepted';
  assert not public.publish_dfs_pregame_update(tid,saved,saved,sig,stamp),'Old observation overwrote newer snapshot';
  -- Move the first game across lock, leaving the second game open.
  update public.dfs_pregame_scopes set games=jsonb_set(games,'{0,start}',to_jsonb(clock_timestamp()-interval '1 minute')) where tournament_id=tid;
  assert not public.publish_dfs_pregame_update(tid,saved,jsonb_set(saved,'{0,player_ids,0}','"p2"'),sig,clock_timestamp()),'Started player was removed';
  assert not public.publish_dfs_pregame_update(tid,saved,jsonb_set(jsonb_set(saved,'{0,player_ids,0}','"p2"'),'{0,player_ids,2}','"p1"'),sig,clock_timestamp()),'Started player moved slots';
  changed := jsonb_set(saved,'{0,player_ids,1}','"p2"');
  assert public.publish_dfs_pregame_update(tid,saved,changed,sig,clock_timestamp()),'Unstarted late-game slot could not change';
  saved := changed;
  update public.dfs_pregame_scopes set games=jsonb_set(games,'{1,start}',to_jsonb(clock_timestamp()-interval '1 minute')) where tournament_id=tid;
  assert not public.publish_dfs_pregame_update(tid,saved,jsonb_set(saved,'{0,player_ids,1}','"rookie"'),sig,clock_timestamp()),'Last-second lock race changed a started game';
  assert (select bot_field=saved from public.dfs_tournaments where id=tid),'Rejected update mutated field';
  update public.dfs_tournaments set is_settled=true where id=tid;
  assert not public.publish_dfs_pregame_update(tid,saved,saved,sig,clock_timestamp()),'Settled field updated';
  assert public.authorize_dfs_pregame_job((select decrypted_secret from vault.decrypted_secrets where name='dfs_pregame_job_token')),'Worker token failed';
  assert not public.authorize_dfs_pregame_job('wrong'),'Invalid worker token accepted';
  assert not has_function_privilege('authenticated','public.authorize_dfs_pregame_job(text)','execute'),'Player can test worker credential';
  assert exists(select 1 from cron.job where jobname='dfs-pregame-intelligence'),'Background job missing';
end $$;
select 'ok 1 - pregame registration, identity, budget, access control and per-game lock guards';
rollback;
