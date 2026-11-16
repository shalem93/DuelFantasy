-- Repair one archived NBA tournament whose bot field was drafted from a
-- different slate. The compressed rows are eight indexes per bot into the
-- frozen pregame board sorted by player ID (C collation), in the saved bot
-- order. They were drafted with the native generator using only the saved
-- board and pre-tip signals. Fantasy points are from the five final ESPN
-- summaries, parsed separately by the native NBA scoring provider.
do $repair$
declare
    tid constant text := 'nba-20261114-2000';
    game_ids constant text[] := array['401909980','401909981','401909982','401909983','401909984'];
    -- Eight unsigned player indexes per bot (base64).
    replacement bytea := decode($lineups$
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
RxETHJwTcnghK4h/qU1nCAucT06rjTtPR6wzNqmhPwyYEwgxRU4GNhl6Ck9OPztnGX+sRZw1mxkKenIrTj87M3gTZ3ocqzEGIYMu
GY2pZydHKwwcmRM2Jxmsh2c1E6xPCpwZenoQZxkNS0CANX8/DIscCkqcAaw7i382KzVjZzNKjQyrqX8BciEcCiehNTY7i1cMTyuN
TCcLPwgcV6sTOyp1DIapP2dyi6t4ekURZ1oLgzsMNX82CiqZhk8rrAEIGxBnf40BEy6YrHgIRU5neAs/CUuZMhMzMDU/DDWpNmeL
Iy4hNaygcjAAhoecE6xPCgFnDJwRiDuCjXgNTqknLg0Bb3o1AawzGalnnKl/mwwhATM/qaxnO4sRMwypTQFPeBOHK4OrNgohfwFH
nJk2hhlFow8rEJuGRxMzIakyowgZETM2NalyMxkBZy6ZTmeGWmMuh5k1IzaLiIYhKzUTJwd/AasrEzsZeJk/HCuhHS6LfzshqaGj
hgqsh0+DEwFyR38IjUt/cicLrGccmQE2Z4s1BgyhASc7R40zRZljMTYLqQg1NQFyeIt/ZzYrNT9qi1eHMDWIBi6LmTscRX8xGYsc
Wj+ZP2cniys7epkyZ3IkiIdLK5kROxlXPQirHU0LR6lPDTWNPwohEzsuqRE7ZxkcNjCDIxNnIZxPq3pjmxl4qS6HHI0TSpirLktX
ATGGGakMejUBOwYwEAwzqwERBgoch0CNNQYzeINyhytOcjMZEWchK5lNcjCseEWcqycLWkuHU05/ZwoZNYejqzUBCAupSkCZq3JP
eECGDDV/ZzshARMoRROsNjA/MydFqwYzWjIZMKkBBi4hETN6mQE7CgcrNmcyqYhnixGHhkUQAQp4TmeGjasxMyE/EzA1mRMzG0yG
q6sTAXJ4nE+ZNT8BLioTMyuDmQELMBEIZ3p/OzZ4nBETRQETT4IEhjBLmSc2IawBEyusATMZHEo2qRM7eA1vAQsrqYcuMBxAABwB
Y3J4MmdLeqtnLgp9AUcrqR0MMKw7nDVMrHgHAYcTqZkTTyGrZ5ipqzs2KhwKiCuprAgLSydAmX82OwoRZ0s1YzszGUujcpwBEyd4
SztyTgE2MSF/GUucPzYZMEtnrEtvAXhpfYchK387TySpLoacI2daIYguS5k/BjMqf4cBMpmsDIupO0tLjaxnDaEQETVOAUohmYYw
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
DSsTrE+LnHIz
$lineups$, 'base64');
    points jsonb := $scores${"nba-2528210":0,"nba-2595516":40.25,"nba-2596112":5.75,"nba-2990962":3.5,"nba-2990984":27,"nba-2995706":36.75,"nba-3032976":21,"nba-3032977":72,"nba-3059319":18,"nba-3064290":23.25,"nba-3064482":19.5,"nba-3064514":40,"nba-3112335":57,"nba-3135046":6,"nba-3136196":11.25,"nba-3138160":31.5,"nba-3138196":23.75,"nba-3150844":24,"nba-3157465":13.75,"nba-3442":0,"nba-3899664":15.25,"nba-3907823":4.75,"nba-3908845":16.75,"nba-3934723":39.25,"nba-3936299":47.25,"nba-3978":14.75,"nba-4065813":0,"nba-4066261":42.25,"nba-4066328":0,"nba-4066372":43,"nba-4066650":20.5,"nba-4066993":0,"nba-4277813":14,"nba-4277848":17.25,"nba-4277956":24,"nba-4278049":15.25,"nba-4278053":41,"nba-4278076":0,"nba-4278078":17.75,"nba-4278104":0,"nba-4278562":23.25,"nba-4278594":23.75,"nba-4395626":25,"nba-4395628":38.5,"nba-4397002":34,"nba-4397136":32.5,"nba-4397449":1.5,"nba-4397882":5.5,"nba-4431671":38.75,"nba-4431687":28.25,"nba-4431690":0,"nba-4431767":37.75,"nba-4431772":24.25,"nba-4431786":0,"nba-4432107":0,"nba-4432166":55.25,"nba-4432194":39.75,"nba-4432247":2,"nba-4432810":18.25,"nba-4432816":47.5,"nba-4432822":23.75,"nba-4432847":19.5,"nba-4433083":34.25,"nba-4433247":20.75,"nba-4565698":0,"nba-4576087":0,"nba-4592427":8,"nba-4592492":16.75,"nba-4592979":0,"nba-4593125":14,"nba-4594326":18.5,"nba-4595400":19,"nba-4600663":0,"nba-4683742":0,"nba-4683747":29.5,"nba-4683750":0,"nba-4683771":20.75,"nba-4683934":0,"nba-4684742":34.5,"nba-4684806":33.25,"nba-4687718":-0.5,"nba-4698719":7.75,"nba-4701208":0,"nba-4701233":30.75,"nba-4702134":28,"nba-4702177":3.5,"nba-4703115":20.5,"nba-4711294":32.25,"nba-4712862":0,"nba-4712896":34.75,"nba-4781746":32,"nba-4837356":1.5,"nba-4869780":26.25,"nba-4871145":28,"nba-4873153":8.5,"nba-4895758":0,"nba-4896372":7.5,"nba-4903027":54.5,"nba-4997528":10.25,"nba-4997530":0,"nba-4997538":12.75,"nba-5023693":57.25,"nba-5037873":2,"nba-5041935":39.5,"nba-5041939":37.5,"nba-5041951":27.5,"nba-5044385":22.25,"nba-5061585":0,"nba-5061589":22,"nba-5101761":14.75,"nba-5105550":3.5,"nba-5105806":0,"nba-5106040":0,"nba-5107157":18,"nba-5107173":26.5,"nba-5107199":22.75,"nba-5107818":1.25,"nba-5112087":11,"nba-5144091":32,"nba-5157587":0,"nba-5170947":0,"nba-5174655":9.25,"nba-5175643":15.25,"nba-5177362":2,"nba-5211175":10,"nba-5231919":2.5,"nba-5242496":1.25,"nba-5279130":16.75,"nba-5279133":10.25,"nba-6442":60,"nba-6475":38.25}$scores$::jsonb;
    t public.dfs_tournaments%rowtype;
    board jsonb;
    bot jsonb;
    picks jsonb;
    new_field jsonb := '[]';
    ids text[];
    names text[];
    salaries jsonb;
    spend integer;
    i integer := 0;
    updated_count integer;
