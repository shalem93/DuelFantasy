-- Best Ball postseason: active/new leagues adopt playoffs; completed history stays unchanged.
-- Older deployments may predate optional midseason league starts.
alter table public.bestball_leagues add column if not exists starts_on date;
alter table public.bestball_leagues add column if not exists playoff_version integer not null default 0;
alter table public.bestball_leagues add column if not exists scoring_start_week integer not null default 1;
alter table public.bestball_leagues alter column playoff_version set default 1;
alter table public.bestball_weekly_scores add column if not exists is_final boolean not null default false;
alter table public.bestball_weekly_scores add column if not exists week_ends_at timestamptz;

update public.bestball_leagues l set scoring_start_week=coalesce(
  (select min(s.week) from public.bestball_weekly_scores s where s.league_id=l.id), l.current_week)
where l.starts_on is not null;
update public.bestball_leagues set playoff_version=1
where status<>'completed' and max_members>=4
  and scoring_start_week<=total_weeks-case when max_members>=14 then 3 else 2 end;
-- These already-concluded rows predate the explicit final stamp. Missing weeks
-- remain missing and block seeding; live/current-week rows are never promoted.
update public.bestball_weekly_scores s set is_final=true
from public.bestball_leagues l where l.id=s.league_id and l.playoff_version=1 and s.week<l.current_week
  and (s.matchup_result in ('win','loss','tie') or l.scoring_mode='dingers_only')
  and (l.sport not in ('NFL','CFB') or exists(select 1 from jsonb_each(coalesce(s.player_stats,'{}')) v
      where coalesce((v.value->>'_V')::double precision,0)>=2))
  and (l.sport<>'CFB' or not exists(select 1 from jsonb_object_keys(coalesce(s.player_points,'{}')) k
      where coalesce(s.player_stats->k->>'_CFB_FINAL','0')<>'1'));

create table if not exists public.bestball_playoffs (
  league_id uuid primary key references public.bestball_leagues(id) on delete cascade,
  seeds uuid[] not null,
  regular_season_winner_id uuid not null references public.bestball_members(id),
  final_order uuid[],
  member_count integer not null,
  regular_end_week integer not null,
  playoff_weeks integer not null,
  prize_pool integer not null,
  seeded_at timestamptz not null default now(),
  completed_at timestamptz
);
alter table public.bestball_playoffs add column if not exists round_winners jsonb not null default '{}';
alter table public.bestball_playoffs enable row level security;
grant select on public.bestball_playoffs to authenticated, service_role;
drop policy if exists bb_playoffs_read on public.bestball_playoffs;
create policy bb_playoffs_read on public.bestball_playoffs for select to authenticated using(true);

create schema if not exists bestball_postseason;
revoke all on schema bestball_postseason from public,anon,authenticated;

create or replace function bestball_postseason.prizes(pool integer) returns integer[]
language plpgsql immutable set search_path='' as $$
declare remaining integer:=pool-pool/4; amounts integer[]; priority integer[]; i integer; extra integer;
begin
  amounts:=array[remaining*50/100,remaining*30/100,remaining*20/100];
  select array_agg(n order by (remaining*(array[50,30,20])[n])%100 desc,n) into priority from generate_series(1,3) n;
  extra:=remaining-amounts[1]-amounts[2]-amounts[3];
  if extra>0 then for i in 1..extra loop amounts[priority[i]]:=amounts[priority[i]]+1; end loop; end if;
  return amounts;
end $$;

-- a is always the higher regular-season seed: tied playoff series advance a.
create or replace function bestball_postseason.winner(lid uuid,a uuid,b uuid,first_week integer,last_week integer) returns uuid
language plpgsql stable set search_path='' as $$
declare n integer; ready boolean; pa double precision; pb double precision;
begin
  if a is null or b is null or a=b then return null; end if;
  select count(*),bool_and(is_final),sum(total_points) filter(where member_id=a),sum(total_points) filter(where member_id=b)
    into n,ready,pa,pb from public.bestball_weekly_scores
    where league_id=lid and week between first_week and last_week and member_id in (a,b);
  if n<>2*(last_week-first_week+1) or not coalesce(ready,false) then return null; end if;
  return case when pa>pb or abs(pa-pb)<0.000001 then a else b end;
