begin;
set local role postgres;
select '1..1';
do $$
begin
  assert exists(select 1 from information_schema.columns where table_schema='public' and table_name='bestball_leagues' and column_name='draft_pick_deadline'), 'Server deadline missing';
  assert to_regprocedure('public.prepare_bestball_draft(uuid,jsonb,integer,text[])') is not null, 'Draft setup RPC missing';
  assert to_regprocedure('public.get_bestball_draft_board(uuid)') is not null, 'Shared board RPC missing';
  assert not has_schema_privilege('authenticated','bestball_draft','usage'), 'Draft queues exposed';
  assert not has_function_privilege('anon','public.prepare_bestball_draft(uuid,jsonb,integer,text[])','execute'), 'Anonymous draft access';
  assert (select count(*)=1 from cron.job where jobname='bestball-draft-clock' and active), 'Clock worker inactive';
  assert (select username='postgres' from cron.job where jobname='bestball-draft-clock'), 'Clock role is not durable';
  assert exists(select 1 from cron.job_run_details d join cron.job j using(jobid) where j.jobname='bestball-draft-clock' and d.status='succeeded' and d.start_time>now()-interval '5 minutes'), 'Clock worker has not run successfully';
end $$;
select 'ok 1 - deployed clock, shared board, private queues, permissions and successful scheduled execution';
rollback;
