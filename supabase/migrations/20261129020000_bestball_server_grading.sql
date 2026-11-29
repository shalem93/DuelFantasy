-- Final stat ingestion and league advancement are independent of connected clients.
create table if not exists bestball_postseason.grade_jobs (
  league_id uuid primary key references public.bestball_leagues(id) on delete cascade,
  next_attempt timestamptz not null default now(),
  lease_id uuid,
  lease_until timestamptz,
  last_error text
);
revoke all on bestball_postseason.grade_jobs from public,anon,authenticated;

create or replace function public.authorize_bestball_grader(p_token text) returns boolean
language sql security definer set search_path='' as $$
  select exists(select 1 from vault.decrypted_secrets
    where name='bestball_grader_token' and decrypted_secret=p_token);
$$;

create or replace function public.claim_bestball_grade(p_league_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare l public.bestball_leagues; lease uuid; target_week integer; teams integer; members jsonb;
begin
  select * into l from public.bestball_leagues where id=p_league_id and status='active' and playoff_version=1;
  if not found then return null; end if;
  select count(*),jsonb_agg(m.id order by m.slot_index) into teams,members
  from public.bestball_members m where m.league_id=l.id;
  if teams<4 then return null; end if;
  select min(w) into target_week
  from generate_series(l.scoring_start_week,l.total_weeks) w
  where (select count(*) from public.bestball_weekly_scores s join public.bestball_members m on m.id=s.member_id and m.league_id=l.id
         where s.league_id=l.id and s.week=w and s.is_final)<>teams;
  if target_week is null then return null; end if;

  insert into bestball_postseason.grade_jobs(league_id) values(l.id) on conflict do nothing;
  update bestball_postseason.grade_jobs set lease_id=gen_random_uuid(),lease_until=now()+interval '4 minutes'
  where league_id=l.id and next_attempt<=now() and (lease_until is null or lease_until<now())
  returning lease_id into lease;
  if lease is null then return null; end if;
  return jsonb_build_object('lease',lease,'league',to_jsonb(l)-'invite_code'-'created_by','member_ids',members,'week',target_week,
    'picks',(select coalesce(jsonb_agg(jsonb_build_object('player_id',p.player_id,'member_id',p.member_id,
      'player_position',p.player_position,'player_team',p.player_team)),'[]') from public.bestball_picks p where p.league_id=l.id),
    'frozen',(select coalesce(jsonb_agg(jsonb_build_object('member_id',s.member_id,'total_points',s.total_points)),'[]')
     from public.bestball_weekly_scores s where s.league_id=l.id and s.week=target_week and s.is_final),
    'bracket',(select to_jsonb(p) from public.bestball_playoffs p where p.league_id=l.id));
end $$;

create or replace function public.finish_bestball_grade(p_league_id uuid,p_lease uuid,p_error text default null)
returns void language sql security definer set search_path='' as $$
  update bestball_postseason.grade_jobs
  set lease_id=null,lease_until=null,next_attempt=now()+interval '30 minutes',last_error=left(p_error,200)
  where league_id=p_league_id and lease_id=p_lease;
$$;

create or replace function public.publish_bestball_grade(p_league_id uuid,p_lease uuid,p_week integer,
  p_ends_at timestamptz,p_members jsonb,p_daily jsonb) returns boolean
language plpgsql security definer set search_path='' as $$
declare l public.bestball_leagues; teams integer; expected_week integer; regular_end integer;
begin
  select * into l from public.bestball_leagues where id=p_league_id and status='active' and playoff_version=1 for update;
  if not found or p_ends_at is null or p_ends_at>now() then return false; end if;
  if not exists(select 1 from bestball_postseason.grade_jobs where league_id=l.id and lease_id=p_lease and lease_until>now() for update)
    then return false; end if;
  select count(*) into teams from public.bestball_members where league_id=l.id;
  select min(w) into expected_week from generate_series(l.scoring_start_week,l.total_weeks) w
    where (select count(*) from public.bestball_weekly_scores s join public.bestball_members m on m.id=s.member_id and m.league_id=l.id
           where s.league_id=l.id and s.week=w and s.is_final)<>teams;
  if expected_week is distinct from p_week or teams<4 or jsonb_array_length(p_members)<>teams then return false; end if;
  if (select count(distinct r.member_id) from jsonb_to_recordset(p_members) r(member_id uuid)
      join public.bestball_members m on m.id=r.member_id and m.league_id=l.id)<>teams then return false; end if;
  regular_end:=l.total_weeks-case when teams>=14 then 3 else 2 end;
  if p_week>regular_end and not exists(select 1 from public.bestball_playoffs where league_id=l.id) then return false; end if;

  -- Weekly and daily rows commit together. A concurrent client or replay
  -- can never replace a row that has already passed final grading.
  delete from public.bestball_daily_scores d where d.league_id=l.id and d.week=p_week and not exists (
    select 1 from public.bestball_weekly_scores s where s.league_id=l.id and s.week=p_week and s.member_id=d.member_id and s.is_final);
  insert into public.bestball_daily_scores(league_id,member_id,week,game_date,player_points,player_stats)
    select l.id,r.member_id,p_week,r.game_date,r.player_points,r.player_stats
    from jsonb_to_recordset(p_daily) r(member_id uuid,game_date date,player_points jsonb,player_stats jsonb)
    join public.bestball_members m on m.id=r.member_id and m.league_id=l.id
    where not exists(select 1 from public.bestball_weekly_scores s where s.league_id=l.id and s.week=p_week and s.member_id=r.member_id and s.is_final)
    on conflict(league_id,member_id,week,game_date) do update set player_points=excluded.player_points,player_stats=excluded.player_stats;

  insert into public.bestball_weekly_scores as saved(league_id,member_id,week,total_points,scoring_player_ids,
    player_points,player_stats,opponent_member_id,matchup_result,is_final,week_ends_at)
  select l.id,r.member_id,p_week,r.total_points,r.scoring_player_ids,r.player_points,r.player_stats,
    r.opponent_member_id,r.matchup_result,true,p_ends_at
    from jsonb_to_recordset(p_members) r(member_id uuid,total_points float8,scoring_player_ids text[],
      player_points jsonb,player_stats jsonb,opponent_member_id uuid,matchup_result text)
    on conflict(league_id,member_id,week) do update set total_points=excluded.total_points,scoring_player_ids=excluded.scoring_player_ids,
      player_points=excluded.player_points,player_stats=excluded.player_stats,opponent_member_id=excluded.opponent_member_id,
      matchup_result=excluded.matchup_result,is_final=true,week_ends_at=excluded.week_ends_at,computed_at=now()
    where not saved.is_final;

  if (select count(*) from public.bestball_weekly_scores s where s.league_id=l.id and s.week=p_week and s.is_final)<>teams then
    raise exception 'Final score snapshot rejected by a scoring guard';
  end if;
  perform bestball_postseason.reconcile_ready_leagues(l.id);
  -- The settlement RPC writes the full final order; active standings still
  -- rank by the finalized regular season, with the original slot tiebreaker.
  if exists(select 1 from public.bestball_leagues where id=l.id and status='active') then
    insert into public.bestball_standings(league_id,member_id,total_points,weeks_scored,rank,wins,losses)
    select l.id,id,points,weeks,rank() over (order by wins desc,points desc,slot_index,id),wins,losses
    from (
      select m.id,m.slot_index,coalesce(sum(s.total_points),0) points,count(s.*) weeks,
        count(*) filter(where l.scoring_mode<>'dingers_only' and s.matchup_result='win') wins,
        count(*) filter(where l.scoring_mode<>'dingers_only' and s.matchup_result='loss') losses
      from public.bestball_members m left join public.bestball_weekly_scores s
        on s.member_id=m.id and s.league_id=l.id and s.week<=regular_end and s.is_final
      where m.league_id=l.id group by m.id,m.slot_index
    ) totals on conflict(league_id,member_id) do update set total_points=excluded.total_points,weeks_scored=excluded.weeks_scored,
      rank=excluded.rank,wins=excluded.wins,losses=excluded.losses,updated_at=now();
  end if;
  update bestball_postseason.grade_jobs set next_attempt=now(),lease_id=null,lease_until=null,last_error=null where league_id=l.id;
  return true;
end $$;

revoke all on function public.authorize_bestball_grader(text),public.claim_bestball_grade(uuid),
  public.finish_bestball_grade(uuid,uuid,text),public.publish_bestball_grade(uuid,uuid,integer,timestamptz,jsonb,jsonb)
  from public,anon,authenticated;
grant execute on function public.authorize_bestball_grader(text),public.claim_bestball_grade(uuid),
  public.finish_bestball_grade(uuid,uuid,text),public.publish_bestball_grade(uuid,uuid,integer,timestamptz,jsonb,jsonb)
  to service_role;

do $$ begin
  if not exists(select 1 from vault.secrets where name='bestball_grader_token') then
    perform vault.create_secret(gen_random_uuid()::text || gen_random_uuid()::text,'bestball_grader_token');
  end if;
end $$;
create or replace function bestball_postseason.tick_grading() returns void
language plpgsql security definer set search_path='' as $$
declare target uuid; token text;
begin
  select decrypted_secret into token from vault.decrypted_secrets where name='bestball_grader_token';
  if token is null then return; end if;
  for target in
    select l.id from public.bestball_leagues l left join bestball_postseason.grade_jobs j on j.league_id=l.id
    where l.status='active' and l.playoff_version=1 and coalesce(j.next_attempt,now())<=now()
      and (j.lease_until is null or j.lease_until<now())
    order by coalesce(j.next_attempt,'-infinity'::timestamptz),l.id limit 8
  loop
    perform net.http_post(
      url:='https://myhyzjfsyfvwmzknjdof.supabase.co/functions/v1/bestball-grading',
      headers:=jsonb_build_object('Content-Type','application/json','x-bestball-job-token',token),
      body:=jsonb_build_object('league_id',target),timeout_milliseconds:=145000);
  end loop;
end $$;
revoke all on function bestball_postseason.tick_grading() from public,anon,authenticated;
select cron.schedule('bestball-grading','*/2 * * * *','select bestball_postseason.tick_grading()');
select pg_notify('pgrst','reload schema');
