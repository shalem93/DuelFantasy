-- A durable draft clock. Only rooms explicitly prepared by a member use it;
-- existing clients/leagues continue to work until a room is prepared.
create schema if not exists bestball_draft;
revoke all on schema bestball_draft from public, anon, authenticated;

alter table public.bestball_leagues add column if not exists draft_automation_enabled boolean not null default false;
alter table public.bestball_leagues add column if not exists draft_pick_deadline timestamptz;
alter table public.bestball_members add column if not exists auto_pick boolean not null default false;

create table if not exists bestball_draft.bestball_draft_rooms (
  league_id uuid primary key references public.bestball_leagues(id) on delete cascade,
  players jsonb not null,
  slot_count integer not null check (slot_count between 1 and 40)
);
create table if not exists bestball_draft.bestball_draft_queues (
  member_id uuid primary key references public.bestball_members(id) on delete cascade,
  player_ids text[] not null default '{}'
);
create index if not exists bb_draft_due on public.bestball_leagues(draft_pick_deadline)
  where status = 'drafting' and draft_automation_enabled;
create index if not exists bb_draft_player on public.bestball_picks(league_id, player_id);

-- Augmenting-path matching preserves positional flexibility (e.g. PF/C).
create or replace function bestball_draft.bb_assign_slot(p_player text, p_pool jsonb, p_owners text[], p_seen integer[] default '{}')
returns text[] language plpgsql immutable set search_path = '' as $$
declare s integer; moved text[];
begin
  for s in select value::integer + 1 from jsonb_array_elements_text(coalesce(p_pool->p_player->'slots', '[]')) loop
    if s < 1 or s > cardinality(p_owners) or s = any(p_seen) then continue; end if;
    if p_owners[s] is null then p_owners[s] := p_player; return p_owners; end if;
    moved := bestball_draft.bb_assign_slot(p_owners[s], p_pool, p_owners, array_append(p_seen, s));
    if moved is not null then moved[s] := p_player; return moved; end if;
  end loop;
  return null;
end $$;

create or replace function bestball_draft.bb_filled_slots(p_players text[], p_pool jsonb, p_slot_count integer)
returns integer language plpgsql immutable set search_path = '' as $$
declare owners text[] := array_fill(null::text, array[p_slot_count]); moved text[]; player text;
begin
  foreach player in array p_players loop
    moved := bestball_draft.bb_assign_slot(player, p_pool, owners);
    if moved is not null then owners := moved; end if;
  end loop;
  return cardinality(array_remove(owners, null));
end $$;

-- Prepare the board before opening the room. No player fetching occurs on the
-- pick clock, and the pool/queue remains available while every phone is closed.
create or replace function public.prepare_bestball_draft(p_league_id uuid, p_players jsonb, p_slot_count integer, p_order text[])
returns void language plpgsql security definer set search_path = '' as $$
declare l public.bestball_leagues; total integer; first_member public.bestball_members; opens timestamptz; last_pick timestamptz;
begin
  select * into l from public.bestball_leagues where id = p_league_id for update;
  if l.id is null or auth.uid() is null or not exists(select 1 from public.bestball_members where league_id=l.id and user_id=auth.uid()) then
    raise exception 'Join this league before entering its draft';
  end if;
  if l.status not in ('open','drafting') then raise exception 'This draft is finished'; end if;
  if l.draft_automation_enabled then return; end if;
  if l.status='open' and l.created_by is distinct from auth.uid() and (l.draft_start_time is null or l.draft_start_time > clock_timestamp()) then
    raise exception 'Only the host can start this draft';
  end if;
  select count(*) into total from public.bestball_members where league_id=l.id;
  if total < 2 or p_slot_count not between 1 and least(40,l.roster_size) or jsonb_typeof(p_players) <> 'object'
     or (select count(*) from jsonb_each(p_players)) < total*l.roster_size then raise exception 'The draft player pool is not ready'; end if;
  if exists(select 1 from jsonb_each(p_players) p where jsonb_typeof(p.value->'slots') <> 'array'
      or not (p.value ?& array['name','team','position','rank','risk','slots'])) then raise exception 'Invalid draft player'; end if;
  if exists(select 1 from jsonb_each(p_players) p where coalesce(p.value->>'rank','') !~ '^[0-9]{1,6}$'
      or coalesce(p.value->>'risk','') !~ '^[0-5]$'
      or jsonb_array_length(p.value->'slots')=0
      or exists(select 1 from jsonb_array_elements_text(p.value->'slots') s where s !~ '^[0-9]{1,2}$')) then
    raise exception 'Invalid draft ranking or positions';
  end if;
  if exists(select 1 from jsonb_each(p_players) p, jsonb_array_elements_text(p.value->'slots') s where s::integer>=p_slot_count) then
    raise exception 'Invalid draft slot';
  end if;
  if l.status='drafting' then p_order := l.draft_order; end if;
  if cardinality(p_order) <> total or (select count(distinct x) from unnest(p_order) x) <> total
     or exists(select 1 from unnest(p_order) x where not exists(select 1 from public.bestball_members m where m.id::text=x and m.league_id=l.id)) then
    raise exception 'Draft order does not match the room';
  end if;
  insert into bestball_draft.bestball_draft_rooms values(l.id,p_players,p_slot_count);
  select max(picked_at) into last_pick from public.bestball_picks where league_id=l.id;
  opens := case when l.status='open' then clock_timestamp()+interval '10 seconds' else coalesce(l.draft_start_time,last_pick,clock_timestamp()) end;
  select * into first_member from public.bestball_members where id::text=p_order[1];
  update public.bestball_leagues set draft_automation_enabled=true, pick_timer_seconds=30, status='drafting',
    draft_order=p_order, draft_start_time=opens, current_pick_number=(select count(*)+1 from public.bestball_picks where league_id=l.id),
    draft_pick_deadline=greatest(opens,coalesce(last_pick,opens)) +
      case when last_pick is null and first_member.is_bot then interval '2 seconds' else interval '30 seconds' end
    where id=l.id;
