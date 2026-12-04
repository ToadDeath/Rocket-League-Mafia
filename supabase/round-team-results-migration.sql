-- Return the team assignments for one specific completed round.
-- This keeps historical round results accurate even after a later round starts.

create or replace function public.get_round_teams(p_round_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_room_id uuid;
  v_players jsonb;
begin
  if v_uid is null then
    raise exception 'Sign in is required';
  end if;

  select room_id into v_room_id
  from public.rounds
  where id = p_round_id;

  if v_room_id is null then
    raise exception 'Round not found';
  end if;

  if not exists (
    select 1
    from public.players
    where room_id = v_room_id
      and user_id = v_uid
  ) then
    raise exception 'You are not a member of this room';
  end if;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', p.id,
      'display_name', p.display_name,
      'rank', p.rocket_league_rank,
      'team_number', tm.team_number,
      'is_me', p.user_id = v_uid
    )
    order by tm.team_number, p.display_name
  ), '[]'::jsonb)
  into v_players
  from public.round_team_members tm
  join public.players p on p.id = tm.player_id
  where tm.round_id = p_round_id;

  return jsonb_build_object('players', v_players);
end;
$$;

revoke all on function public.get_round_teams(uuid) from public, anon;
grant execute on function public.get_round_teams(uuid) to authenticated;