end $$;

create or replace function public.refresh_bestball_playoffs(p_league_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare l public.bestball_leagues; p public.bestball_playoffs; teams integer; duration integer; regular_end integer;
  n integer; seeds uuid[]; a uuid; b uuid; q1 uuid; q2 uuid; s1 uuid; s2 uuid; loser1 uuid; loser2 uuid;
  champion uuid; runner uuid; third uuid; fourth uuid; swap_member uuid; places uuid[]; final_ids uuid[];
  awards integer[]; member_row public.bestball_members; place integer; points_sum double precision; weeks_played integer; wins_count integer; losses_count integer;
begin
  select * into l from public.bestball_leagues where id=p_league_id for update;
  if not found then raise exception 'League not found'; end if;
  if coalesce(auth.role(),'')<>'service_role' and (auth.uid() is null or (
     not exists(select 1 from public.bestball_members where league_id=l.id and user_id=auth.uid())
     and l.created_by is distinct from auth.uid())) then raise exception 'League membership required'; end if;
  if l.playoff_version<>1 or l.status not in ('active','completed') then return null; end if;
  select * into p from public.bestball_playoffs where league_id=l.id;
  if p.completed_at is not null then return to_jsonb(p); end if;
  select count(*) into teams from public.bestball_members where league_id=l.id;
  if teams<4 then return null; end if;
  -- Draft-start commitments are charged once for every human, including
  -- offline members; an award never depends on the winner reopening the app.
  insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta)
    select user_id,l.id::text,'bestball_entry',-l.entry_fee from public.bestball_members
    where league_id=l.id and user_id is not null and l.entry_fee>0
    on conflict(user_id,ref_id,kind) do nothing;
  duration:=case when teams>=14 then 3 else 2 end; regular_end:=l.total_weeks-duration;
  if regular_end<l.scoring_start_week then return null; end if;
  if p.league_id is null then
    select count(*) into n from public.bestball_weekly_scores s join public.bestball_members m on m.id=s.member_id and m.league_id=l.id
      where s.league_id=l.id and s.week between l.scoring_start_week and regular_end and s.is_final;
    if n<>teams*(regular_end-l.scoring_start_week+1) then return null; end if;
    select array_agg(id order by wins desc,points desc,slot_index,id) into seeds from (
      select m.id,m.slot_index,
        case when l.scoring_mode='dingers_only' then 0 else count(*) filter(where s.matchup_result='win') end wins,
        coalesce(sum(s.total_points),0) points
      from public.bestball_members m left join public.bestball_weekly_scores s
        on s.member_id=m.id and s.league_id=l.id and s.week between l.scoring_start_week and regular_end
      where m.league_id=l.id group by m.id,m.slot_index
    ) standings;
    insert into public.bestball_playoffs(league_id,seeds,regular_season_winner_id,member_count,regular_end_week,playoff_weeks,prize_pool)
      values(l.id,seeds,seeds[1],teams,regular_end,duration,greatest(0,l.entry_fee)*teams) returning * into p;
  end if;
  seeds:=p.seeds; teams:=p.member_count; regular_end:=p.regular_end_week;
  insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta)
    select user_id,l.id::text,'bestball_season_bonus',p.prize_pool/4 from public.bestball_members
    where id=p.regular_season_winner_id and user_id is not null and p.prize_pool/4>0
    on conflict(user_id,ref_id,kind) do nothing;
  if teams<=6 then
    champion:=coalesce((p.round_winners->>'final')::uuid,bestball_postseason.winner(l.id,seeds[1],seeds[2],regular_end+1,l.total_weeks));
    third:=coalesce((p.round_winners->>'third')::uuid,bestball_postseason.winner(l.id,seeds[3],seeds[4],regular_end+1,l.total_weeks));
    if champion is not null then runner:=case when champion=seeds[1] then seeds[2] else seeds[1] end; end if;
    if third is not null then fourth:=case when third=seeds[3] then seeds[4] else seeds[3] end; end if;
  else
    if teams>=14 then
      q1:=coalesce((p.round_winners->>'quarter-1')::uuid,bestball_postseason.winner(l.id,seeds[4],seeds[5],regular_end+1,regular_end+1));
      q2:=coalesce((p.round_winners->>'quarter-2')::uuid,bestball_postseason.winner(l.id,seeds[3],seeds[6],regular_end+1,regular_end+1));
      a:=seeds[1]; b:=q1;
      s1:=coalesce((p.round_winners->>'semi-1')::uuid,bestball_postseason.winner(l.id,a,b,regular_end+2,regular_end+2));
      if s1 is not null then loser1:=case when s1=a then b else a end; end if;
      a:=seeds[2]; b:=q2;
      s2:=coalesce((p.round_winners->>'semi-2')::uuid,bestball_postseason.winner(l.id,a,b,regular_end+2,regular_end+2));
      if s2 is not null then loser2:=case when s2=a then b else a end; end if;
    else
      a:=seeds[1]; b:=seeds[4];
      s1:=coalesce((p.round_winners->>'semi-1')::uuid,bestball_postseason.winner(l.id,a,b,regular_end+1,regular_end+1));
      if s1 is not null then loser1:=case when s1=a then b else a end; end if;
      a:=seeds[2]; b:=seeds[3];
      s2:=coalesce((p.round_winners->>'semi-2')::uuid,bestball_postseason.winner(l.id,a,b,regular_end+1,regular_end+1));
      if s2 is not null then loser2:=case when s2=a then b else a end; end if;
    end if;
    -- Order each final by seed without changing which semifinal it came from.
    a:=s1; b:=s2;
    if array_position(seeds,a)>array_position(seeds,b) then swap_member:=a; a:=b; b:=swap_member; end if;
    champion:=coalesce((p.round_winners->>'final')::uuid,bestball_postseason.winner(l.id,a,b,l.total_weeks,l.total_weeks));
    if champion is not null then runner:=case when champion=a then b else a end; end if;
    a:=loser1; b:=loser2;
    if array_position(seeds,a)>array_position(seeds,b) then swap_member:=a; a:=b; b:=swap_member; end if;
    third:=coalesce((p.round_winners->>'third')::uuid,bestball_postseason.winner(l.id,a,b,l.total_weeks,l.total_weeks));
    if third is not null then fourth:=case when third=a then b else a end; end if;
  end if;
  update public.bestball_playoffs set round_winners=round_winners || jsonb_strip_nulls(jsonb_build_object(
    'quarter-1',q1,'quarter-2',q2,'semi-1',s1,'semi-2',s2,'final',champion,'third',third))
    where league_id=l.id returning * into p;
  if champion is null or third is null then return to_jsonb(p); end if;
  places:=array[champion,runner,third,fourth];
  select places||coalesce(array_agg(id order by ordinal),'{}'::uuid[]) into final_ids
    from unnest(seeds) with ordinality s(id,ordinal) where not id=any(places);
  update public.bestball_playoffs set final_order=final_ids,completed_at=clock_timestamp() where league_id=l.id returning * into p;
  awards:=bestball_postseason.prizes(p.prize_pool);
  for place in 1..teams loop
    select * into member_row from public.bestball_members where id=final_ids[place];
    select coalesce(sum(total_points),0),count(*),count(*) filter(where week<=regular_end and matchup_result='win'),
      count(*) filter(where week<=regular_end and matchup_result='loss') into points_sum,weeks_played,wins_count,losses_count
      from public.bestball_weekly_scores where league_id=l.id and member_id=member_row.id;
    insert into public.bestball_standings(league_id,member_id,total_points,weeks_scored,rank,wins,losses)
      values(l.id,member_row.id,points_sum,weeks_played,place,wins_count,losses_count)
      on conflict(league_id,member_id) do update set total_points=excluded.total_points,weeks_scored=excluded.weeks_scored,
        rank=excluded.rank,wins=excluded.wins,losses=excluded.losses,updated_at=now();
    if place<=3 and member_row.user_id is not null and awards[place]>0 then
      insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta) values(member_row.user_id,l.id::text,'bestball_payout',awards[place])
        on conflict(user_id,ref_id,kind) do nothing;
    end if;
  end loop;
  update public.bestball_leagues set status='completed' where id=l.id;
  return to_jsonb(p);
