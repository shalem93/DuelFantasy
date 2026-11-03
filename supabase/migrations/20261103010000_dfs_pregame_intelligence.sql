-- Shared pregame snapshots and per-game locked bot updates. No results/RR writes.
create extension if not exists pg_net with schema extensions;
create extension if not exists supabase_vault with schema vault;

create schema if not exists dfs_pregame_private;
revoke all on schema dfs_pregame_private from public, anon, authenticated;

create table if not exists public.dfs_pregame_scopes (
  tournament_id text primary key references public.dfs_tournaments(id) on delete cascade,
  sport text not null,
  games jsonb not null check (jsonb_typeof(games) = 'array'),
  players jsonb not null check (jsonb_typeof(players) = 'array'),
  slots jsonb,
  salary_cap integer not null check (salary_cap between 10000 and 100000),
  is_single_game boolean not null,
  signals jsonb not null default '{}',
  revision bigint not null default 0,
  observed_at timestamptz,
  next_refresh_at timestamptz not null default now(),
  lease_until timestamptz,
  last_error text,
  last_start_at timestamptz not null,
  created_at timestamptz not null default now()
);
alter table public.dfs_pregame_scopes enable row level security;
revoke all on public.dfs_pregame_scopes from anon, authenticated;
grant select on public.dfs_pregame_scopes to authenticated;
drop policy if exists dfs_pregame_read on public.dfs_pregame_scopes;
create policy dfs_pregame_read on public.dfs_pregame_scopes for select to authenticated using (true);
grant all on public.dfs_pregame_scopes to service_role;
create index if not exists dfs_pregame_due on public.dfs_pregame_scopes(last_start_at,next_refresh_at);

create or replace function public.register_dfs_pregame_scope(p_scope jsonb)
returns boolean language plpgsql security definer set search_path = public, pg_temp as $$
declare t public.dfs_tournaments; p jsonb; g jsonb; tid text := p_scope->>'tournament_id';
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into t from public.dfs_tournaments where id = tid for update;
  if not found or t.is_settled or t.lock_time <= clock_timestamp() then return false; end if;
  if not exists (select 1 from public.dfs_entries where tournament_id = tid and user_id = auth.uid()) then return false; end if;
  if p_scope->>'sport' <> t.league or jsonb_typeof(p_scope->'players') <> 'array'
    or jsonb_array_length(p_scope->'players') not between 1 and 1500
    or jsonb_typeof(p_scope->'games') <> 'array' or jsonb_array_length(p_scope->'games') not between 1 and 100
    or (p_scope->>'salary_cap')::integer not between 10000 and 100000 then return false; end if;
  if (select count(distinct x->>'id') from jsonb_array_elements(p_scope->'players') x) <> jsonb_array_length(p_scope->'players') then return false; end if;
  for g in select * from jsonb_array_elements(p_scope->'games') loop
    if (g->>'start')::timestamptz < t.lock_time - interval '5 minutes'
      or (g->>'start')::timestamptz > t.lock_time + interval '7 days' then return false; end if;
  end loop;
  for p in select * from jsonb_array_elements(p_scope->'players') loop
    if coalesce((t.player_salaries->>(p->>'id'))::integer,0) <> (p->>'salary')::integer
      or (p->>'salary')::integer <= 0
      or not exists (select 1 from jsonb_array_elements(p_scope->'games') x where x->>'id' = p->>'game_id') then return false; end if;
  end loop;
  insert into public.dfs_pregame_scopes(tournament_id,sport,games,players,slots,salary_cap,is_single_game,last_start_at)
  values(tid,t.league,p_scope->'games',p_scope->'players',p_scope->'slots',(p_scope->>'salary_cap')::integer,(p_scope->>'is_single_game')::boolean,(select max((x->>'start')::timestamptz) from jsonb_array_elements(p_scope->'games') x))
  -- First registration freezes identities and prices. Status/projections live in signals.
  on conflict(tournament_id) do nothing;
  return true;
end $$;
revoke all on function public.register_dfs_pregame_scope(jsonb) from public, anon;
grant execute on function public.register_dfs_pregame_scope(jsonb) to authenticated;

