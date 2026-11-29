create or replace function bestball_postseason.tick_grading() returns void
language plpgsql security definer set search_path='' as $$
declare target uuid; token text; gateway_jwt text;
begin
  select decrypted_secret into token from vault.decrypted_secrets where name='bestball_grader_token';
  -- The deployment uses the project's anon JWT for the gateway layer.
  -- The independent Vault token is still required by the function.
  select decrypted_secret into gateway_jwt from vault.decrypted_secrets where name='bestball_grader_gateway_jwt';
  if token is null or gateway_jwt is null then return; end if;
  for target in
    select l.id from public.bestball_leagues l left join bestball_postseason.grade_jobs j on j.league_id=l.id
    where l.status='active' and l.playoff_version=1 and coalesce(j.next_attempt,now())<=now()
      and (j.lease_until is null or j.lease_until<now())
    order by coalesce(j.next_attempt,'-infinity'::timestamptz),l.id limit 8
  loop
    perform net.http_post(
      url:='https://myhyzjfsyfvwmzknjdof.supabase.co/functions/v1/bestball-grading',
      headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||gateway_jwt,'x-bestball-job-token',token),
      body:=jsonb_build_object('league_id',target),timeout_milliseconds:=145000);
  end loop;
end $$;
revoke all on function bestball_postseason.tick_grading() from public,anon,authenticated;