end $$;
revoke all on function public.refresh_bestball_playoffs(uuid) from public,anon;
grant execute on function public.refresh_bestball_playoffs(uuid) to authenticated,service_role;

-- Prevent older apps from granting season-table prizes or completing early.
create or replace function bestball_postseason.validate_award() returns trigger
language plpgsql security definer set search_path='' as $$
declare p public.bestball_playoffs; mid uuid; expected integer; pos integer;
begin
  if new.kind not in ('bestball_payout','bestball_season_bonus') then return new; end if;
  if not exists(select 1 from public.bestball_leagues where id::text=new.ref_id and playoff_version=1) then return new; end if;
  select * into p from public.bestball_playoffs where league_id::text=new.ref_id;
  select id into mid from public.bestball_members where league_id=p.league_id and user_id=new.user_id;
  if new.kind='bestball_season_bonus' and mid=p.regular_season_winner_id then expected:=p.prize_pool/4;
  elsif new.kind='bestball_payout' and p.completed_at is not null then
    pos:=array_position(p.final_order,mid);
    if pos between 1 and 3 then expected:=(bestball_postseason.prizes(p.prize_pool))[pos]; end if;
  end if;
  if expected is null or expected<>new.rr_delta then raise exception 'Award requires finalized Best Ball playoff results'; end if;
  return new;