create or replace function public.claim_dfs_pregame_scopes(p_id text default null, p_limit integer default 24)
returns setof public.dfs_pregame_scopes language sql security definer set search_path = public, pg_temp as $$
  with due as (
    select s.tournament_id from public.dfs_pregame_scopes s join public.dfs_tournaments t on t.id=s.tournament_id
    where s.last_start_at > clock_timestamp() and not coalesce(t.is_settled,false) and (p_id is null or s.tournament_id=p_id)
      and s.next_refresh_at <= clock_timestamp() and (s.lease_until is null or s.lease_until < clock_timestamp())
      and exists (select 1 from jsonb_array_elements(s.games) g
        where (g->>'start')::timestamptz > clock_timestamp()
          and (g->>'start')::timestamptz <= clock_timestamp()+interval '6 hours')
    order by s.next_refresh_at limit least(greatest(p_limit,1),48) for update of s skip locked
  ) update public.dfs_pregame_scopes s set lease_until=clock_timestamp()+interval '90 seconds'
    from due where s.tournament_id=due.tournament_id returning s.*;
$$;
revoke all on function public.claim_dfs_pregame_scopes(text,integer) from public, anon, authenticated;
grant execute on function public.claim_dfs_pregame_scopes(text,integer) to service_role;

-- Only the trusted worker can publish facts and edit bots. Every changed old/new
-- player must belong to a game that is STILL open at the database's own clock.
create or replace function public.publish_dfs_pregame_update(p_id text, p_expected jsonb, p_bots jsonb, p_signals jsonb, p_observed_at timestamptz)
returns boolean language plpgsql security definer set search_path = public, pg_temp as $$
declare s public.dfs_pregame_scopes; t public.dfs_tournaments; oldbot jsonb; newbot jsonb;
  pid text; oldpid text; gstart timestamptz; total numeric; sal integer; i integer; j integer; n integer; prices jsonb; starts jsonb;
begin
  select * into s from public.dfs_pregame_scopes where tournament_id=p_id for update;
  if not found or p_observed_at > clock_timestamp() or p_observed_at <= coalesce(s.observed_at,'-infinity') then return false; end if;
  select * into t from public.dfs_tournaments where id=p_id for update;
  if t.is_settled or t.bot_field is distinct from p_expected then return false; end if;
  if jsonb_typeof(p_signals) <> 'object' then return false; end if;
  select jsonb_object_agg(p->>'id',p->'salary'), jsonb_object_agg(p->>'id',g->'start') into prices,starts
    from jsonb_array_elements(s.players) p join jsonb_array_elements(s.games) g on p->>'game_id'=g->>'id';
  -- Facts captured after a game's start are never accepted, even for unchanged bots.
  for pid in select jsonb_object_keys(p_signals) loop
    if s.signals->pid is distinct from p_signals->pid then
      gstart := (starts->>pid)::timestamptz;
      if gstart is null or p_signals->pid->>'observed_at' is null
        or jsonb_typeof(p_signals->pid->'projection') <> 'number'
        or jsonb_typeof(p_signals->pid->'out') <> 'boolean'
        or jsonb_typeof(p_signals->pid->'starter') <> 'boolean'
        or (p_signals->pid->>'projection')::numeric < 0
        or (p_signals->pid->>'observed_at')::timestamptz >= gstart
        or (p_signals->pid->>'observed_at')::timestamptz > clock_timestamp()
        or (p_signals->pid->>'observed_at')::timestamptz < gstart-interval '6 hours' then return false; end if;
    end if;
  end loop;
  if p_bots is distinct from p_expected then
    if jsonb_typeof(p_bots) <> 'array' or jsonb_typeof(p_expected) <> 'array'
      or jsonb_array_length(p_bots) <> jsonb_array_length(p_expected) then return false; end if;
    for i in 0..jsonb_array_length(p_bots)-1 loop
      oldbot := p_expected->i; newbot := p_bots->i;
      if oldbot->>'name' is distinct from newbot->>'name' then return false; end if;
      n := jsonb_array_length(newbot->'player_ids');
      if n <> jsonb_array_length(oldbot->'player_ids') or n not between 4 and 15
        or (select count(distinct x) from jsonb_array_elements_text(newbot->'player_ids') x) <> n then return false; end if;
      total := 0;
      for j in 0..n-1 loop
        pid := newbot->'player_ids'->>j; oldpid := oldbot->'player_ids'->>j;
        sal := (prices->>pid)::integer;
        if sal is null then return false; end if;
        total := total + sal * case when s.is_single_game and j=0 then 1.5 else 1 end;
        if pid is distinct from oldpid then
          foreach pid in array array[pid,oldpid] loop
            gstart := (starts->>pid)::timestamptz;
            if gstart is null or gstart <= clock_timestamp() then return false; end if;
          end loop;
        end if;
      end loop;
      if total > s.salary_cap then return false; end if;
    end loop;
    update public.dfs_tournaments set bot_field=p_bots where id=p_id;
  end if;
  update public.dfs_pregame_scopes set signals=p_signals,observed_at=p_observed_at,
    revision=revision+case when signals is distinct from p_signals or p_bots is distinct from p_expected then 1 else 0 end,
    next_refresh_at=clock_timestamp()+interval '25 seconds',lease_until=null,last_error=null where tournament_id=p_id;
  return true;
