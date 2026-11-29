-- A final snapshot already passed the sport's calendar and full-feed checks.
-- Keep frozen playoff scores safe from late provisional writes by old clients.
create or replace function bestball_postseason.validate_week() returns trigger
language plpgsql security definer set search_path='' as $$
declare sport_code text; regular_end integer;
begin
  select sport into sport_code from public.bestball_leagues where id=new.league_id and playoff_version=1;
  if not found then return new; end if;
  select regular_end_week into regular_end from public.bestball_playoffs where league_id=new.league_id;
  if exists(select 1 from public.bestball_playoffs where league_id=new.league_id and completed_at is not null) then
    if tg_op='UPDATE' then return old; else raise exception 'Completed league scores are final'; end if;
  end if;
  if tg_op='UPDATE' and old.is_final and (not new.is_final or old.week>regular_end) then
    return old;
  end if;
  if new.is_final and (tg_op='INSERT' or not old.is_final) then
    if new.week_ends_at is null or new.week_ends_at>now() then
      raise exception 'A live week cannot be finalized';
    end if;
    if sport_code='CFB' and new.week_ends_at+interval '1 day'>now()
       and exists (
         select 1 from jsonb_object_keys(coalesce(to_jsonb(new.player_points),'{}'::jsonb)) as player(id)
         where to_jsonb(new.player_stats)->player.id->'_CFB_FINAL' is distinct from '1'::jsonb
       ) then
      raise exception 'Early CFB grading requires a verified final box score';
    end if;
  end if;
  return new;
end $$;

-- Settle from complete stored snapshots even if the client went away after
-- saving scores. The shared cursor follows consecutive finalized weeks.
create or replace function bestball_postseason.reconcile_ready_leagues(target_league uuid default null)
returns integer language plpgsql set search_path='' as $$
declare league record; settled integer:=0; previous_role text:=current_setting('request.jwt.claim.role',true);
begin
  perform set_config('request.jwt.claim.role','service_role',true);
  for league in
    select l.id, l.current_week, l.total_weeks, weeks.finished_through
    from public.bestball_leagues l
    left join public.bestball_playoffs p on p.league_id=l.id
    cross join lateral (
      select count(*) as teams from public.bestball_members m where m.league_id=l.id
    ) field
    cross join lateral (
      select coalesce(min(w) - 1,l.total_weeks) as finished_through
      from generate_series(l.scoring_start_week,l.total_weeks) w
      left join (
        select s.week,count(*) as members
        from public.bestball_weekly_scores s
        join public.bestball_members m on m.id=s.member_id and m.league_id=l.id
        where s.league_id=l.id and s.is_final group by s.week
      ) graded on graded.week=w
      where graded.members is distinct from field.teams
    ) weeks
    where l.status='active' and l.playoff_version=1 and p.completed_at is null and field.teams>=4
      and (target_league is null or l.id=target_league)
      and (
        l.current_week < least(l.total_weeks,weeks.finished_through+1)
        or (p.league_id is null and weeks.finished_through >= l.total_weeks - case when field.teams>=14 then 3 else 2 end)
        or weeks.finished_through=l.total_weeks
        or (p.member_count>6 and weeks.finished_through>=l.total_weeks-1 and not (p.round_winners ?& array['semi-1','semi-2']))
        or (p.member_count>=14 and weeks.finished_through>=l.total_weeks-2 and not (p.round_winners ?& array['quarter-1','quarter-2']))
      )
    order by l.id
    for update of l skip locked
  loop
    begin
      update public.bestball_leagues set current_week=least(league.total_weeks,league.finished_through+1)
      where id=league.id and current_week<least(league.total_weeks,league.finished_through+1);
      perform public.refresh_bestball_playoffs(league.id);
      settled:=settled+1;
    exception when others then
      raise warning 'Best Ball settlement failed for league %: %',league.id,sqlerrm;
    end;
  end loop;
  perform set_config('request.jwt.claim.role',coalesce(previous_role,''),true);
  return settled;
end $$;

revoke all on function bestball_postseason.reconcile_ready_leagues(uuid) from public,anon,authenticated;
select cron.schedule('bestball-playoff-advancement','* * * * *',
  'select bestball_postseason.reconcile_ready_leagues()');