end $$;
drop trigger if exists bb_validate_playoff_award on public.fantasy_rr_ledger;
create trigger bb_validate_playoff_award before insert on public.fantasy_rr_ledger for each row execute function bestball_postseason.validate_award();

create or replace function bestball_postseason.validate_league() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if old.playoff_version=1 then
    if old.status<>'open' and (new.playoff_version<>old.playoff_version or new.entry_fee<>old.entry_fee) then
      raise exception 'Playoff format and RR entry cannot change after the draft starts';
    end if;
    if new.status='completed' and not exists(select 1 from public.bestball_playoffs where league_id=new.id and completed_at is not null) then
      raise exception 'Championship and third-place game must be finalized first';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists bb_validate_playoff_league on public.bestball_leagues;
create trigger bb_validate_playoff_league before update on public.bestball_leagues for each row execute function bestball_postseason.validate_league();

create or replace function bestball_postseason.validate_week() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select 1 from public.bestball_leagues where id=new.league_id and playoff_version=1) then return new; end if;
  if exists(select 1 from public.bestball_playoffs where league_id=new.league_id and completed_at is not null) then
    if tg_op='UPDATE' then return old; else raise exception 'Completed league scores are final'; end if;
  end if;
  if new.is_final and (tg_op='INSERT' or not old.is_final) and (new.week_ends_at is null or new.week_ends_at+interval '1 day'>now()) then
    raise exception 'A live week cannot be finalized';
  end if;
  return new;
end $$;
drop trigger if exists bb_validate_playoff_week on public.bestball_weekly_scores;
create trigger bb_validate_playoff_week before insert or update on public.bestball_weekly_scores for each row execute function bestball_postseason.validate_week();

create or replace function bestball_postseason.final_rank() returns trigger
language plpgsql security definer set search_path='' as $$
declare p public.bestball_playoffs;
begin
  select * into p from public.bestball_playoffs where league_id=new.league_id and completed_at is not null;
  if found then
    new.rank:=array_position(p.final_order,new.member_id);
    select coalesce(sum(total_points),0),count(*),count(*) filter(where week<=p.regular_end_week and matchup_result='win'),
      count(*) filter(where week<=p.regular_end_week and matchup_result='loss')
      into new.total_points,new.weeks_scored,new.wins,new.losses
      from public.bestball_weekly_scores where league_id=new.league_id and member_id=new.member_id;
  end if;
  return new;
end $$;
drop trigger if exists bb_preserve_playoff_final_rank on public.bestball_standings;
create trigger bb_preserve_playoff_final_rank before insert or update on public.bestball_standings for each row execute function bestball_postseason.final_rank();
select pg_notify('pgrst','reload schema');