end $$;

-- Every insert, including older app versions, serializes on the room. This
-- prevents duplicate players, double taps, and stale clients advancing a turn.
create or replace function bestball_draft.bb_validate_pick()
returns trigger language plpgsql security definer set search_path = '' as $$
declare l public.bestball_leagues; n integer; team_count integer; slot integer; member public.bestball_members;
        room bestball_draft.bestball_draft_rooms; roster text[]; filled integer;
begin
  select * into l from public.bestball_leagues where id=new.league_id for update;
  if not l.draft_automation_enabled then return new; end if;
  if l.status <> 'drafting' or clock_timestamp() < l.draft_start_time then raise exception 'Draft is not open'; end if;
  select count(*)+1 into n from public.bestball_picks where league_id=l.id;
  team_count := cardinality(l.draft_order);
  slot := (n-1)%team_count;
  if ((n-1)/team_count)%2=1 then slot := team_count-1-slot; end if;
  if new.pick_number <> n or new.member_id::text <> l.draft_order[slot+1] then raise exception 'The draft has moved to the next pick'; end if;
  select * into member from public.bestball_members where id=new.member_id;
  if auth.uid() is not null then
    if member.user_id is distinct from auth.uid() or member.is_bot then raise exception 'Not your turn'; end if;
    if clock_timestamp() >= l.draft_pick_deadline then raise exception 'Your pick clock expired'; end if;
  end if;
  if exists(select 1 from public.bestball_picks where league_id=l.id and player_id=new.player_id) then raise exception 'Player already drafted'; end if;
  select * into room from bestball_draft.bestball_draft_rooms where league_id=l.id;
  if not (room.players ? new.player_id) then raise exception 'Player is not on this draft board'; end if;
  select coalesce(array_agg(player_id),'{}') into roster from public.bestball_picks where league_id=l.id and member_id=new.member_id;
  filled := bestball_draft.bb_filled_slots(array_append(roster,new.player_id),room.players,room.slot_count);
  if room.slot_count-filled > l.roster_size-cardinality(roster)-1 then raise exception 'Fill your remaining starting positions'; end if;
  new.round := (n-1)/team_count+1;
  new.player_name := room.players->new.player_id->>'name';
  new.player_team := room.players->new.player_id->>'team';
  new.player_position := room.players->new.player_id->>'position';
  new.picked_at := clock_timestamp();
  return new;
end $$;

drop trigger if exists bb_validate_draft_pick on public.bestball_picks;
create trigger bb_validate_draft_pick before insert on public.bestball_picks for each row execute function bestball_draft.bb_validate_pick();

create or replace function bestball_draft.bb_after_pick()
returns trigger language plpgsql security definer set search_path = '' as $$
declare l public.bestball_leagues; n integer; teams integer; slot integer; next_member public.bestball_members;
begin
  select * into l from public.bestball_leagues where id=new.league_id;
  if not l.draft_automation_enabled then return new; end if;
  n := new.pick_number+1; teams := cardinality(l.draft_order);
  if n > teams*l.roster_size then
    update public.bestball_leagues set current_pick_number=n,status='active',draft_pick_deadline=null where id=l.id;
    return new;
  end if;
  slot := (n-1)%teams;
  if ((n-1)/teams)%2=1 then slot := teams-1-slot; end if;
  select * into next_member from public.bestball_members where id::text=l.draft_order[slot+1];
  update public.bestball_leagues set current_pick_number=n,
    draft_pick_deadline=new.picked_at + case when next_member.is_bot or next_member.auto_pick then interval '2 seconds' else interval '30 seconds' end
    where id=l.id;
  return new;
end $$;
drop trigger if exists bb_advance_after_pick on public.bestball_picks;
create trigger bb_advance_after_pick after insert on public.bestball_picks for each row execute function bestball_draft.bb_after_pick();

