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
