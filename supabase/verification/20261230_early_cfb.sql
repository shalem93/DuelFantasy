-- Expect 1999 saved bots and zero invalid or mismatched lineups.
-- After settlement also expect 1999 archived bots and one archived human.
with t as (select id, is_settled,player_positions p,player_salaries s,bot_field f from public.dfs_tournaments where id='cfb-20261230-early-2000'),
bots as (select b->>'name' as name, array(select jsonb_array_elements_text(b->'player_ids')) as ids from t cross join lateral jsonb_array_elements(t.f) b),
results as (select entry_name as name, lineup_player_ids as ids, is_bot,rank from public.dfs_tournament_results where tournament_id=(select id from t)),
field as (select name,ids,'saved' as src from bots union all select name,ids,'result' from results where is_bot),
audited as (
  select src,name,ids,cardinality(ids)=8 and (select count(distinct x) from unnest(ids) x)=8
      and (select sum((t.s->>x)::integer) from unnest(ids) x)<=50000
      and t.p->>ids[1]='QB' and t.p->>ids[2]='RB' and t.p->>ids[3]='RB'
      and t.p->>ids[4]='WR' and t.p->>ids[5]='WR' and t.p->>ids[6]='WR'
      and t.p->>ids[7] in ('WR','RB','TE') and t.p->>ids[8] in ('QB','RB','WR','TE') as legal
  from field cross join t
)
select (select is_settled from t) as settled,
       (select md5(f::text) from t) as digest,
       count(*) filter(where src='saved') as saved,
       count(*) filter(where src='result') as archived_bots,
       count(*) filter(where legal is not true) as invalid,
       (select count(*) from results where not is_bot) as archived_humans,
       (select count(*) from results r left join bots b using(name) where r.is_bot and r.ids is distinct from b.ids) as mismatched_bots
from audited;
