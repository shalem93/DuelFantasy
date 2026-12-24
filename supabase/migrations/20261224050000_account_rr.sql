-- Home, Profile and the web client read the same account-scoped snapshot.
-- Only the signed-in owner's summary can be refreshed. No result or ledger
-- mutation, client-supplied totals or arbitrary target user IDs.
create or replace function public.my_rr_breakdown(
  p_sync_profile boolean default false,
  p_include_history boolean default false
) returns jsonb
language plpgsql security invoker set search_path = ''
as $$
declare
  viewer uuid := auth.uid();
  snapshot jsonb;
begin
  if viewer is null then raise exception 'Sign in required' using errcode='42501'; end if;
  if p_sync_profile then
    -- Serialize updates by this user's devices before taking the read snapshot.
    perform 1 from public.profiles where id=viewer for update;
  end if;

  with submitted as (
    select tournament_id, lineup_player_ids,
           array_agg(distinct coalesce(lineup_number,1) order by coalesce(lineup_number,1)) as slots
    from public.dfs_entries where user_id=viewer
    group by tournament_id, lineup_player_ids
  ), owned as (
    select r.id,r.tournament_id as tid,r.lineup_player_ids,r.created_at,r.rr_delta,
           r.rank,r.total_points,
           substring(r.entry_name from '#[[:space:]]*([0-9]{1,2})[[:space:]]*$')::int as named_slot,
           substring(r.entry_name from '[(]([0-9]{1,2})[)][[:space:]]*$')::int as legacy_slot,
           r.tournament_id ~ '^(cfb-playoffs-|nba-playoffs-|mlb-postseason-|world-cup-|survivor-|masters-|pga-championship-|us-open-|the-open-|(us_open|wimbledon|french_open|australian_open)-(atp|wta)-)' as fantasy
    from public.dfs_tournament_results r
    where r.user_id=viewer and not r.is_bot and strpos(r.tournament_id,'#group-')=0
  ), matched as (
    select o.*, s.slots,
      -- A unique submitted roster is stronger evidence than its display name.
      -- Identical submissions in different slots must still score separately.
      case when o.fantasy then 1
           when cardinality(s.slots)=1 then s.slots[1]
           when o.named_slot between 1 and 20 then o.named_slot
           when o.legacy_slot between 1 and 20 then o.legacy_slot
           else 1 end as slot
    from owned o left join submitted s on s.tournament_id=o.tid and s.lineup_player_ids=o.lineup_player_ids
  ), latest as (
    select distinct on (tid,slot) id,tid,slot,rank,total_points,rr_delta,created_at,fantasy
    from matched
    order by tid,slot,(slots is not null) desc,created_at desc nulls last,id
  ), finals as (
    select l.*,t.title,t.total_entries,coalesce(t.lock_time,l.created_at) as played
    from latest l left join public.dfs_tournaments t on t.id=l.tid
    where not l.fantasy and t.is_settled is not false and (t.lock_time is null or t.lock_time<=now())
  ), totals as (
    select
      (select coalesce(sum(rr_delta),0) from public.pickem_picks where user_id=viewer and result is not null) as pickem,
      (select coalesce(sum(rr_delta),0) from finals) as dfs,
      (select count(*) from finals) as dfs_count,
      (select coalesce(sum(rr_delta),0) from latest where fantasy) +
      (select coalesce(sum(l.rr_delta),0) from public.fantasy_rr_ledger l
       where l.user_id=viewer and (l.kind like 'bestball%' or l.kind like 'survivor%')
       and (l.kind <> 'bestball_entry' or exists (
         select 1 from public.bestball_leagues b where b.id::text=l.ref_id and b.status='completed'
       ))) as fantasy
  )
  select jsonb_build_object('user_id',viewer,'pickem',pickem,'dfs',dfs,'fantasy',fantasy,
           'total',3000+pickem+dfs+fantasy,'dfs_count',dfs_count)
    || case when p_include_history then jsonb_build_object('history',(
      -- The display cap never limits the account totals.
      select coalesce(jsonb_agg(jsonb_build_object(
          'id',id,'tid',tid,'slot',slot,'title',title,'entries',total_entries,
          'played',extract(epoch from played),'rank',rank,'points',total_points,'rr',rr_delta
        ) order by played desc nulls last,tid,slot),'[]'::jsonb)
      from (select * from finals order by played desc nulls last,tid,slot limit 5000) h
    )) else '{}'::jsonb end into snapshot from totals;

  if p_sync_profile then
    update public.profiles set rr_score=(snapshot->>'total')::int
    where id=viewer and rr_score is distinct from (snapshot->>'total')::int;
  end if;
  return snapshot;
end;
$$;
revoke all on function public.my_rr_breakdown(boolean,boolean) from public,anon;
grant execute on function public.my_rr_breakdown(boolean,boolean) to authenticated;
