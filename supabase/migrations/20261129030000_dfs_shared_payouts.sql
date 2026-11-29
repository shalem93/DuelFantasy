-- Payouts belong to the submitted entry, regardless of which device scored it.
create schema if not exists dfs_settlement_private;
revoke all on schema dfs_settlement_private from public,anon,authenticated;

create or replace function dfs_settlement_private.payout_table(entries int) returns int[]
language sql immutable strict set search_path='' as $$
  with ranks as (
    select n, case n when 1 then 1000 when 2 then 700 when 3 then 500 when 4 then 350
      when 5 then 280 when 6 then 220 when 7 then 180 when 8 then 150 else
      case when n<=10 then 130 when n<=15 then 100 when n<=20 then 80 when n<=30 then 65
           when n<=45 then 55 when n<=72 then 45 when n<=108 then 35 when n<=162 then 30
           when n<=252 then 25 else 20 end end weight
    from generate_series(1,entries) n
  ), sized as (
    select greatest(1,least(entries-1,round(entries*0.2115)::int)) paid
  ), scaled as (
    select n,(10::bigint*(entries-paid)*weight) numerator,sum(weight) over () denominator
    from ranks cross join sized where n<=paid
  ), rounded as (
    select n,(numerator/denominator)::int base,
      row_number() over(order by numerator%denominator desc,n) remainder_order
    from scaled
  )
  select array_agg(case entries
    when 2 then case when n=1 then 10 else -10 end
    when 3 then case when n=1 then 20 else -10 end
    when 5 then case when n=1 then 40 else -10 end
    when 10 then case n when 1 then 40 when 2 then 20 when 3 then 10 else -10 end
    when 100 then case n when 1 then 350 when 2 then 200 when 3 then 120 when 4 then 80 when 5 then 60
      else case when n<=8 then 40 when n<=12 then 30 when n<=20 then 20 when n<=30 then 10 else -10 end end
    when 500 then case n when 1 then 500 when 2 then 350 when 3 then 250 when 4 then 180 when 5 then 140 when 6 then 110
      else case when n<=8 then 90 when n<=12 then 70 when n<=18 then 55 when n<=27 then 45
        when n<=40 then 35 when n<=60 then 30 when n<=90 then 25 when n<=150 then 20 else -10 end end
    when 2000 then case when n<=423 then weight else -10 end
    else case when n<=paid then base + (remainder_order<=10*(entries-paid) -
      (select coalesce(sum(base),0) from rounded))::int else -10 end
  end order by n)
  from ranks cross join sized left join rounded using(n);
$$;

-- Check the actual archived field, including every submitted human lineup
-- and every tied rank, before treating a zero as an unpaid result.
create or replace function dfs_settlement_private.repair_saved_payouts(tournament text) returns integer
language plpgsql security definer set search_path='' as $$
declare t public.dfs_tournaments; payouts int[]; n int; changed int;
begin
  select * into t from public.dfs_tournaments where id=tournament and is_settled for update;
  if not found or t.lock_time>=now() or t.total_entries not between 2 and 10000 then return 0; end if;
  if not exists(select 1 from public.dfs_tournament_results where tournament_id=tournament
    and not is_bot and user_id is not null and rr_delta=0) then return 0; end if;
  select count(*) into n from public.dfs_tournament_results where tournament_id=tournament;
  if n<>t.total_entries or not exists(select 1 from public.dfs_tournament_results where tournament_id=tournament and total_points<>0)
    then return 0; end if;

  if exists (
    with submitted as (
      select user_id,lineup_player_ids from public.dfs_entries where tournament_id=tournament
    ), archived as (
      select user_id,lineup_player_ids from public.dfs_tournament_results where tournament_id=tournament and not is_bot
    )
    (select * from submitted except all select * from archived)
    union all
    (select * from archived except all select * from submitted)
  ) then return 0; end if;
  if exists (
    with field as (
      select rank,total_points,row_number() over(order by total_points desc,rank,id) as position,
        lag(total_points) over(order by total_points desc,rank,id) as prior
      from public.dfs_tournament_results where tournament_id=tournament
    ), places as (
      select rank,total_points,max(position) filter (where prior is null or prior-total_points>=0.001)
        over (order by position rows unbounded preceding) expected
      from field
    )
    select 1 from places where rank is distinct from expected
      or total_points in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8)
  ) then return 0; end if;

  payouts:=dfs_settlement_private.payout_table(n);
  with ties as (
    select rank,count(*)::int tied from public.dfs_tournament_results where tournament_id=tournament group by rank
  ), owed as (
    select ties.rank,(select sum(value)::int from unnest(payouts[ties.rank:ties.rank+ties.tied-1]) as value)/ties.tied delta
    from ties
  )
  update public.dfs_tournament_results r set rr_delta=owed.delta from owed
  where r.tournament_id=tournament and not r.is_bot and r.user_id is not null and r.rank=owed.rank
    and r.rr_delta=0 and owed.delta<>0;
  get diagnostics changed=row_count;
  return changed;
end $$;

create or replace function dfs_settlement_private.repair_on_settlement() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform dfs_settlement_private.repair_saved_payouts(new.id);
  return new;
end $$;
revoke all on all functions in schema dfs_settlement_private from public,anon,authenticated;

drop trigger if exists dfs_shared_payouts_on_settlement on public.dfs_tournaments;
create trigger dfs_shared_payouts_on_settlement after update of is_settled,total_entries on public.dfs_tournaments
for each row when (new.is_settled)
execute function dfs_settlement_private.repair_on_settlement();
