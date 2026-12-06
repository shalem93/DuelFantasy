-- Run in Supabase SQL Editor

create extension if not exists pgcrypto;

create table if not exists public.profiles (
    id uuid primary key references auth.users(id) on delete cascade,
    username text not null default 'Player',
    rr_score integer not null default 3000,
    created_at timestamptz not null default now()
);

create table if not exists public.dfs_tournaments (
    id text primary key,
    title text not null,
    league text not null,
    lock_time timestamptz not null,
    created_at timestamptz not null default now()
);

-- Captain/showdown flag, persisted at draft time so settlement grades the slate
-- with the SAME format it was played as (MVP 1.5x) instead of re-deriving it.
alter table public.dfs_tournaments add column if not exists is_single_game boolean;

create table if not exists public.dfs_entries (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.dfs_tournaments(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    lineup_player_ids text[] not null,
    submitted_at timestamptz not null default now(),
    unique (tournament_id, user_id)
);

-- Friendships (bidirectional: accepted means both are friends)
create table if not exists public.friendships (
    id uuid primary key default gen_random_uuid(),
    requester_id uuid not null references auth.users(id) on delete cascade,
    addressee_id uuid not null references auth.users(id) on delete cascade,
    status text not null default 'pending' check (status in ('pending', 'accepted')),
    created_at timestamptz not null default now(),
    unique (requester_id, addressee_id)
);

-- Add wins/losses columns to profiles (idempotent)
alter table public.profiles add column if not exists wins integer not null default 0;
alter table public.profiles add column if not exists losses integer not null default 0;

-- Pick'em picks (server-side persistence for cross-device / reinstall survival)
create table if not exists public.pickem_picks (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    match_id text not null,
    picked_team text not null,
    match_name text not null,
    gain_rr integer not null,
    loss_rr integer not null,
    result text check (result in ('win', 'loss', 'expired')),
    rr_delta integer,
    settled_at timestamptz,
    created_at timestamptz not null default now(),
    unique (user_id, match_id)
);

grant usage on schema public to anon, authenticated, service_role;
grant select, insert, update, delete on table public.profiles to authenticated, service_role;
grant select on table public.profiles to anon;
grant select, insert, update, delete on table public.dfs_tournaments to authenticated, service_role;
grant select on table public.dfs_tournaments to anon;
grant select, insert, update, delete on table public.dfs_entries to authenticated, service_role;
grant select on table public.dfs_entries to anon;

grant select, insert, update, delete on table public.friendships to authenticated, service_role;
grant select on table public.friendships to anon;

grant select, insert, update, delete on table public.pickem_picks to authenticated, service_role;

alter table public.profiles enable row level security;
alter table public.dfs_tournaments enable row level security;
alter table public.dfs_entries enable row level security;
alter table public.friendships enable row level security;
alter table public.pickem_picks enable row level security;

drop policy if exists "profiles_select_all" on public.profiles;
create policy "profiles_select_all" on public.profiles
for select using (true);

drop policy if exists "profiles_insert_self" on public.profiles;
create policy "profiles_insert_self" on public.profiles
for insert with check (auth.uid() = id);

drop policy if exists "profiles_update_self" on public.profiles;
create policy "profiles_update_self" on public.profiles
for update using (auth.uid() = id);

drop policy if exists "tournaments_select_all" on public.dfs_tournaments;
create policy "tournaments_select_all" on public.dfs_tournaments
for select using (true);

drop policy if exists "tournaments_insert_auth" on public.dfs_tournaments;
create policy "tournaments_insert_auth" on public.dfs_tournaments
for insert with check (auth.uid() is not null);

drop policy if exists "tournaments_update_auth" on public.dfs_tournaments;
create policy "tournaments_update_auth" on public.dfs_tournaments
for update using (auth.uid() is not null);

drop policy if exists "entries_select_all" on public.dfs_entries;
create policy "entries_select_all" on public.dfs_entries
for select using (true);

drop policy if exists "entries_insert_self" on public.dfs_entries;
create policy "entries_insert_self" on public.dfs_entries
for insert with check (auth.uid() = user_id);

drop policy if exists "entries_update_self" on public.dfs_entries;
create policy "entries_update_self" on public.dfs_entries
for update using (auth.uid() = user_id);

drop policy if exists "entries_delete_self" on public.dfs_entries;
create policy "entries_delete_self" on public.dfs_entries
for delete using (auth.uid() = user_id);

-- Friendships policies
drop policy if exists "friendships_select_own" on public.friendships;
create policy "friendships_select_own" on public.friendships
for select using (auth.uid() = requester_id or auth.uid() = addressee_id);

drop policy if exists "friendships_insert_self" on public.friendships;
create policy "friendships_insert_self" on public.friendships
for insert with check (auth.uid() = requester_id);

drop policy if exists "friendships_update_addressee" on public.friendships;
create policy "friendships_update_addressee" on public.friendships
for update using (auth.uid() = addressee_id);

drop policy if exists "friendships_delete_own" on public.friendships;
create policy "friendships_delete_own" on public.friendships
for delete using (auth.uid() = requester_id or auth.uid() = addressee_id);

-- Pick'em picks policies
-- Allow any authenticated user to read all picks (needed for global settlement + viewing friend profiles)
drop policy if exists "picks_select_own" on public.pickem_picks;
drop policy if exists "picks_select_all_auth" on public.pickem_picks;
create policy "picks_select_all_auth" on public.pickem_picks
for select using (auth.uid() is not null);

drop policy if exists "picks_insert_self" on public.pickem_picks;
create policy "picks_insert_self" on public.pickem_picks
for insert with check (auth.uid() = user_id);

drop policy if exists "picks_update_self" on public.pickem_picks;
create policy "picks_update_self" on public.pickem_picks
for update using (auth.uid() = user_id);

-- Allow any authenticated user to settle unsettled picks (for global grading)
drop policy if exists "picks_settle_any_unsettled" on public.pickem_picks;
create policy "picks_settle_any_unsettled" on public.pickem_picks
for update
using (auth.uid() is not null and result is null)
with check (true);

drop policy if exists "picks_delete_self" on public.pickem_picks;
create policy "picks_delete_self" on public.pickem_picks
for delete using (
    auth.uid() = user_id
    or (auth.uid() is not null and result is null and created_at < now() - interval '7 days')
);

-- ============================================================
-- BEST BALL FANTASY
-- ============================================================

create table if not exists public.bestball_leagues (
    id uuid primary key default gen_random_uuid(),
    title text not null,
    sport text not null check (sport in ('NBA', 'MLB', 'NFL')),
    season text not null,
    status text not null default 'open' check (status in ('open', 'drafting', 'active', 'completed')),
    draft_start_time timestamptz,
    draft_order text[] not null default '{}',
    current_pick_number integer not null default 0,
    pick_timer_seconds integer not null default 30,
    roster_size integer not null default 12,
    scoring_slots integer not null default 8,
    current_week integer not null default 1,
    total_weeks integer not null default 20,
    created_at timestamptz not null default now(),
    schedule jsonb not null default '[]',
    week_structure text not null default 'mon_sun',
    scoring_mode text not null default 'normal' check (scoring_mode in ('normal', 'dingersOnly')),
    pitcher_slots integer not null default 2,
    batter_slots integer not null default 6,
    is_private boolean not null default false,
    created_by uuid references auth.users(id) on delete set null,
    max_members integer not null default 12,
    invite_code text
);

create table if not exists public.bestball_members (
    id uuid primary key default gen_random_uuid(),
    league_id uuid not null references public.bestball_leagues(id) on delete cascade,
    user_id uuid references auth.users(id) on delete set null,
    slot_index integer not null,
    display_name text not null,
    is_bot boolean not null default false,
    joined_at timestamptz not null default now(),
    unique (league_id, slot_index)
);

create table if not exists public.bestball_picks (
    id uuid primary key default gen_random_uuid(),
    league_id uuid not null references public.bestball_leagues(id) on delete cascade,
    member_id uuid not null references public.bestball_members(id) on delete cascade,
    pick_number integer not null,
    round integer not null,
    player_id text not null,
    player_name text not null,
    player_team text not null,
    player_position text not null,
    picked_at timestamptz not null default now(),
    unique (league_id, pick_number)
);

create table if not exists public.bestball_weekly_scores (
    id uuid primary key default gen_random_uuid(),
    league_id uuid not null references public.bestball_leagues(id) on delete cascade,
    member_id uuid not null references public.bestball_members(id) on delete cascade,
    week integer not null,
    total_points double precision not null default 0,
    scoring_player_ids text[] not null default '{}',
    player_points jsonb not null default '{}',
    computed_at timestamptz not null default now(),
    unique (league_id, member_id, week)
);

create table if not exists public.bestball_standings (
    id uuid primary key default gen_random_uuid(),
    league_id uuid not null references public.bestball_leagues(id) on delete cascade,
    member_id uuid not null references public.bestball_members(id) on delete cascade,
    total_points double precision not null default 0,
    weeks_scored integer not null default 0,
    rank integer not null default 0,
    updated_at timestamptz not null default now(),
    unique (league_id, member_id)
);

-- Grants
grant select, insert, update, delete on table public.bestball_leagues to authenticated, service_role;
grant select on table public.bestball_leagues to anon;
grant select, insert, update, delete on table public.bestball_members to authenticated, service_role;
grant select on table public.bestball_members to anon;
grant select, insert, update, delete on table public.bestball_picks to authenticated, service_role;
grant select on table public.bestball_picks to anon;
grant select, insert, update, delete on table public.bestball_weekly_scores to authenticated, service_role;
grant select on table public.bestball_weekly_scores to anon;
grant select, insert, update, delete on table public.bestball_standings to authenticated, service_role;
grant select on table public.bestball_standings to anon;

-- RLS
alter table public.bestball_leagues enable row level security;
alter table public.bestball_members enable row level security;
alter table public.bestball_picks enable row level security;
alter table public.bestball_weekly_scores enable row level security;
alter table public.bestball_standings enable row level security;

-- Leagues: readable by all, writable by authenticated
drop policy if exists "bb_leagues_select_all" on public.bestball_leagues;
create policy "bb_leagues_select_all" on public.bestball_leagues
for select using (true);

drop policy if exists "bb_leagues_insert_auth" on public.bestball_leagues;
create policy "bb_leagues_insert_auth" on public.bestball_leagues
for insert with check (auth.uid() is not null);

drop policy if exists "bb_leagues_update_auth" on public.bestball_leagues;
create policy "bb_leagues_update_auth" on public.bestball_leagues
for update using (auth.uid() is not null);

-- Only the league's creator can delete it. Without this policy Postgres
-- silently rejects every DELETE (PostgREST still returns 204) so the
-- client thinks the delete worked while the row persists.
drop policy if exists "bb_leagues_delete_creator" on public.bestball_leagues;
create policy "bb_leagues_delete_creator" on public.bestball_leagues
for delete using (auth.uid() = created_by);

-- NFL starting-lineup configuration. Commissioner picks how many of
-- each position score each week. Defaults match the prior hardcoded
-- lineup (QB×1, RB×2, WR×2, TE×1, FLEX×2 — total 8 starters).
alter table public.bestball_leagues
    add column if not exists nfl_qb_starters integer default 1,
    add column if not exists nfl_rb_starters integer default 2,
    add column if not exists nfl_wr_starters integer default 2,
    add column if not exists nfl_te_starters integer default 1,
    add column if not exists nfl_flex_starters integer default 2,
    add column if not exists nfl_sflex_starters integer default 0;

-- Members: readable by all, users manage own membership
drop policy if exists "bb_members_select_all" on public.bestball_members;
create policy "bb_members_select_all" on public.bestball_members
for select using (true);

drop policy if exists "bb_members_insert_auth" on public.bestball_members;
create policy "bb_members_insert_auth" on public.bestball_members
for insert with check (auth.uid() is not null);

drop policy if exists "bb_members_update_auth" on public.bestball_members;
create policy "bb_members_update_auth" on public.bestball_members
for update using (auth.uid() is not null);

drop policy if exists "bb_members_delete_own" on public.bestball_members;
create policy "bb_members_delete_own" on public.bestball_members
for delete using (auth.uid() = user_id);

-- League creator can delete ANY member row (including bot rows which
-- have a null user_id and so don't match the "delete_own" policy).
-- Needed both for the standalone delete-league flow's pre-cascade
-- cleanup and for kicking bots out of an open league.
drop policy if exists "bb_members_delete_by_creator" on public.bestball_members;
create policy "bb_members_delete_by_creator" on public.bestball_members
for delete using (
  exists (
    select 1 from public.bestball_leagues l
    where l.id = league_id and l.created_by = auth.uid()
  )
);

-- Picks: readable by all, insertable by authenticated
drop policy if exists "bb_picks_select_all" on public.bestball_picks;
create policy "bb_picks_select_all" on public.bestball_picks
for select using (true);

drop policy if exists "bb_picks_insert_auth" on public.bestball_picks;
create policy "bb_picks_insert_auth" on public.bestball_picks
for insert with check (auth.uid() is not null);

-- Weekly scores: readable by all, writable by authenticated
drop policy if exists "bb_scores_select_all" on public.bestball_weekly_scores;
create policy "bb_scores_select_all" on public.bestball_weekly_scores
for select using (true);

drop policy if exists "bb_scores_insert_auth" on public.bestball_weekly_scores;
create policy "bb_scores_insert_auth" on public.bestball_weekly_scores
for insert with check (auth.uid() is not null);

drop policy if exists "bb_scores_update_auth" on public.bestball_weekly_scores;
create policy "bb_scores_update_auth" on public.bestball_weekly_scores
for update using (auth.uid() is not null);

-- Standings: readable by all, writable by authenticated
drop policy if exists "bb_standings_select_all" on public.bestball_standings;
create policy "bb_standings_select_all" on public.bestball_standings
for select using (true);

drop policy if exists "bb_standings_insert_auth" on public.bestball_standings;
create policy "bb_standings_insert_auth" on public.bestball_standings
for insert with check (auth.uid() is not null);

drop policy if exists "bb_standings_update_auth" on public.bestball_standings;
create policy "bb_standings_update_auth" on public.bestball_standings
for update using (auth.uid() is not null);

-- DFS: store final lineup scores on entries for past tournament standings
alter table public.dfs_entries add column if not exists lineup_total_points double precision;
alter table public.dfs_entries add column if not exists display_name text;

-- Allow any authenticated user to update entries (needed for score settlement)
drop policy if exists "entries_update_auth" on public.dfs_entries;
create policy "entries_update_auth" on public.dfs_entries
for update using (auth.uid() is not null);

-- ============================================================
-- DFS Tournament Results (full leaderboard persistence)
-- ============================================================

create table if not exists public.dfs_tournament_results (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.dfs_tournaments(id) on delete cascade,
    user_id uuid references auth.users(id) on delete set null,
    entry_name text not null,
    lineup_player_ids text[] not null default '{}',
    lineup_player_names text[] not null default '{}',
    total_points double precision not null default 0,
    player_points jsonb not null default '{}',
    rank integer not null default 0,
    rr_delta integer not null default 0,
    is_current_user boolean not null default false,
    is_bot boolean not null default false,
    created_at timestamptz not null default now(),
    unique (tournament_id, entry_name)
);

grant select, insert, update, delete on table public.dfs_tournament_results to authenticated, service_role;
grant select on table public.dfs_tournament_results to anon;

alter table public.dfs_tournament_results enable row level security;

drop policy if exists "dfs_results_select_all" on public.dfs_tournament_results;
create policy "dfs_results_select_all" on public.dfs_tournament_results
for select using (true);

drop policy if exists "dfs_results_insert_auth" on public.dfs_tournament_results;
create policy "dfs_results_insert_auth" on public.dfs_tournament_results
for insert with check (auth.uid() is not null);

drop policy if exists "dfs_results_update_auth" on public.dfs_tournament_results;
create policy "dfs_results_update_auth" on public.dfs_tournament_results
for update using (auth.uid() is not null);

drop policy if exists "dfs_results_delete_auth" on public.dfs_tournament_results;
create policy "dfs_results_delete_auth" on public.dfs_tournament_results
for delete using (auth.uid() is not null);

-- Store per-player salaries for past standings display
alter table public.dfs_tournament_results add column if not exists player_salaries jsonb not null default '{}';

-- Also add settled flag + total_entries to dfs_tournaments
alter table public.dfs_tournaments add column if not exists is_settled boolean not null default false;
alter table public.dfs_tournaments add column if not exists total_entries integer not null default 0;

-- Allow authenticated users to update tournaments (for marking settled)
drop policy if exists "tournaments_update_auth" on public.dfs_tournaments;
create policy "tournaments_update_auth" on public.dfs_tournaments
for update using (auth.uid() is not null);

-- Store player salaries at draft time so past standings show correct prices
alter table public.dfs_entries add column if not exists lineup_player_salaries jsonb not null default '{}';

-- Store player names at draft time so lineup display can fall back to saved names
alter table public.dfs_entries add column if not exists lineup_player_names text[] not null default '{}';

-- Store full slate player salaries on tournament so re-settlement uses original prices
alter table public.dfs_tournaments add column if not exists player_salaries jsonb not null default '{}';

-- Store bot field lineups on tournament so post-match settlement uses the original pre-game lineups
alter table public.dfs_tournaments add column if not exists bot_field jsonb;

-- Multi-lineup support: add lineup_number and update unique constraint
alter table public.dfs_entries add column if not exists lineup_number int not null default 1;

-- Drop the old constraint that only allowed 1 entry per user per tournament
alter table public.dfs_entries drop constraint if exists dfs_entries_tournament_id_user_id_key;

-- New constraint allows multiple lineups per user per tournament (distinguished by lineup_number)
alter table public.dfs_entries add constraint dfs_entries_tournament_user_lineup_unique
    unique (tournament_id, user_id, lineup_number);

-- ──────────────────────────────────────────────
-- TENNIS BRACKET POOL
-- ──────────────────────────────────────────────

create table if not exists public.tennis_bracket_tournaments (
    id text primary key,
    title text not null,
    grand_slam text not null check (grand_slam in ('french_open','wimbledon','us_open','australian_open')),
    draw_type text not null check (draw_type in ('atp','wta')),
    season text not null,
    status text not null default 'open' check (status in ('open','locked','live','settled')),
    lock_time timestamptz,
    draw_data jsonb,
    results_data jsonb not null default '{}',
    bot_field jsonb,
    entry_count integer not null default 1000,
    is_settled boolean not null default false,
    created_at timestamptz not null default now()
);

create table if not exists public.tennis_bracket_entries (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.tennis_bracket_tournaments(id) on delete cascade,
    user_id uuid references auth.users(id) on delete set null,
    entry_name text not null,
    picks jsonb not null default '{}',
    total_points double precision not null default 0,
    rank integer not null default 0,
    is_bot boolean not null default false,
    created_at timestamptz not null default now(),
    unique (tournament_id, user_id)
);

create table if not exists public.tennis_bracket_groups (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.tennis_bracket_tournaments(id) on delete cascade,
    name text not null,
    created_by uuid not null references auth.users(id) on delete cascade,
    invite_code text not null unique,
    max_members integer not null default 20,
    created_at timestamptz not null default now()
);

create table if not exists public.tennis_bracket_group_members (
    id uuid primary key default gen_random_uuid(),
    group_id uuid not null references public.tennis_bracket_groups(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    display_name text not null,
    joined_at timestamptz not null default now(),
    unique (group_id, user_id)
);

-- Indexes
create index if not exists idx_tb_entries_tournament on public.tennis_bracket_entries(tournament_id);
create index if not exists idx_tb_entries_user on public.tennis_bracket_entries(user_id);
create index if not exists idx_tb_groups_tournament on public.tennis_bracket_groups(tournament_id);
create index if not exists idx_tb_groups_invite on public.tennis_bracket_groups(invite_code);
create index if not exists idx_tb_group_members_group on public.tennis_bracket_group_members(group_id);
create index if not exists idx_tb_group_members_user on public.tennis_bracket_group_members(user_id);

-- Grants
grant select, insert, update, delete on table public.tennis_bracket_tournaments to authenticated, service_role;
grant select on table public.tennis_bracket_tournaments to anon;
grant select, insert, update, delete on table public.tennis_bracket_entries to authenticated, service_role;
grant select on table public.tennis_bracket_entries to anon;
grant select, insert, update, delete on table public.tennis_bracket_groups to authenticated, service_role;
grant select on table public.tennis_bracket_groups to anon;
grant select, insert, update, delete on table public.tennis_bracket_group_members to authenticated, service_role;
grant select on table public.tennis_bracket_group_members to anon;

-- RLS
alter table public.tennis_bracket_tournaments enable row level security;
alter table public.tennis_bracket_entries enable row level security;
alter table public.tennis_bracket_groups enable row level security;
alter table public.tennis_bracket_group_members enable row level security;

-- Tournaments: readable by all, writable by authenticated
drop policy if exists "tb_tournaments_select_all" on public.tennis_bracket_tournaments;
create policy "tb_tournaments_select_all" on public.tennis_bracket_tournaments
for select using (true);

drop policy if exists "tb_tournaments_insert_auth" on public.tennis_bracket_tournaments;
create policy "tb_tournaments_insert_auth" on public.tennis_bracket_tournaments
for insert with check (auth.uid() is not null);

drop policy if exists "tb_tournaments_update_auth" on public.tennis_bracket_tournaments;
create policy "tb_tournaments_update_auth" on public.tennis_bracket_tournaments
for update using (auth.uid() is not null);

-- Entries: readable by all, writable by authenticated
drop policy if exists "tb_entries_select_all" on public.tennis_bracket_entries;
create policy "tb_entries_select_all" on public.tennis_bracket_entries
for select using (true);

drop policy if exists "tb_entries_insert_auth" on public.tennis_bracket_entries;
create policy "tb_entries_insert_auth" on public.tennis_bracket_entries
for insert with check (auth.uid() is not null);

drop policy if exists "tb_entries_update_auth" on public.tennis_bracket_entries;
create policy "tb_entries_update_auth" on public.tennis_bracket_entries
for update using (auth.uid() is not null);

-- Groups: readable by all, insert by auth, update/delete by owner
drop policy if exists "tb_groups_select_all" on public.tennis_bracket_groups;
create policy "tb_groups_select_all" on public.tennis_bracket_groups
for select using (true);

drop policy if exists "tb_groups_insert_auth" on public.tennis_bracket_groups;
create policy "tb_groups_insert_auth" on public.tennis_bracket_groups
for insert with check (auth.uid() is not null);

drop policy if exists "tb_groups_update_owner" on public.tennis_bracket_groups;
create policy "tb_groups_update_owner" on public.tennis_bracket_groups
for update using (auth.uid() = created_by);

drop policy if exists "tb_groups_delete_owner" on public.tennis_bracket_groups;
create policy "tb_groups_delete_owner" on public.tennis_bracket_groups
for delete using (auth.uid() = created_by);

-- Group members: readable by all, insert by auth, delete own
drop policy if exists "tb_group_members_select_all" on public.tennis_bracket_group_members;
create policy "tb_group_members_select_all" on public.tennis_bracket_group_members
for select using (true);

drop policy if exists "tb_group_members_insert_auth" on public.tennis_bracket_group_members;
create policy "tb_group_members_insert_auth" on public.tennis_bracket_group_members
for insert with check (auth.uid() is not null);

drop policy if exists "tb_group_members_delete_own" on public.tennis_bracket_group_members;
create policy "tb_group_members_delete_own" on public.tennis_bracket_group_members
for delete using (auth.uid() = user_id);

-- ──────────────────────────────────────────────
-- DFS TOURNAMENT INVITES
-- ──────────────────────────────────────────────

create table if not exists public.dfs_tournament_invites (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.dfs_tournaments(id) on delete cascade,
    inviter_id uuid not null references auth.users(id) on delete cascade,
    invitee_id uuid not null references auth.users(id) on delete cascade,
    status text not null default 'pending' check (status in ('pending','accepted','declined')),
    created_at timestamptz not null default now(),
    unique (tournament_id, inviter_id, invitee_id)
);

create index if not exists idx_dfs_invites_invitee on public.dfs_tournament_invites(invitee_id);
create index if not exists idx_dfs_invites_tournament on public.dfs_tournament_invites(tournament_id);

grant select, insert, update, delete on table public.dfs_tournament_invites to authenticated, service_role;
grant select on table public.dfs_tournament_invites to anon;

alter table public.dfs_tournament_invites enable row level security;

drop policy if exists "dfs_invites_select_own" on public.dfs_tournament_invites;
create policy "dfs_invites_select_own" on public.dfs_tournament_invites
for select using (auth.uid() = inviter_id or auth.uid() = invitee_id);

drop policy if exists "dfs_invites_insert_self" on public.dfs_tournament_invites;
create policy "dfs_invites_insert_self" on public.dfs_tournament_invites
for insert with check (auth.uid() = inviter_id);

drop policy if exists "dfs_invites_update_invitee" on public.dfs_tournament_invites;
create policy "dfs_invites_update_invitee" on public.dfs_tournament_invites
for update using (auth.uid() = invitee_id);

drop policy if exists "dfs_invites_delete_own" on public.dfs_tournament_invites;
create policy "dfs_invites_delete_own" on public.dfs_tournament_invites
for delete using (auth.uid() = inviter_id or auth.uid() = invitee_id);

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- GOLF MAJOR TIERS
-- ============================================================

create table if not exists public.golf_tiers_tournaments (
    id text primary key,
    title text not null,
    major_name text not null,
    season text not null,
    status text not null default 'open' check (status in ('open', 'locked', 'live', 'settled')),
    lock_time timestamptz,
    espn_event_id text,
    entry_count integer not null default 1000,
    bot_field jsonb,
    is_settled boolean not null default false,
    created_at timestamptz not null default now()
);

create table if not exists public.golf_tiers_entries (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.golf_tiers_tournaments(id) on delete cascade,
    user_id uuid references auth.users(id) on delete set null,
    entry_name text not null,
    picks jsonb not null default '[]',
    total_points double precision not null default 0,
    rank integer not null default 0,
    is_bot boolean not null default false,
    created_at timestamptz not null default now(),
    unique (tournament_id, user_id)
);

grant select, insert, update, delete on table public.golf_tiers_tournaments to authenticated, service_role;
grant select on table public.golf_tiers_tournaments to anon;
grant select, insert, update, delete on table public.golf_tiers_entries to authenticated, service_role;
grant select on table public.golf_tiers_entries to anon;

alter table public.golf_tiers_tournaments enable row level security;
alter table public.golf_tiers_entries enable row level security;

drop policy if exists "gt_tournaments_select_all" on public.golf_tiers_tournaments;
create policy "gt_tournaments_select_all" on public.golf_tiers_tournaments
for select using (true);

drop policy if exists "gt_tournaments_insert_auth" on public.golf_tiers_tournaments;
create policy "gt_tournaments_insert_auth" on public.golf_tiers_tournaments
for insert with check (auth.uid() is not null);

drop policy if exists "gt_tournaments_update_auth" on public.golf_tiers_tournaments;
create policy "gt_tournaments_update_auth" on public.golf_tiers_tournaments
for update using (auth.uid() is not null);

drop policy if exists "gt_entries_select_all" on public.golf_tiers_entries;
create policy "gt_entries_select_all" on public.golf_tiers_entries
for select using (true);

drop policy if exists "gt_entries_insert_auth" on public.golf_tiers_entries;
create policy "gt_entries_insert_auth" on public.golf_tiers_entries
for insert with check (auth.uid() is not null);

drop policy if exists "gt_entries_update_auth" on public.golf_tiers_entries;
create policy "gt_entries_update_auth" on public.golf_tiers_entries
for update using (auth.uid() is not null);

drop policy if exists "gt_entries_delete_auth" on public.golf_tiers_entries;
create policy "gt_entries_delete_auth" on public.golf_tiers_entries
for delete using (auth.uid() = user_id or is_bot = true);

-- Golf Tiers Private Groups
create table if not exists public.golf_tiers_groups (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.golf_tiers_tournaments(id) on delete cascade,
    name text not null,
    created_by uuid not null references auth.users(id) on delete cascade,
    invite_code text not null unique,
    max_members integer not null default 20,
    created_at timestamptz not null default now()
);

create table if not exists public.golf_tiers_group_members (
    id uuid primary key default gen_random_uuid(),
    group_id uuid not null references public.golf_tiers_groups(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    display_name text not null,
    joined_at timestamptz not null default now(),
    unique (group_id, user_id)
);

create index if not exists idx_gt_groups_tournament on public.golf_tiers_groups(tournament_id);
create index if not exists idx_gt_groups_invite on public.golf_tiers_groups(invite_code);
create index if not exists idx_gt_group_members_group on public.golf_tiers_group_members(group_id);
create index if not exists idx_gt_group_members_user on public.golf_tiers_group_members(user_id);

grant select, insert, update, delete on table public.golf_tiers_groups to authenticated, service_role;
grant select on table public.golf_tiers_groups to anon;
grant select, insert, update, delete on table public.golf_tiers_group_members to authenticated, service_role;
grant select on table public.golf_tiers_group_members to anon;

alter table public.golf_tiers_groups enable row level security;
alter table public.golf_tiers_group_members enable row level security;

drop policy if exists "gt_groups_select_all" on public.golf_tiers_groups;
create policy "gt_groups_select_all" on public.golf_tiers_groups
for select using (true);

drop policy if exists "gt_groups_insert_auth" on public.golf_tiers_groups;
create policy "gt_groups_insert_auth" on public.golf_tiers_groups
for insert with check (auth.uid() is not null);

drop policy if exists "gt_groups_update_owner" on public.golf_tiers_groups;
create policy "gt_groups_update_owner" on public.golf_tiers_groups
for update using (auth.uid() = created_by);

drop policy if exists "gt_groups_delete_owner" on public.golf_tiers_groups;
create policy "gt_groups_delete_owner" on public.golf_tiers_groups
for delete using (auth.uid() = created_by);

drop policy if exists "gt_group_members_select_all" on public.golf_tiers_group_members;
create policy "gt_group_members_select_all" on public.golf_tiers_group_members
for select using (true);

drop policy if exists "gt_group_members_insert_auth" on public.golf_tiers_group_members;
create policy "gt_group_members_insert_auth" on public.golf_tiers_group_members
for insert with check (auth.uid() is not null);

drop policy if exists "gt_group_members_delete_own" on public.golf_tiers_group_members;
create policy "gt_group_members_delete_own" on public.golf_tiers_group_members
for delete using (auth.uid() = user_id);

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- PLAYOFF TIERS
-- ============================================================

create table if not exists public.playoff_tiers_tournaments (
    id text primary key,
    title text not null,
    season text not null,
    status text not null default 'open' check (status in ('open', 'locked', 'live', 'settled')),
    lock_time timestamptz,
    entry_count integer not null default 1000,
    playoff_round text not null default 'full',
    bot_field jsonb,
    is_settled boolean not null default false,
    final_player_points jsonb,
    created_at timestamptz not null default now()
);

create table if not exists public.playoff_tiers_entries (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.playoff_tiers_tournaments(id) on delete cascade,
    user_id uuid references auth.users(id) on delete set null,
    entry_name text not null,
    picks jsonb not null default '[]',
    total_points double precision not null default 0,
    rank integer not null default 0,
    is_bot boolean not null default false,
    created_at timestamptz not null default now(),
    unique (tournament_id, user_id)
);

grant select, insert, update, delete on table public.playoff_tiers_tournaments to authenticated, service_role;
grant select on table public.playoff_tiers_tournaments to anon;
grant select, insert, update, delete on table public.playoff_tiers_entries to authenticated, service_role;
grant select on table public.playoff_tiers_entries to anon;

alter table public.playoff_tiers_tournaments enable row level security;
alter table public.playoff_tiers_entries enable row level security;

drop policy if exists "pt_tournaments_select_all" on public.playoff_tiers_tournaments;
create policy "pt_tournaments_select_all" on public.playoff_tiers_tournaments
for select using (true);

drop policy if exists "pt_tournaments_insert_auth" on public.playoff_tiers_tournaments;
create policy "pt_tournaments_insert_auth" on public.playoff_tiers_tournaments
for insert with check (auth.uid() is not null);

drop policy if exists "pt_tournaments_update_auth" on public.playoff_tiers_tournaments;
create policy "pt_tournaments_update_auth" on public.playoff_tiers_tournaments
for update using (auth.uid() is not null);

drop policy if exists "pt_entries_select_all" on public.playoff_tiers_entries;
create policy "pt_entries_select_all" on public.playoff_tiers_entries
for select using (true);

drop policy if exists "pt_entries_insert_auth" on public.playoff_tiers_entries;
create policy "pt_entries_insert_auth" on public.playoff_tiers_entries
for insert with check (auth.uid() is not null);

drop policy if exists "pt_entries_update_auth" on public.playoff_tiers_entries;
create policy "pt_entries_update_auth" on public.playoff_tiers_entries
for update using (auth.uid() is not null);

drop policy if exists "pt_entries_delete_auth" on public.playoff_tiers_entries;
create policy "pt_entries_delete_auth" on public.playoff_tiers_entries
for delete using (auth.uid() is not null);

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- Best Ball V4 Migration: Scoring Mode (Dingers Only)
-- ============================================================
alter table public.bestball_leagues add column if not exists scoring_mode text not null default 'normal';

-- Valid values: 'normal' (standard H2H fantasy), 'dingers_only' (batters-only HR leaderboard)
alter table public.bestball_leagues drop constraint if exists bestball_leagues_scoring_mode_check;
alter table public.bestball_leagues add constraint bestball_leagues_scoring_mode_check
    check (scoring_mode in ('normal', 'dingers_only'));

select pg_notify('pgrst', 'reload schema');
-- ============================================================
-- Best Ball V2 Migration: H2H matchups, live scoring, stat lines
-- ============================================================

-- 1. Alter bestball_leagues: add schedule + week structure, change scoring_slots default
alter table public.bestball_leagues alter column scoring_slots set default 8;
alter table public.bestball_leagues add column if not exists schedule jsonb not null default '[]';
alter table public.bestball_leagues add column if not exists week_structure text not null default 'mon_sun';

-- 2. Alter bestball_weekly_scores: add stat lines, H2H opponent, matchup result
alter table public.bestball_weekly_scores add column if not exists player_stats jsonb not null default '{}';
alter table public.bestball_weekly_scores add column if not exists opponent_member_id uuid;
alter table public.bestball_weekly_scores add column if not exists matchup_result text;

-- 3. Alter bestball_standings: add W-L record
alter table public.bestball_standings add column if not exists wins integer not null default 0;
alter table public.bestball_standings add column if not exists losses integer not null default 0;

-- 4. New table: bestball_daily_scores (per-day player scores within a week)
create table if not exists public.bestball_daily_scores (
    id uuid primary key default gen_random_uuid(),
    league_id uuid not null references public.bestball_leagues(id) on delete cascade,
    member_id uuid not null references public.bestball_members(id) on delete cascade,
    week integer not null,
    game_date date not null,
    player_points jsonb not null default '{}',
    player_stats jsonb not null default '{}',
    updated_at timestamptz not null default now(),
    unique (league_id, member_id, week, game_date)
);

grant select, insert, update, delete on table public.bestball_daily_scores to authenticated, service_role;
grant select on table public.bestball_daily_scores to anon;

alter table public.bestball_daily_scores enable row level security;

drop policy if exists "bb_daily_select_all" on public.bestball_daily_scores;
create policy "bb_daily_select_all" on public.bestball_daily_scores
for select using (true);

drop policy if exists "bb_daily_insert_auth" on public.bestball_daily_scores;
create policy "bb_daily_insert_auth" on public.bestball_daily_scores
for insert with check (auth.uid() is not null);

drop policy if exists "bb_daily_update_auth" on public.bestball_daily_scores;
create policy "bb_daily_update_auth" on public.bestball_daily_scores
for update using (auth.uid() is not null);

-- Atomic profile stats adjustment for global pick settlement
-- SECURITY DEFINER bypasses RLS so any authenticated user can adjust another user's stats
create or replace function public.adjust_profile_stats(
  p_user_id uuid, p_rr_delta int, p_wins_delta int, p_losses_delta int
) returns void as $$
begin
  update public.profiles
  set rr_score = rr_score + p_rr_delta,
      wins = wins + p_wins_delta,
      losses = losses + p_losses_delta
  where id = p_user_id;
end;
$$ language plpgsql security definer;

grant execute on function public.adjust_profile_stats(uuid, int, int, int) to authenticated;

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- Chat V2 Migration: League-specific chat rooms
-- ============================================================
-- Add league_id to chat_messages (NULL = All Chat, non-null = league chat)
alter table public.chat_messages add column if not exists league_id text;
create index if not exists idx_chat_messages_league on public.chat_messages(league_id);

-- Explicit RLS policies for chat_messages so every authenticated user can
-- read all messages in a chat room and insert their own. Without these,
-- earlier-migration policies (if any) could restrict SELECT to your own
-- messages and other users' messages in a private group chat would
-- silently never appear.
alter table public.chat_messages enable row level security;

drop policy if exists "chat_messages_select_all_auth" on public.chat_messages;
create policy "chat_messages_select_all_auth" on public.chat_messages
    for select to authenticated using (true);

drop policy if exists "chat_messages_insert_self" on public.chat_messages;
create policy "chat_messages_insert_self" on public.chat_messages
    for insert to authenticated with check (auth.uid()::text = user_id);

drop policy if exists "chat_messages_update_self" on public.chat_messages;
create policy "chat_messages_update_self" on public.chat_messages
    for update to authenticated using (auth.uid()::text = user_id);

drop policy if exists "chat_messages_delete_self" on public.chat_messages;
create policy "chat_messages_delete_self" on public.chat_messages
    for delete to authenticated using (auth.uid()::text = user_id);

-- ============================================================
-- Disk IO optimization: hot-path indexes
-- ============================================================
-- These cover the queries the iOS app fires most frequently. Each one
-- below was previously a sequential scan (or worse) once the table grew
-- past a few thousand rows. Adding them is the single biggest IO win
-- before scaling past a handful of users.

-- Pick'em: settlement and stat-restore paths
create index if not exists idx_pickem_picks_result_isnull
    on public.pickem_picks(result) where result is null;
create index if not exists idx_pickem_picks_user_settled
    on public.pickem_picks(user_id, settled_at desc);
create index if not exists idx_pickem_picks_user_result
    on public.pickem_picks(user_id, result);

-- DFS: per-tournament results and user entries
create index if not exists idx_dfs_results_tournament
    on public.dfs_tournament_results(tournament_id);
create index if not exists idx_dfs_results_tournament_user
    on public.dfs_tournament_results(tournament_id, user_id);
create index if not exists idx_dfs_entries_user_submitted
    on public.dfs_entries(user_id, submitted_at desc);
create index if not exists idx_dfs_entries_tournament_user
    on public.dfs_entries(tournament_id, user_id);

-- Tier games + tennis brackets: per-user entry lookup
create index if not exists idx_st_entries_tid_user
    on public.soccer_tiers_entries(tournament_id, user_id);
create index if not exists idx_pt_entries_tid_user
    on public.playoff_tiers_entries(tournament_id, user_id);
create index if not exists idx_tb_entries_tid_user
    on public.tennis_bracket_entries(tournament_id, user_id);
create index if not exists idx_gt_entries_tid_user
    on public.golf_tiers_entries(tournament_id, user_id);

-- Chat: per-room recent messages
create index if not exists idx_chat_messages_league_created
    on public.chat_messages(league_id, created_at desc);

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- Best Ball V3.5 Migration: Configurable starter slots (pitcher/batter)
-- ============================================================
alter table public.bestball_leagues add column if not exists pitcher_slots integer not null default 2;
alter table public.bestball_leagues add column if not exists batter_slots integer not null default 6;

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- Best Ball V3 Migration: Private leagues, configurable settings, commissioner
-- ============================================================
-- 1. Add commissioner (created_by), private flag, max members, invite code
alter table public.bestball_leagues add column if not exists is_private boolean not null default false;
alter table public.bestball_leagues add column if not exists created_by uuid references auth.users(id) on delete set null;
alter table public.bestball_leagues add column if not exists max_members integer not null default 12;
alter table public.bestball_leagues add column if not exists invite_code text;

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- Playoff Tiers V2 Migration: Private Groups
-- ============================================================
create table if not exists public.playoff_tiers_groups (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.playoff_tiers_tournaments(id) on delete cascade,
    name text not null,
    created_by uuid not null references auth.users(id) on delete cascade,
    invite_code text not null unique,
    max_members integer not null default 20,
    created_at timestamptz not null default now()
);

create table if not exists public.playoff_tiers_group_members (
    id uuid primary key default gen_random_uuid(),
    group_id uuid not null references public.playoff_tiers_groups(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    display_name text not null,
    joined_at timestamptz not null default now(),
    unique (group_id, user_id)
);

create index if not exists idx_pt_groups_tournament on public.playoff_tiers_groups(tournament_id);
create index if not exists idx_pt_groups_invite on public.playoff_tiers_groups(invite_code);
create index if not exists idx_pt_group_members_group on public.playoff_tiers_group_members(group_id);
create index if not exists idx_pt_group_members_user on public.playoff_tiers_group_members(user_id);

grant select, insert, update, delete on table public.playoff_tiers_groups to authenticated, service_role;
grant select on table public.playoff_tiers_groups to anon;
grant select, insert, update, delete on table public.playoff_tiers_group_members to authenticated, service_role;
grant select on table public.playoff_tiers_group_members to anon;

alter table public.playoff_tiers_groups enable row level security;
alter table public.playoff_tiers_group_members enable row level security;

drop policy if exists "pt_groups_select_all" on public.playoff_tiers_groups;
create policy "pt_groups_select_all" on public.playoff_tiers_groups
for select using (true);

drop policy if exists "pt_groups_insert_auth" on public.playoff_tiers_groups;
create policy "pt_groups_insert_auth" on public.playoff_tiers_groups
for insert with check (auth.uid() is not null);

drop policy if exists "pt_groups_update_owner" on public.playoff_tiers_groups;
create policy "pt_groups_update_owner" on public.playoff_tiers_groups
for update using (auth.uid() = created_by);

drop policy if exists "pt_groups_delete_owner" on public.playoff_tiers_groups;
create policy "pt_groups_delete_owner" on public.playoff_tiers_groups
for delete using (auth.uid() = created_by);

drop policy if exists "pt_group_members_select_all" on public.playoff_tiers_group_members;
create policy "pt_group_members_select_all" on public.playoff_tiers_group_members
for select using (true);

drop policy if exists "pt_group_members_insert_auth" on public.playoff_tiers_group_members;
create policy "pt_group_members_insert_auth" on public.playoff_tiers_group_members
for insert with check (auth.uid() is not null);

drop policy if exists "pt_group_members_delete_own" on public.playoff_tiers_group_members;
create policy "pt_group_members_delete_own" on public.playoff_tiers_group_members
for delete using (auth.uid() = user_id);

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- SOCCER WORLD CUP TIERS
-- ============================================================

create table if not exists public.soccer_tiers_tournaments (
    id text primary key,
    title text not null,
    season text not null,
    status text not null default 'open' check (status in ('open', 'locked', 'live', 'settled')),
    lock_time timestamptz,
    entry_count integer not null default 1000,
    bot_field jsonb,
    is_settled boolean not null default false,
    created_at timestamptz not null default now()
);

create table if not exists public.soccer_tiers_entries (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.soccer_tiers_tournaments(id) on delete cascade,
    user_id uuid references auth.users(id) on delete set null,
    entry_name text not null,
    picks jsonb not null default '[]',
    total_points double precision not null default 0,
    rank integer not null default 0,
    is_bot boolean not null default false,
    created_at timestamptz not null default now(),
    unique (tournament_id, user_id)
);

create table if not exists public.soccer_tiers_groups (
    id uuid primary key default gen_random_uuid(),
    tournament_id text not null references public.soccer_tiers_tournaments(id) on delete cascade,
    name text not null,
    created_by uuid not null references auth.users(id) on delete cascade,
    invite_code text not null unique,
    max_members integer not null default 20,
    created_at timestamptz not null default now()
);

create table if not exists public.soccer_tiers_group_members (
    id uuid primary key default gen_random_uuid(),
    group_id uuid not null references public.soccer_tiers_groups(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    display_name text not null,
    joined_at timestamptz not null default now(),
    unique (group_id, user_id)
);

-- Indexes
create index if not exists idx_st_entries_tournament on public.soccer_tiers_entries(tournament_id);
create index if not exists idx_st_entries_user on public.soccer_tiers_entries(user_id);
create index if not exists idx_st_groups_tournament on public.soccer_tiers_groups(tournament_id);
create index if not exists idx_st_groups_invite on public.soccer_tiers_groups(invite_code);
create index if not exists idx_st_group_members_group on public.soccer_tiers_group_members(group_id);
create index if not exists idx_st_group_members_user on public.soccer_tiers_group_members(user_id);

-- Grants
grant select, insert, update, delete on table public.soccer_tiers_tournaments to authenticated, service_role;
grant select on table public.soccer_tiers_tournaments to anon;
grant select, insert, update, delete on table public.soccer_tiers_entries to authenticated, service_role;
grant select on table public.soccer_tiers_entries to anon;
grant select, insert, update, delete on table public.soccer_tiers_groups to authenticated, service_role;
grant select on table public.soccer_tiers_groups to anon;
grant select, insert, update, delete on table public.soccer_tiers_group_members to authenticated, service_role;
grant select on table public.soccer_tiers_group_members to anon;

-- RLS
alter table public.soccer_tiers_tournaments enable row level security;
alter table public.soccer_tiers_entries enable row level security;
alter table public.soccer_tiers_groups enable row level security;
alter table public.soccer_tiers_group_members enable row level security;

-- Tournaments: readable by all, writable by authenticated
drop policy if exists "st_tournaments_select_all" on public.soccer_tiers_tournaments;
create policy "st_tournaments_select_all" on public.soccer_tiers_tournaments
for select using (true);

drop policy if exists "st_tournaments_insert_auth" on public.soccer_tiers_tournaments;
create policy "st_tournaments_insert_auth" on public.soccer_tiers_tournaments
for insert with check (auth.uid() is not null);

drop policy if exists "st_tournaments_update_auth" on public.soccer_tiers_tournaments;
create policy "st_tournaments_update_auth" on public.soccer_tiers_tournaments
for update using (auth.uid() is not null);

-- Entries: readable by all, writable by authenticated
drop policy if exists "st_entries_select_all" on public.soccer_tiers_entries;
create policy "st_entries_select_all" on public.soccer_tiers_entries
for select using (true);

drop policy if exists "st_entries_insert_auth" on public.soccer_tiers_entries;
create policy "st_entries_insert_auth" on public.soccer_tiers_entries
for insert with check (auth.uid() is not null);

drop policy if exists "st_entries_update_auth" on public.soccer_tiers_entries;
create policy "st_entries_update_auth" on public.soccer_tiers_entries
for update using (auth.uid() is not null);

drop policy if exists "st_entries_delete_auth" on public.soccer_tiers_entries;
create policy "st_entries_delete_auth" on public.soccer_tiers_entries
for delete using (auth.uid() is not null);

-- Groups: readable by all, insert by auth, update/delete by owner
drop policy if exists "st_groups_select_all" on public.soccer_tiers_groups;
create policy "st_groups_select_all" on public.soccer_tiers_groups
for select using (true);

drop policy if exists "st_groups_insert_auth" on public.soccer_tiers_groups;
create policy "st_groups_insert_auth" on public.soccer_tiers_groups
for insert with check (auth.uid() is not null);

drop policy if exists "st_groups_update_owner" on public.soccer_tiers_groups;
create policy "st_groups_update_owner" on public.soccer_tiers_groups
for update using (auth.uid() = created_by);

drop policy if exists "st_groups_delete_owner" on public.soccer_tiers_groups;
create policy "st_groups_delete_owner" on public.soccer_tiers_groups
for delete using (auth.uid() = created_by);

-- Group members: readable by all, insert by auth, delete own
drop policy if exists "st_group_members_select_all" on public.soccer_tiers_group_members;
create policy "st_group_members_select_all" on public.soccer_tiers_group_members
for select using (true);

drop policy if exists "st_group_members_insert_auth" on public.soccer_tiers_group_members;
create policy "st_group_members_insert_auth" on public.soccer_tiers_group_members
for insert with check (auth.uid() is not null);

drop policy if exists "st_group_members_delete_own" on public.soccer_tiers_group_members;
create policy "st_group_members_delete_own" on public.soccer_tiers_group_members
for delete using (auth.uid() = user_id);

-- One-shot cleanup: delete duplicate soccer_tiers_groups rows where the same
-- creator made two groups with the same name (caused by transient retries on
-- create). Keep the earliest row; FK cascade drops orphaned memberships.
delete from public.soccer_tiers_groups g1
where exists (
    select 1 from public.soccer_tiers_groups g2
    where g2.created_by = g1.created_by
      and g2.name = g1.name
      and g2.created_at < g1.created_at
);

-- Prevent a single user from creating two groups with the same name.
alter table public.soccer_tiers_groups drop constraint if exists soccer_tiers_groups_creator_name_unique;
alter table public.soccer_tiers_groups add constraint soccer_tiers_groups_creator_name_unique unique (created_by, name);

-- ──────────────────────────────────────────────
-- DFS PRIVATE CONTESTS (invite-code based, no bots)
-- ──────────────────────────────────────────────

create table if not exists public.dfs_private_contests (
    id uuid primary key default gen_random_uuid(),
    parent_tournament_id text not null references public.dfs_tournaments(id) on delete cascade,
    name text not null,
    created_by uuid not null references auth.users(id) on delete cascade,
    invite_code text not null unique,
    max_members integer not null default 20,
    created_at timestamptz not null default now()
);

create table if not exists public.dfs_private_contest_members (
    id uuid primary key default gen_random_uuid(),
    contest_id uuid not null references public.dfs_private_contests(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    display_name text not null,
    joined_at timestamptz not null default now(),
    unique (contest_id, user_id)
);

create table if not exists public.dfs_private_contest_entries (
    id uuid primary key default gen_random_uuid(),
    contest_id uuid not null references public.dfs_private_contests(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    display_name text not null default 'Player',
    lineup_player_ids text[] not null,
    lineup_total_points double precision not null default 0,
    submitted_at timestamptz not null default now(),
    lineup_number int not null default 1,
    unique (contest_id, user_id, lineup_number)
);
-- Migration for existing databases (multi-entry private contests, Sep 2026):
-- alter table public.dfs_private_contest_entries add column if not exists lineup_number int not null default 1;
-- alter table public.dfs_private_contest_entries drop constraint if exists dfs_private_contest_entries_contest_id_user_id_key;
-- alter table public.dfs_private_contest_entries add constraint dfs_private_contest_entries_contest_user_lineup_key unique (contest_id, user_id, lineup_number);

-- Indexes
create index if not exists idx_dfs_pc_parent on public.dfs_private_contests(parent_tournament_id);
create index if not exists idx_dfs_pc_invite on public.dfs_private_contests(invite_code);
create index if not exists idx_dfs_pc_members_contest on public.dfs_private_contest_members(contest_id);
create index if not exists idx_dfs_pc_members_user on public.dfs_private_contest_members(user_id);
create index if not exists idx_dfs_pc_entries_contest on public.dfs_private_contest_entries(contest_id);
create index if not exists idx_dfs_pc_entries_user on public.dfs_private_contest_entries(user_id);

-- Grants
grant select, insert, update, delete on table public.dfs_private_contests to authenticated, service_role;
grant select on table public.dfs_private_contests to anon;
grant select, insert, update, delete on table public.dfs_private_contest_members to authenticated, service_role;
grant select on table public.dfs_private_contest_members to anon;
grant select, insert, update, delete on table public.dfs_private_contest_entries to authenticated, service_role;
grant select on table public.dfs_private_contest_entries to anon;

-- RLS
alter table public.dfs_private_contests enable row level security;
alter table public.dfs_private_contest_members enable row level security;
alter table public.dfs_private_contest_entries enable row level security;

drop policy if exists "dfs_pc_select_all" on public.dfs_private_contests;
create policy "dfs_pc_select_all" on public.dfs_private_contests
for select using (true);

drop policy if exists "dfs_pc_insert_auth" on public.dfs_private_contests;
create policy "dfs_pc_insert_auth" on public.dfs_private_contests
for insert with check (auth.uid() = created_by);

drop policy if exists "dfs_pc_update_owner" on public.dfs_private_contests;
create policy "dfs_pc_update_owner" on public.dfs_private_contests
for update using (auth.uid() = created_by);

drop policy if exists "dfs_pc_delete_owner" on public.dfs_private_contests;
create policy "dfs_pc_delete_owner" on public.dfs_private_contests
for delete using (auth.uid() = created_by);

drop policy if exists "dfs_pc_members_select_all" on public.dfs_private_contest_members;
create policy "dfs_pc_members_select_all" on public.dfs_private_contest_members
for select using (true);

drop policy if exists "dfs_pc_members_insert_self" on public.dfs_private_contest_members;
create policy "dfs_pc_members_insert_self" on public.dfs_private_contest_members
for insert with check (auth.uid() = user_id);

drop policy if exists "dfs_pc_members_delete_self" on public.dfs_private_contest_members;
create policy "dfs_pc_members_delete_self" on public.dfs_private_contest_members
for delete using (auth.uid() = user_id);

drop policy if exists "dfs_pc_entries_select_all" on public.dfs_private_contest_entries;
create policy "dfs_pc_entries_select_all" on public.dfs_private_contest_entries
for select using (true);

drop policy if exists "dfs_pc_entries_insert_self" on public.dfs_private_contest_entries;
create policy "dfs_pc_entries_insert_self" on public.dfs_private_contest_entries
for insert with check (auth.uid() = user_id);

drop policy if exists "dfs_pc_entries_update_self" on public.dfs_private_contest_entries;
create policy "dfs_pc_entries_update_self" on public.dfs_private_contest_entries
for update using (auth.uid() = user_id);

drop policy if exists "dfs_pc_entries_delete_self" on public.dfs_private_contest_entries;
create policy "dfs_pc_entries_delete_self" on public.dfs_private_contest_entries
for delete using (auth.uid() = user_id);

-- ============================================================================
-- Tennis Odds Cache
-- ============================================================================
-- Cached tennis moneylines fetched from Pinnacle (or fallback provider) by a
-- Supabase Edge Function on a cron schedule. The iOS app reads from this
-- table instead of hitting the Odds API directly — one external call every
-- few minutes regardless of user count.
-- ============================================================================

create table if not exists public.tennis_odds (
    id text primary key,                          -- pinnacle matchup id
    league text not null,                         -- 'atp' | 'wta' | 'tennis'
    home_team text not null,
    away_team text not null,
    home_moneyline integer,                       -- american odds, e.g. -150 / +120
    away_moneyline integer,
    starts_at timestamptz not null,
    fetched_at timestamptz not null default now(),
    source text not null default 'pinnacle'
);

create index if not exists tennis_odds_starts_at_idx on public.tennis_odds(starts_at);
create index if not exists tennis_odds_league_idx on public.tennis_odds(league);

alter table public.tennis_odds enable row level security;

drop policy if exists "tennis_odds_select_all" on public.tennis_odds;
create policy "tennis_odds_select_all" on public.tennis_odds
for select using (true);

-- Writes only via the edge function (service-role key), not from clients.
-- No insert/update/delete policies → those are blocked for normal users.

-- ============================================================
-- Profile avatars (chat + profile screens)
-- Adds avatar_url to profiles and creates a public storage bucket with
-- per-user RLS so users can only overwrite their own avatar path.
-- ============================================================
alter table public.profiles add column if not exists avatar_url text;

insert into storage.buckets (id, name, public)
values ('avatars', 'avatars', true)
on conflict (id) do nothing;

create policy "Avatars are publicly readable"
  on storage.objects for select using (bucket_id = 'avatars');

create policy "Users can upload their own avatar"
  on storage.objects for insert with check (
    bucket_id = 'avatars' and auth.uid()::text = (storage.foldername(name))[1]
  );

create policy "Users can update their own avatar"
  on storage.objects for update using (
    bucket_id = 'avatars' and auth.uid()::text = (storage.foldername(name))[1]
  );

-- ============================================================
-- Chat reactions
-- (message_id, user_id, emoji) is unique so a user can react with the
-- same emoji at most once per message. Cascade-deletes ensure stale
-- reactions clear when the original message is deleted.
-- ============================================================
create table if not exists public.chat_reactions (
    id uuid primary key default gen_random_uuid(),
    message_id uuid not null references public.chat_messages(id) on delete cascade,
    user_id uuid not null,
    emoji text not null,
    created_at timestamptz not null default now(),
    unique (message_id, user_id, emoji)
);

create index if not exists idx_chat_reactions_message on public.chat_reactions(message_id);

alter table public.chat_reactions enable row level security;

create policy "reactions_select_all" on public.chat_reactions
for select using (true);

create policy "reactions_insert_own" on public.chat_reactions
for insert with check (auth.uid() = user_id);

create policy "reactions_delete_own" on public.chat_reactions
for delete using (auth.uid() = user_id);

-- Account deletion RPC (Apple App Review 5.1.1(v) compliance).
-- The client cannot delete from `auth.users` directly; this function runs
-- with SECURITY DEFINER so it can. It deletes only the CALLER's row, and
-- the ON DELETE CASCADE on `profiles.id` (plus every other FK referencing
-- `auth.users(id)`) cascades through every piece of user-owned data.
create or replace function public.delete_current_user()
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
    caller uuid;
begin
    caller := auth.uid();
    if caller is null then
        raise exception 'Not authenticated';
    end if;
    delete from auth.users where id = caller;
end;
$$;

revoke all on function public.delete_current_user() from public;
grant execute on function public.delete_current_user() to authenticated;

select pg_notify('pgrst', 'reload schema');


-- Crash reports (MetricKit diagnostics uploaded by CrashReporter.swift on the
-- launch after a crash/hang). `call_stack` holds MetricKit's callStackTree
-- JSON — raw addresses; symbolicate with tools/symbolicate_metrickit.py.
create table if not exists public.crash_reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid,
  kind text,                    -- crash | hang
  app_version text,
  os_version text,
  device_model text,
  signal text,
  exception_type text,
  exception_code text,
  termination_reason text,
  crashed_at timestamptz,
  call_stack jsonb,
  created_at timestamptz not null default now()
);

alter table public.crash_reports enable row level security;

-- Insert-only for clients (upload can happen before sign-in, so anon too).
-- No select/update/delete policies: reports are read from the dashboard.
create policy "crash_reports_insert" on public.crash_reports
for insert to anon, authenticated with check (true);

-- Winner captured at settle time so restored history can show it on LOSSES
-- too (result alone only recovers the winner for wins).
alter table public.pickem_picks add column if not exists winner_team text;

-- Winner captured at settle time so restored pick'em history can show it on
-- LOSSES too (result alone only recovers the winner for wins).
alter table public.pickem_picks add column if not exists winner_team text;

-- Leaderboard aggregation reads only user rows from this bot-heavy table
-- (2000 bot rows per contest); a partial index keeps the query off the
-- statement timeout as the table grows.
create index if not exists idx_dfs_results_user_rows
  on public.dfs_tournament_results (created_at desc)
  where is_current_user;

-- fetchRecentTournaments orders by lock_time over a table whose rows carry
-- multi-MB bot_field blobs; without this index the sort scans everything and
-- hits the gateway timeout.
create index if not exists idx_dfs_tournaments_lock_time
  on public.dfs_tournaments (lock_time desc);

-- The time-filtered leaderboard walks ALL users' settled picks in ordered
-- pages (result is not null, settled_at >= cutoff, order settled_at,id).
-- A matching partial composite index keeps each page an index scan.
create index if not exists idx_pickem_picks_settled_notnull
  on public.pickem_picks (settled_at asc, id asc)
  where result is not null;

-- ============================================================
-- CFB Best Ball: allow 'CFB' as a bestball sport
-- ============================================================
alter table public.bestball_leagues drop constraint if exists bestball_leagues_sport_check;
alter table public.bestball_leagues add constraint bestball_leagues_sport_check
  check (sport in ('NBA', 'MLB', 'NFL', 'CFB'));

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- Fantasy RR: Best Ball entry fees + fantasy RR ledger
-- ============================================================
-- Entry fee tiers (10/20/50/100/250 RR) chosen at league creation.
-- Leagues that already started before this feature stay free.
alter table public.bestball_leagues add column if not exists entry_fee integer not null default 10;
update public.bestball_leagues set entry_fee = 0 where status <> 'open';

-- Append-only RR ledger for fantasy modes (entries, payouts, refunds).
-- The unique key makes charges/payouts idempotent: a client can retry
-- the insert forever and the user is charged/paid exactly once.
create table if not exists public.fantasy_rr_ledger (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  ref_id text not null,
  kind text not null,
  rr_delta integer not null,
  created_at timestamptz not null default now(),
  unique (user_id, ref_id, kind)
);
alter table public.fantasy_rr_ledger enable row level security;
grant select, insert on table public.fantasy_rr_ledger to authenticated, service_role;
drop policy if exists "frl_select_own" on public.fantasy_rr_ledger;
create policy "frl_select_own" on public.fantasy_rr_ledger
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists "frl_insert_own" on public.fantasy_rr_ledger;
create policy "frl_insert_own" on public.fantasy_rr_ledger
  for insert to authenticated with check (auth.uid() = user_id);

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- NFL Survivor (Jul 2026): one global pool per RR entry-fee tier
-- (pool ids are client-minted: survivor-nfl-2026-{10,20,50,100,250}).
-- Entry fees / payouts flow through fantasy_rr_ledger with kinds
-- 'survivor_entry' / 'survivor_payout' (idempotent via the unique key).
-- ============================================================

create table if not exists survivor_entries (
  id uuid primary key default gen_random_uuid(),
  pool_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  entry_name text not null default '',
  status text not null default 'alive',
  eliminated_week int,
  created_at timestamptz not null default now(),
  unique (pool_id, user_id)
);

alter table survivor_entries enable row level security;
create policy sve_select_all on survivor_entries for select to authenticated using (true);
create policy sve_insert_own on survivor_entries for insert to authenticated with check (auth.uid() = user_id);
create policy sve_update_own on survivor_entries for update to authenticated using (auth.uid() = user_id);

create table if not exists survivor_picks (
  id uuid primary key default gen_random_uuid(),
  pool_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  week int not null,
  team_abbr text not null,
  team_name text not null default '',
  result text not null default 'pending',
  created_at timestamptz not null default now(),
  unique (pool_id, user_id, week)
);

alter table survivor_picks enable row level security;
create policy svp_select_all on survivor_picks for select to authenticated using (true);
create policy svp_insert_own on survivor_picks for insert to authenticated with check (auth.uid() = user_id);
create policy svp_update_own on survivor_picks for update to authenticated using (auth.uid() = user_id);

create index if not exists idx_survivor_picks_pool on survivor_picks (pool_id, week);


-- ============================================================
-- RR baseline bump (Jul 2026): all players start at 3000 RR
-- (was 1000) now that fantasy entry fees go up to 250 RR.
-- Run once: new-signup default + one-time +2000 for existing rows.
-- ============================================================

alter table profiles alter column rr_score set default 3000;
update profiles set rr_score = rr_score + 2000;


-- Fantasy leaderboard filter (Jul 2026): the profile leaderboard needs to
-- aggregate every user's fantasy ledger, so relax select-own to select-all.
drop policy if exists "frl_select_own" on public.fantasy_rr_ledger;
drop policy if exists "frl_select_all" on public.fantasy_rr_ledger;
create policy "frl_select_all" on public.fantasy_rr_ledger
  for select to authenticated using (true);


-- Jul 2026: grandfathered pre-fee leagues (entry_fee 0) become standard
-- 10 RR leagues per admin decision; lazy ledger charging picks them up.
update bestball_leagues set entry_fee = 10 where entry_fee = 0;
alter table bestball_leagues alter column entry_fee set default 10;


-- NBA positional Best Ball config (Aug 2026): nullable — nil means a
-- legacy league scored with the old 1-each + flex shape.
alter table bestball_leagues add column if not exists nba_pg_starters int;
alter table bestball_leagues add column if not exists nba_sg_starters int;
alter table bestball_leagues add column if not exists nba_sf_starters int;
alter table bestball_leagues add column if not exists nba_pf_starters int;
alter table bestball_leagues add column if not exists nba_c_starters int;
alter table bestball_leagues add column if not exists nba_flex_starters int;
select pg_notify('pgrst', 'reload schema');


-- ============================================================
-- EPL Best Ball (Aug 2026): allow 'EPL' as a bestball sport.
-- ============================================================
alter table public.bestball_leagues drop constraint if exists bestball_leagues_sport_check;
alter table public.bestball_leagues add constraint bestball_leagues_sport_check
  check (sport in ('NBA', 'MLB', 'NFL', 'CFB', 'EPL', 'NHL'));

select pg_notify('pgrst', 'reload schema');


-- ============================================================
-- EPL positional Best Ball config (Aug 2026): nullable — nil means
-- the default XI (1 GK / 3 DEF / 4 MID / 2 FWD / 1 FLEX).
-- ============================================================
alter table bestball_leagues add column if not exists epl_gk_starters int;
alter table bestball_leagues add column if not exists epl_def_starters int;
alter table bestball_leagues add column if not exists epl_mid_starters int;
alter table bestball_leagues add column if not exists epl_fwd_starters int;
alter table bestball_leagues add column if not exists epl_flex_starters int;
select pg_notify('pgrst', 'reload schema');


-- ============================================================
-- CFB Best Ball player pool scope (Aug 2026): nullable —
-- 'power' = ACC/Big Ten/Big 12/SEC + Notre Dame; nil/'all' = all FBS.
-- ============================================================
alter table public.bestball_leagues add column if not exists cfb_pool text;
-- First fantasy day of a league drafted mid-season (NBA/NFL); null = week 1.
alter table public.bestball_leagues add column if not exists starts_on date;
select pg_notify('pgrst', 'reload schema');


-- ============================================================
-- DFS tournament position snapshot (Aug 2026): player_id → slate
-- position, written at entry-submit time (first non-empty snapshot
-- wins, like player_salaries). Settlement of a rolled-over football
-- slate uses this to regenerate bots with exact RB/WR/TE typing —
-- box scores alone can't split those positions.
-- ============================================================
alter table public.dfs_tournaments add column if not exists player_positions jsonb not null default '{}';
select pg_notify('pgrst', 'reload schema');


-- ============================================================
-- DFS window-slate game scope (Aug 2026): persisted at submit so a
-- reconstructed Aft/Night tournament regains its game window — without
-- it the pool resolves to the wrong games and post-lock bot padding
-- finds an empty pool (a "2000-entry" contest showing only the user).
-- ============================================================
alter table public.dfs_tournaments add column if not exists window_game_ids jsonb;
select pg_notify('pgrst', 'reload schema');


-- ============================================================
-- NFL Best Ball Tournament (Sep 2026): one global salary-cap best ball
-- tournament per season (id "bbt-nfl-<season>", client-minted with
-- ignore-duplicates). 2,000 bots live in bot_field jsonb; users hold up
-- to 10 entries. Finalized weekly player points are cached in
-- bbt_week_points so one client scores a week for everyone. Entry fees
-- and payouts flow through fantasy_rr_ledger ('bbt_entry'/'bbt_payout').
-- ============================================================

create table if not exists public.bbt_tournaments (
  id text primary key,
  title text not null,
  season int not null,
  status text not null default 'open' check (status in ('open', 'live', 'settled')),
  lock_time timestamptz,
  bot_field jsonb,
  created_at timestamptz not null default now()
);
alter table public.bbt_tournaments enable row level security;
grant select, insert, update on table public.bbt_tournaments to authenticated, service_role;
create policy bbt_t_select_all on public.bbt_tournaments for select to authenticated using (true);
create policy bbt_t_insert_auth on public.bbt_tournaments for insert to authenticated with check (true);
create policy bbt_t_update_auth on public.bbt_tournaments for update to authenticated using (true);

create table if not exists public.bbt_entries (
  id uuid primary key default gen_random_uuid(),
  tournament_id text not null references public.bbt_tournaments(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  entry_name text not null default '',
  entry_number int not null default 1,
  picks jsonb not null default '[]',
  total_points double precision,
  rank int,
  created_at timestamptz not null default now(),
  unique (tournament_id, user_id, entry_number)
);
alter table public.bbt_entries enable row level security;
grant select, insert, update on table public.bbt_entries to authenticated, service_role;
create policy bbt_e_select_all on public.bbt_entries for select to authenticated using (true);
create policy bbt_e_insert_own on public.bbt_entries for insert to authenticated with check (auth.uid() = user_id);
create policy bbt_e_update_own on public.bbt_entries for update to authenticated using (auth.uid() = user_id);
create index if not exists idx_bbt_entries_tournament on public.bbt_entries (tournament_id);

create table if not exists public.bbt_week_points (
  tournament_id text not null references public.bbt_tournaments(id) on delete cascade,
  week int not null,
  player_points jsonb not null default '{}',
  is_final boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (tournament_id, week)
);
alter table public.bbt_week_points enable row level security;
grant select, insert, update on table public.bbt_week_points to authenticated, service_role;
create policy bbt_w_select_all on public.bbt_week_points for select to authenticated using (true);
create policy bbt_w_insert_auth on public.bbt_week_points for insert to authenticated with check (true);
create policy bbt_w_update_auth on public.bbt_week_points for update to authenticated using (true);

select pg_notify('pgrst', 'reload schema');

-- ---------------------------------------------------------------------------
-- Best Ball weekly scores: scorer-version guard (Sep 2026)
-- Builds before the categorized football parser wrote uncategorized
-- YDS/TD stats and double-scored yardage; any league member on such a
-- build rewrites every member's weekly row when they open the league.
-- Current builds stamp "_V" into each player's stats. Once a row carries
-- a stamp, an unstamped (old-build) write is silently skipped.
-- Oct 2026: versions are compared, not just present/absent. Leagues
-- created after the DraftKings scoring switch stamp _V = 3; a build that
-- predates the switch stamps 2 and would rewrite their rows with the old
-- formulas, so any write with a LOWER version than the stored row is
-- dropped (unstamped = 0, so the original rule still holds).
-- ---------------------------------------------------------------------------
create or replace function public.bb_weekly_scores_version_guard()
returns trigger language plpgsql as $$
declare
  old_v numeric;
  new_v numeric;
begin
  select coalesce(max((e.value->>'_V')::numeric), 0)
    from jsonb_each(coalesce(old.player_stats, '{}'::jsonb)) e where e.value ? '_V'
    into old_v;
  select coalesce(max((e.value->>'_V')::numeric), 0)
    from jsonb_each(coalesce(new.player_stats, '{}'::jsonb)) e where e.value ? '_V'
    into new_v;
  if new_v < old_v then
    return null;   -- keep the newer-scorer row; drop the older build's write
  end if;
  return new;
end;
$$;

drop trigger if exists bb_weekly_scores_version_guard on public.bestball_weekly_scores;
create trigger bb_weekly_scores_version_guard
  before update on public.bestball_weekly_scores
  for each row execute function public.bb_weekly_scores_version_guard();



-- ---------------------------------------------------------------------------
-- App config: server-side switches read by the client with the anon key.
-- `ios_min_version` is the force-update floor — installed builds BELOW this
-- version get the non-dismissable update wall; everything at or above it
-- runs even when the App Store has something newer. Leave it low (or blank)
-- for routine releases; raise it only when an old build must be retired
-- (broken scoring, schema change). Set with:
--   update public.app_config set value = '1.3.6', updated_at = now()
--   where key = 'ios_min_version';
-- ---------------------------------------------------------------------------
create table if not exists public.app_config (
    key text primary key,
    value text not null default '',
    updated_at timestamptz not null default now()
);
alter table public.app_config enable row level security;
grant select on table public.app_config to anon, authenticated;
drop policy if exists "app_config_read" on public.app_config;
create policy "app_config_read" on public.app_config for select using (true);
insert into public.app_config (key, value) values ('ios_min_version', '1.3.5')
on conflict (key) do nothing;


-- ============================================================
-- Push notifications (Sep 2026): one row per APNs device token. The app
-- upserts on sign-in (PushRegistrar); the `send-invite-push` edge function
-- reads them with the service role to push tournament invites.
-- ============================================================

create table if not exists public.device_tokens (
  token text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  platform text not null default 'ios',
  environment text not null default 'production',   -- 'sandbox' for debug builds
  updated_at timestamptz not null default now()
);

create index if not exists idx_device_tokens_user on public.device_tokens (user_id);

alter table public.device_tokens enable row level security;
drop policy if exists device_tokens_select_own on public.device_tokens;
create policy device_tokens_select_own on public.device_tokens for select to authenticated using (auth.uid() = user_id);
drop policy if exists device_tokens_insert_own on public.device_tokens;
create policy device_tokens_insert_own on public.device_tokens for insert to authenticated with check (auth.uid() = user_id);
drop policy if exists device_tokens_update_own on public.device_tokens;
create policy device_tokens_update_own on public.device_tokens for update to authenticated using (auth.uid() = user_id);
drop policy if exists device_tokens_delete_own on public.device_tokens;
create policy device_tokens_delete_own on public.device_tokens for delete to authenticated using (auth.uid() = user_id);

grant select, insert, update, delete on table public.device_tokens to authenticated, service_role;

select pg_notify('pgrst', 'reload schema');


-- ============================================================
-- NCAAB Best Ball (Oct 2026): allow 'NCAAB' as a bestball sport.
-- ============================================================
alter table public.bestball_leagues drop constraint if exists bestball_leagues_sport_check;
alter table public.bestball_leagues add constraint bestball_leagues_sport_check
  check (sport in ('NBA', 'MLB', 'NFL', 'CFB', 'EPL', 'NHL', 'NCAAB'));

select pg_notify('pgrst', 'reload schema');

-- ============================================================
-- DraftKings NBA positions (Best Ball pool). Read by everyone; written only
-- by the refresh-dk-positions edge function (service role).
create table if not exists public.dk_player_positions (
    sport text not null,
    name_key text not null,
    team text not null,
    display_name text not null,
    position text not null,
    dk_group_id bigint not null default 0,
    updated_at timestamptz not null default now(),
    primary key (sport, name_key, team)
);
alter table public.dk_player_positions enable row level security;
grant select on table public.dk_player_positions to anon, authenticated;
grant all on table public.dk_player_positions to service_role;
drop policy if exists "dkpp_select_all" on public.dk_player_positions;
create policy "dkpp_select_all" on public.dk_player_positions for select using (true);


-- Best Ball durable draft clock (20261028060000)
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
-- All members load the same prepared board in one request before their clock
-- runs down. A member can only retrieve their own priority queue.
create or replace function public.get_bestball_draft_board(p_league_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare m uuid; board jsonb; queue text[];
begin
  select id into m from public.bestball_members where league_id=p_league_id and user_id=auth.uid();
  if m is null or auth.uid() is null then raise exception 'Not a member of this draft'; end if;
  select players into board from bestball_draft.bestball_draft_rooms where league_id=p_league_id;
  if board is null then raise exception 'Draft board is not ready'; end if;
  select player_ids into queue from bestball_draft.bestball_draft_queues where member_id=m;
  return jsonb_build_object('players',board,'queue',coalesce(queue,'{}'));
end $$;
revoke all on function public.get_bestball_draft_board(uuid) from public,anon;
grant execute on function public.get_bestball_draft_board(uuid) to authenticated;
select pg_notify('pgrst','reload schema');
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


-- DFS pregame intelligence (20261103010000).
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
-- Client field generation can finish after the lobby has rolled to another
-- slate. Compare NBA classic bot picks with the board that was actually sold.
create or replace function public.guard_nba_classic_bot_board()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.id ~ '^nba-[0-9]{8}-' and not coalesce(new.is_single_game, false)
       and new.id not like '%-sg-%'
       and new.player_salaries is not null and new.player_salaries <> '{}'::jsonb
       and new.bot_field is not null
       and (tg_op = 'INSERT' or new.bot_field is distinct from old.bot_field)
       and exists (
           select 1
           from jsonb_array_elements(new.bot_field) bot
           where jsonb_array_length(bot->'player_ids') is distinct from 8
              or (select count(distinct id) from jsonb_array_elements_text(bot->'player_ids') pick(id)) <> 8
              or exists (
                  select 1 from jsonb_array_elements_text(bot->'player_ids') pick(id)
                  where coalesce((new.player_salaries->>pick.id)::int, 0) <= 0
              )
       ) then
        raise exception 'NBA bot field does not match the frozen contest board: %', new.id
            using errcode = 'check_violation';
    end if;
    return new;
end;
$$;

drop trigger if exists guard_nba_classic_bot_board on public.dfs_tournaments;
create trigger guard_nba_classic_bot_board
before insert or update of bot_field on public.dfs_tournaments
for each row execute function public.guard_nba_classic_bot_board();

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
