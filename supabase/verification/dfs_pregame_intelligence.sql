-- Read-only deployed-worker verification. No contest, entry or credential writes.
begin;
set local role postgres;
select '1..1';
do $$
begin
  assert to_regclass('public.dfs_pregame_scopes') is not null, 'Pregame scopes missing';
  assert to_regprocedure('public.register_dfs_pregame_scope(jsonb)') is not null, 'Registration RPC missing';
  assert to_regprocedure('public.publish_dfs_pregame_update(text,jsonb,jsonb,jsonb,timestamptz)') is not null, 'Guarded publisher missing';
  assert not has_schema_privilege('authenticated','dfs_pregame_private','usage'), 'Worker configuration exposed';
  assert not has_table_privilege('authenticated','public.dfs_pregame_scopes','update'), 'Client can forge facts';
  assert not has_function_privilege('authenticated','public.publish_dfs_pregame_update(text,jsonb,jsonb,jsonb,timestamptz)','execute'), 'Client can publish bot changes';
  assert has_function_privilege('authenticated','public.register_dfs_pregame_scope(jsonb)','execute'), 'Entrant registration unavailable';
  assert exists(select 1 from cron.job where jobname='dfs-pregame-intelligence' and active and schedule='30 seconds' and username='postgres'), 'Durable schedule missing';
  assert exists(select 1 from cron.job_run_details d join cron.job j using(jobid) where j.jobname='dfs-pregame-intelligence' and d.status='succeeded' and d.start_time>now()-interval '5 minutes'), 'Scheduled worker has not run successfully';
end $$;
select 'ok 1 - deployed pregame snapshots, private worker, guarded publisher and successful schedule';
rollback;
