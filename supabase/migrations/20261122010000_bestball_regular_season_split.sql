-- Split the existing 25% regular-season share; the 75% playoff pool is unchanged.
-- Completed archives retain their original award policy. Active brackets adopt
-- the split, including an append-only correction if the old 25% was paid already.
alter table public.bestball_playoffs add column if not exists regular_points_winner_id uuid references public.bestball_members(id);
alter table public.bestball_playoffs add column if not exists regular_award_version integer not null default 1;
alter table public.bestball_playoffs alter column regular_award_version set default 2;

create or replace function bestball_postseason.regular_prizes(pool integer) returns integer[]
language sql immutable set search_path='' as $$
  select array[(greatest(pool,0)/4+1)/2,(greatest(pool,0)/4)/2];
$$;

-- Freeze the points leader through the same regular-season cutoff as the seeds.
-- Ties use the higher already-frozen seed. Never include a playoff week's points.
update public.bestball_playoffs p set regular_award_version=2,
  regular_points_winner_id=(
    select m.id from public.bestball_members m
      left join public.bestball_weekly_scores s on s.member_id=m.id and s.league_id=p.league_id
        and s.week between l.scoring_start_week and p.regular_end_week
    where m.league_id=p.league_id group by m.id
    order by coalesce(sum(s.total_points),0) desc,array_position(p.seeds,m.id) limit 1)
from public.bestball_leagues l where l.id=p.league_id and l.status='active'
  and p.completed_at is null and p.regular_award_version=1;

create or replace function bestball_postseason.validate_award() returns trigger
language plpgsql security definer set search_path='' as $$
declare p public.bestball_playoffs; mid uuid; expected integer; pos integer; prior integer;
begin
  if new.kind not in ('bestball_payout','bestball_season_bonus','bestball_points_bonus','bestball_season_split_adjustment') then return new; end if;
  if not exists(select 1 from public.bestball_leagues where id::text=new.ref_id and playoff_version=1) then
    if new.kind in ('bestball_points_bonus','bestball_season_split_adjustment') then raise exception 'Award requires a Best Ball playoff league'; end if;
    return new;
  end if;
  select * into p from public.bestball_playoffs where league_id::text=new.ref_id;
  select id into mid from public.bestball_members where league_id=p.league_id and user_id=new.user_id;
  if new.kind='bestball_season_bonus' and mid=p.regular_season_winner_id then
    expected:=case when p.regular_award_version>=2 then (bestball_postseason.regular_prizes(p.prize_pool))[1] else p.prize_pool/4 end;
  elsif new.kind='bestball_points_bonus' and p.regular_award_version>=2 and mid=p.regular_points_winner_id then
    expected:=(bestball_postseason.regular_prizes(p.prize_pool))[2];
  elsif new.kind='bestball_season_split_adjustment' and p.regular_award_version>=2 and mid=p.regular_season_winner_id then
    select rr_delta into prior from public.fantasy_rr_ledger
      where user_id=new.user_id and ref_id=new.ref_id and kind='bestball_season_bonus';
    if prior=p.prize_pool/4 and prior>(bestball_postseason.regular_prizes(p.prize_pool))[1] then
      expected:=(bestball_postseason.regular_prizes(p.prize_pool))[1]-prior;
    end if;
  elsif new.kind='bestball_payout' and p.completed_at is not null then
    pos:=array_position(p.final_order,mid);
    if pos between 1 and 3 then expected:=(bestball_postseason.prizes(p.prize_pool))[pos]; end if;
  end if;
  if expected is null or expected<>new.rr_delta then raise exception 'Award requires finalized Best Ball playoff results'; end if;
  return new;
end $$;

create or replace function bestball_postseason.award_regular_season(lid uuid) returns void
language plpgsql set search_path='' as $$
declare p public.bestball_playoffs; awards integer[]; winner_user uuid; points_user uuid; prior integer;
begin
  select * into p from public.bestball_playoffs where league_id=lid for update;
  if not found then return; end if;
  awards:=case when p.regular_award_version>=2 then bestball_postseason.regular_prizes(p.prize_pool) else array[p.prize_pool/4,0] end;
  select user_id into winner_user from public.bestball_members where id=p.regular_season_winner_id and league_id=lid;
  select user_id into points_user from public.bestball_members where id=p.regular_points_winner_id and league_id=lid;
  if winner_user is not null and awards[1]>0 then
    insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta)
      values(winner_user,lid::text,'bestball_season_bonus',awards[1]) on conflict(user_id,ref_id,kind) do nothing;
    select rr_delta into prior from public.fantasy_rr_ledger
      where user_id=winner_user and ref_id=lid::text and kind='bestball_season_bonus';
    if p.regular_award_version>=2 and prior=p.prize_pool/4 and prior>awards[1] then
      insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta)
        values(winner_user,lid::text,'bestball_season_split_adjustment',awards[1]-prior) on conflict(user_id,ref_id,kind) do nothing;
    end if;
  end if;
  if points_user is not null and awards[2]>0 then
    insert into public.fantasy_rr_ledger(user_id,ref_id,kind,rr_delta)
      values(points_user,lid::text,'bestball_points_bonus',awards[2]) on conflict(user_id,ref_id,kind) do nothing;
  end if;
end $$;
revoke all on function bestball_postseason.award_regular_season(uuid) from public,anon,authenticated;

create or replace function public.refresh_bestball_playoffs(p_league_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare l public.bestball_leagues; p public.bestball_playoffs; teams integer; duration integer; regular_end integer;
  n integer; seeds uuid[]; points_winner uuid; a uuid; b uuid; q1 uuid; q2 uuid; s1 uuid; s2 uuid; loser1 uuid; loser2 uuid;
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
    select m.id into points_winner from public.bestball_members m
      left join public.bestball_weekly_scores s on s.member_id=m.id and s.league_id=l.id
        and s.week between l.scoring_start_week and regular_end
      where m.league_id=l.id group by m.id
      order by coalesce(sum(s.total_points),0) desc,array_position(seeds,m.id) limit 1;
    insert into public.bestball_playoffs(league_id,seeds,regular_season_winner_id,regular_points_winner_id,
        regular_award_version,member_count,regular_end_week,playoff_weeks,prize_pool)
      values(l.id,seeds,seeds[1],points_winner,2,teams,regular_end,duration,greatest(0,l.entry_fee)*teams) returning * into p;
  end if;
  seeds:=p.seeds; teams:=p.member_count; regular_end:=p.regular_end_week;
  perform bestball_postseason.award_regular_season(l.id);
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

-- Apply the split once to already-seeded active leagues. Original ledger rows
-- remain intact; the unique adjustment/points rows make retries idempotent.
do $$
declare row record;
begin
  for row in select p.league_id from public.bestball_playoffs p join public.bestball_leagues l on l.id=p.league_id
    where l.status='active' and p.completed_at is null and p.regular_award_version=2
  loop perform bestball_postseason.award_regular_season(row.league_id); end loop;
end $$;
select pg_notify('pgrst','reload schema');
