-- Read-only deployment verification. No users, scores or ledger rows are changed.
begin;
set local role postgres;
select '1..1';
do $$
begin
  assert exists(select 1 from information_schema.columns where table_schema='public' and table_name='bestball_leagues' and column_name='playoff_version'), 'Playoff version missing';
  assert exists(select 1 from information_schema.columns where table_schema='public' and table_name='bestball_weekly_scores' and column_name='is_final'), 'Week-final stamp missing';
  assert to_regclass('public.bestball_playoffs') is not null, 'Bracket archive missing';
  assert to_regprocedure('public.refresh_bestball_playoffs(uuid)') is not null, 'Playoff settlement RPC missing';
  assert not has_function_privilege('anon','public.refresh_bestball_playoffs(uuid)','execute'), 'Anonymous settlement access';
  assert not has_schema_privilege('authenticated','bestball_postseason','usage'), 'Private helper schema exposed';
  assert exists(select 1 from information_schema.columns where table_schema='public' and table_name='bestball_playoffs' and column_name='regular_points_winner_id'), 'Points winner missing';
  assert bestball_postseason.regular_prizes(120)=array[15,15], 'Regular award split incorrect';
  assert bestball_postseason.regular_prizes(60)=array[8,7], 'Regular award rounding incorrect';
  assert not has_function_privilege('authenticated','bestball_postseason.award_regular_season(uuid)','execute'), 'Private award writer exposed';
  assert not exists(select 1 from public.bestball_playoffs p join public.bestball_leagues l on l.id=p.league_id where l.status='active' and p.completed_at is null and (p.regular_award_version<>2 or p.regular_points_winner_id is null)), 'Active regular-season award adoption incomplete';
  assert bestball_postseason.prizes(3000)=array[1125,675,450], '75% playoff split incorrect';
  assert bestball_postseason.prizes(60)=array[23,13,9], 'Whole-RR rounding incorrect';
  assert exists(select 1 from pg_trigger where tgname='bb_validate_playoff_award' and not tgisinternal), 'Award protection missing';
  assert exists(select 1 from pg_trigger where tgname='bb_preserve_playoff_final_rank' and not tgisinternal), 'Final standings protection missing';
  assert not exists(select 1 from public.bestball_leagues where status<>'completed' and max_members>=4 and playoff_version=0
    and scoring_start_week<=total_weeks-case when max_members>=14 then 3 else 2 end), 'Eligible active league missing playoffs';
end $$;
select 'ok 1 - deployed Best Ball playoff schema, permissions, rounding, guards and active-league adoption';
rollback;