create or replace function public.set_bestball_draft_preferences(p_league_id uuid, p_auto_pick boolean default null, p_queue text[] default '{}')
returns void language plpgsql security definer set search_path = '' as $$
declare l public.bestball_leagues; m public.bestball_members; n integer; slot integer; teams integer;
begin
  select * into l from public.bestball_leagues where id=p_league_id for update;
  select * into m from public.bestball_members where league_id=l.id and user_id=auth.uid();
  if m.id is null or auth.uid() is null then raise exception 'Not a member of this draft'; end if;
  if cardinality(p_queue)>100 then raise exception 'Queue is limited to 100 players'; end if;
  insert into bestball_draft.bestball_draft_queues values(m.id,coalesce(p_queue,'{}')) on conflict(member_id) do update set player_ids=excluded.player_ids;
  update public.bestball_members set auto_pick=coalesce(p_auto_pick,m.auto_pick) where id=m.id;
  if l.status='drafting' and l.draft_automation_enabled then
    select count(*)+1 into n from public.bestball_picks where league_id=l.id;
    teams:=cardinality(l.draft_order); slot:=(n-1)%teams;
    if ((n-1)/teams)%2=1 then slot:=teams-1-slot; end if;
    if l.draft_order[slot+1]=m.id::text and p_auto_pick is not null and p_auto_pick is distinct from m.auto_pick then
      update public.bestball_leagues set draft_pick_deadline=case when p_auto_pick then greatest(clock_timestamp(),draft_start_time)+interval '2 seconds'
          else greatest(draft_start_time,coalesce((select max(picked_at) from public.bestball_picks where league_id=l.id),draft_start_time))+interval '30 seconds' end where id=l.id;
    end if;
  end if;
end $$;

create or replace function bestball_draft.bb_advance_due_drafts()
returns integer language plpgsql security definer set search_path = '' as $$
declare l public.bestball_leagues; room bestball_draft.bestball_draft_rooms; m public.bestball_members;
        n integer; teams integer; slot integer; roster text[]; taken text[]; queue text[];
        candidate record; chosen text; advanced integer:=0;
begin
  for l in select * from public.bestball_leagues where status='drafting' and draft_automation_enabled
      and draft_pick_deadline <= clock_timestamp() order by draft_pick_deadline limit 50 for update skip locked loop
    begin
      select * into room from bestball_draft.bestball_draft_rooms where league_id=l.id;
      if room.league_id is null then continue; end if;
      select count(*)+1,coalesce(array_agg(player_id),'{}') into n,taken from public.bestball_picks where league_id=l.id;
      teams:=cardinality(l.draft_order);
      if n > teams*l.roster_size then
        update public.bestball_leagues set status='active',draft_pick_deadline=null where id=l.id;
        continue;
      end if;
      slot:=(n-1)%teams;
      if ((n-1)/teams)%2=1 then slot:=teams-1-slot; end if;
      select * into m from public.bestball_members where id::text=l.draft_order[slot+1];
      select coalesce(array_agg(player_id),'{}') into roster from public.bestball_picks where league_id=l.id and member_id=m.id;
      select player_ids into queue from bestball_draft.bestball_draft_queues where member_id=m.id;
      chosen:=null;
      for candidate in select key,value from jsonb_each(room.players) where not(key=any(taken))
        order by coalesce((value->>'risk')::integer,0), coalesce(array_position(queue,key),2147483647),
          case when (select count(*) from unnest(roster) id where room.players->id->>'group'=value->>'group') >= coalesce((value->>'group_limit')::integer,100) then 1 else 0 end,
          (value->>'rank')::integer,key loop
        if room.slot_count-bestball_draft.bb_filled_slots(array_append(roster,candidate.key),room.players,room.slot_count)
            <= l.roster_size-cardinality(roster)-1 then chosen:=candidate.key; exit; end if;
      end loop;
      if chosen is null then continue; end if;
      update public.bestball_members set auto_pick=true where id=m.id and not is_bot;
      insert into public.bestball_picks(league_id,member_id,pick_number,round,player_id,player_name,player_team,player_position)
        values(l.id,m.id,n,(n-1)/teams+1,chosen,'','','');
      advanced:=advanced+1;
    exception when others then
      -- One damaged legacy room cannot stop every other live draft.
      raise warning 'Best ball draft % could not advance: %',l.id,sqlerrm;
    end;
  end loop;
  return advanced;
end $$;

revoke all on all tables in schema bestball_draft from public,anon,authenticated;
revoke all on all functions in schema bestball_draft from public,anon,authenticated;
revoke all on function public.prepare_bestball_draft(uuid,jsonb,integer,text[]) from public,anon;
revoke all on function public.set_bestball_draft_preferences(uuid,boolean,text[]) from public,anon;
grant execute on function public.prepare_bestball_draft(uuid,jsonb,integer,text[]) to authenticated;
grant execute on function public.set_bestball_draft_preferences(uuid,boolean,text[]) to authenticated;

create extension if not exists pg_cron;
select cron.schedule('bestball-draft-clock','1 second','select bestball_draft.bb_advance_due_drafts()');
select pg_notify('pgrst','reload schema');