begin
    select * into t from public.dfs_tournaments where id=tid for update;
    if not found then return; end if; -- Empty development database.
    if not t.is_settled or t.is_single_game is distinct from false or t.total_entries <> 2000
       or md5(t.player_salaries::text) is distinct from 'b070ac7b7730401026f195d0c5ff0b11'
       or md5(t.bot_field::text) is distinct from 'c4552f0ec1d7fbee4b57e8b123ca4234'
       or length(replacement) <> 1998*8
       or (select md5(string_agg(id::text||':'||rank::text||':'||total_points::text||':'||rr_delta::text,',' order by id))
           from public.dfs_tournament_results where tournament_id=tid) is distinct from '0bcbbf8e1c5953f7743f82452202e4b0'
       or (select count(*) from public.dfs_entries where tournament_id=tid) <> 2 then
        raise exception 'Nov. 14 NBA repair aborted: expected contest snapshot has changed';
    end if;

    select jsonb_agg(p order by (p->>'id') collate "C") into board
    from public.dfs_pregame_scopes s cross join lateral jsonb_array_elements(s.players) p
    where s.tournament_id=tid;
    if jsonb_array_length(board) is distinct from 173
       or (select count(distinct p->>'id') from jsonb_array_elements(board) p) <> 173
       or exists (select 1 from jsonb_array_elements(board) p
                  where not ((p->>'game_id') = any(game_ids))
                     or (t.player_salaries->>(p->>'id'))::int is distinct from (p->>'salary')::int)
       or exists (select 1 from public.dfs_entries e
                  where e.tournament_id=tid and not exists (
                    select 1 from public.dfs_tournament_results r where r.tournament_id=tid and not r.is_bot
                      and r.user_id=e.user_id and r.lineup_player_ids=e.lineup_player_ids
                      and r.player_salaries=e.lineup_player_salaries)) then
        raise exception 'Nov. 14 NBA repair aborted: frozen board or human entries do not match';
    end if;

    create temporary table nba_nov14_scores (
        entry_name text primary key, ids text[] not null, names text[] not null,
        salaries jsonb not null, player_points jsonb, score double precision
    ) on commit drop;
    for bot in select value from jsonb_array_elements(t.bot_field) with ordinality order by ordinality loop
        select jsonb_agg(board->get_byte(replacement, i*8+slot) order by slot) into picks from generate_series(0,7) slot;
        select array_agg(p->>'id' order by n), array_agg(p->>'name' order by n),
               jsonb_object_agg(p->>'id', (p->>'salary')::int), sum((p->>'salary')::int)
        into ids, names, salaries, spend from jsonb_array_elements(picks) with ordinality as x(p,n);
        if (select count(distinct id) from unnest(ids) id) <> 8 or spend > 50000 then
            raise exception 'Nov. 14 NBA repair aborted: replacement bot is not legal';
        end if;
        insert into nba_nov14_scores(entry_name,ids,names,salaries) values (bot->>'name',ids,names,salaries);
        i := i + 1;
    end loop;
    if i <> 1998 then raise exception 'Nov. 14 NBA repair aborted: wrong bot count'; end if;

    -- Preserve human picks, IDs, names and salaries verbatim; score them
    -- again along with the replacement bots and apply the existing 2K curve.
    insert into nba_nov14_scores(entry_name,ids,names,salaries)
    select entry_name,lineup_player_ids,lineup_player_names,player_salaries
    from public.dfs_tournament_results where tournament_id=tid and not is_bot;
    update nba_nov14_scores s set (player_points,score) = (
        select jsonb_object_agg(p, coalesce((points->>p)::double precision,0)),
               sum(coalesce((points->>p)::double precision,0)) from unnest(s.ids) p
    );
    if exists (select 1 from nba_nov14_scores where score <= 0) then
        raise exception 'Nov. 14 NBA repair aborted: score coverage is incomplete';
    end if;

    with ranked as (
        select *, rank() over (order by score desc)::int as place,
                  count(*) over (partition by score)::int as tied from nba_nov14_scores
    )
    update public.dfs_tournament_results r
    set lineup_player_ids=s.ids, lineup_player_names=s.names, player_salaries=s.salaries,
        player_points=s.player_points, total_points=s.score, rank=s.place,
        rr_delta=case when r.is_bot then 0 else (select sum(
            case when n=1 then 1000 when n=2 then 700 when n=3 then 500 when n=4 then 350
                 when n=5 then 280 when n=6 then 220 when n=7 then 180 when n=8 then 150
                 when n<=10 then 130 when n<=15 then 100 when n<=20 then 80 when n<=30 then 65
                 when n<=45 then 55 when n<=72 then 45 when n<=108 then 35 when n<=162 then 30
                 when n<=252 then 25 when n<=423 then 20 else -10 end
        )::int / s.tied from generate_series(s.place,s.place+s.tied-1) n) end
    from ranked s where r.tournament_id=tid and r.entry_name=s.entry_name;
    get diagnostics updated_count = row_count;
    if updated_count <> 2000 then raise exception 'Nov. 14 NBA repair aborted: wrong results count'; end if;

    select jsonb_agg(jsonb_build_object('name', s.entry_name, 'player_ids', s.ids, 'player_salaries', s.salaries) order by b.n)
    into new_field from jsonb_array_elements(t.bot_field) with ordinality b(j,n)
    join nba_nov14_scores s on s.entry_name=b.j->>'name';
    update public.dfs_tournaments set bot_field=new_field, window_game_ids=to_jsonb(game_ids) where id=tid;
end;
$repair$;