end $$;
revoke all on function public.publish_dfs_pregame_update(text,jsonb,jsonb,jsonb,timestamptz) from public,anon,authenticated;
grant execute on function public.publish_dfs_pregame_update(text,jsonb,jsonb,jsonb,timestamptz) to service_role;

-- The cron credential is generated inside Vault, never committed or sent to clients.
do $$ begin
  if not exists (select 1 from vault.secrets where name='dfs_pregame_job_token') then
    perform vault.create_secret(gen_random_uuid()::text || gen_random_uuid()::text,'dfs_pregame_job_token');
  end if;
end $$;
create or replace function public.authorize_dfs_pregame_job(p_token text) returns boolean
language sql security definer set search_path=public,pg_temp as $$
  select exists(select 1 from vault.decrypted_secrets where name='dfs_pregame_job_token' and decrypted_secret=p_token);
$$;
revoke all on function public.authorize_dfs_pregame_job(text) from public,anon,authenticated;
grant execute on function public.authorize_dfs_pregame_job(text) to service_role;

create table if not exists dfs_pregame_private.config (singleton boolean primary key default true check(singleton), function_url text not null);
insert into dfs_pregame_private.config(singleton,function_url) values(true,'https://myhyzjfsyfvwmzknjdof.supabase.co/functions/v1/dfs-pregame-intelligence') on conflict(singleton) do nothing;
create or replace function dfs_pregame_private.tick() returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare endpoint text; token text; tid text;
begin
  select function_url into endpoint from dfs_pregame_private.config where singleton;
  select decrypted_secret into token from vault.decrypted_secrets where name='dfs_pregame_job_token';
  if endpoint is not null and token is not null then
    -- One contest per Edge invocation keeps large fields within CPU limits;
    -- independent contests refresh together rather than waiting behind a queue.
    for tid in select s.tournament_id from public.dfs_pregame_scopes s
      join public.dfs_tournaments t on t.id=s.tournament_id
      where s.last_start_at>clock_timestamp() and not coalesce(t.is_settled,false)
        and s.next_refresh_at<=clock_timestamp() and (s.lease_until is null or s.lease_until<clock_timestamp())
        and exists(select 1 from jsonb_array_elements(s.games) g where (g->>'start')::timestamptz>clock_timestamp()
          and (g->>'start')::timestamptz<=clock_timestamp()+interval '6 hours')
      order by s.next_refresh_at limit 32 loop
      perform net.http_post(url:=endpoint,headers:=jsonb_build_object('Content-Type','application/json','x-dfs-job-token',token),
        body:=jsonb_build_object('tournament_id',tid),timeout_milliseconds:=60000);
    end loop;
  end if;
end $$;
revoke all on function dfs_pregame_private.tick() from public,anon,authenticated;
select cron.schedule('dfs-pregame-intelligence','30 seconds','select dfs_pregame_private.tick()');
