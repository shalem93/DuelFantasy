-- Jan 1 Grand Tournament. ESPN moved TEX @ WAKE (401874321) to Jan 2.
-- Reopen only the original premature batch. The saved window keeps clients
-- that only fetch the Jan 1 scoreboard from publishing two-game results.
-- Keep lock time, entry count, pregame board, salaries and rosters untouched.
begin;
do $reopen$
declare
    tid constant text := 'cfb-20270101-2000';
    expected constant jsonb := '["401874320","401874342","401874321"]';
    t public.dfs_tournaments;
    ids jsonb;
    batch text;
    n integer;
begin
    select * into strict t from public.dfs_tournaments where id=tid for update;
    if t.window_game_ids = expected then return; end if;
    select jsonb_agg(g->>'id' order by g->>'start') into ids
    from public.dfs_pregame_scopes s, lateral jsonb_array_elements(s.games) g
    where s.tournament_id=tid and s.sport='CFB' and not s.is_single_game;
    if ids is distinct from expected or t.window_game_ids is not null or t.is_settled is not true
        or t.total_entries is distinct from 2000
        or md5(t.bot_field::text) is distinct from 'a600258c6951d9a34b870bf92fd464f3' then
        raise exception 'Unexpected contest or field';
    end if;
    perform 1 from public.dfs_entries where tournament_id=tid for update;
    perform 1 from public.dfs_tournament_results where tournament_id=tid for update;
    select md5(string_agg(id::text,',' order by id)) into batch
    from public.dfs_tournament_results where tournament_id=tid;
    if batch is distinct from '7fd4d8bd54db27bb532f19ed87083f11'
        or (select count(*) from public.dfs_entries where tournament_id=tid) <> 3 then
        raise exception 'Entries or result batch changed';
    end if;

    -- Private snapshot for rollback, outside the exposed API schemas.
    create table dfs_settlement_private.cfb_20270101_premature as
        select (select jsonb_agg(to_jsonb(r)) from public.dfs_tournament_results r
                where r.tournament_id=tid) as results,
               (select jsonb_object_agg(e.id,e.lineup_total_points) from public.dfs_entries e
                where e.tournament_id=tid) as scores;
    revoke all on dfs_settlement_private.cfb_20270101_premature from public, anon, authenticated;

    update public.dfs_tournaments set is_settled=false, window_game_ids=ids where id=tid;
    update public.dfs_entries set lineup_total_points=null where tournament_id=tid;
    delete from public.dfs_tournament_results where tournament_id=tid;
    get diagnostics n = row_count;
    if n <> 1998 then raise exception 'Result batch size changed'; end if;
end
$reopen$;
commit;
