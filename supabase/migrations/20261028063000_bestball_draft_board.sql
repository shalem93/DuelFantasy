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
