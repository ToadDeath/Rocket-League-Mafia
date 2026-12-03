-- Matchmaking variety and team roster display.
-- Run once in the Supabase SQL Editor after the existing rank migrations.
-- Generates 300 rank-aware team candidates and heavily penalizes recent teammate repeats.
create or replace function public.start_round(p_room_code text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.rooms%rowtype;
  v_round public.rounds%rowtype;
  v_count integer;
  v_imposters integer;
  v_teammates integer;
  v_task_ids uuid[];
  v_team_tasks integer;
  v_imp_tasks integer;
  v_player record;
  v_task_id uuid;
  v_task_points integer;
  v_used_task_ids uuid[] := '{}'::uuid[];
  v_best_teams jsonb;
  v_candidate jsonb;
  v_candidate_score numeric;
  v_best_score numeric := null;
  v_attempt integer;
  v_rank_imbalance integer;
  v_repeat_penalty integer;
begin
  if v_uid is null then raise exception 'Sign in is required'; end if;

  select * into v_room
  from public.rooms
  where code = upper(trim(p_room_code))
  for update;
  if not found then raise exception 'Room not found'; end if;

  update public.players
  set last_seen_at = now()
  where room_id = v_room.id
    and user_id = v_uid
    and left_at is null;
  if not found then raise exception 'You are not an active member of this room'; end if;

  if exists (
    select 1 from public.rounds
    where room_id = v_room.id and status <> 'completed'
  ) then
    raise exception 'The previous round is not finished';
  end if;

  select count(*) into v_count
  from public.players
  where room_id = v_room.id
    and left_at is null
    and last_seen_at > now() - interval '90 seconds';

  v_imposters := greatest(1, coalesce((v_room.settings->>'imposter_count')::integer, 1));
  v_teammates := v_count - v_imposters;
  if v_count < 3 then raise exception 'At least 3 active players are needed to start'; end if;
  if v_imposters >= v_count then raise exception 'There must be at least one teammate'; end if;

  if v_room.settings ? 'selected_task_ids' then
    select coalesce(array_agg(value::uuid), '{}'::uuid[])
    into v_task_ids
    from jsonb_array_elements_text(v_room.settings->'selected_task_ids');
  else
    select coalesce(array_agg(id), '{}'::uuid[])
    into v_task_ids
    from public.tasks where active;
  end if;

  select count(*) into v_team_tasks
  from public.tasks where active and role = 'teammate' and id = any(v_task_ids);
  select count(*) into v_imp_tasks
  from public.tasks where active and role = 'imposter' and id = any(v_task_ids);

  if v_team_tasks < v_teammates then
    raise exception 'You need at least % selected teammate tasks for this round. Currently selected: %.',
      v_teammates, v_team_tasks;
  end if;
  if v_imp_tasks < v_imposters then
    raise exception 'You need at least % selected imposter tasks for this round. Currently selected: %.',
      v_imposters, v_imp_tasks;
  end if;

  insert into public.rounds(room_id, round_number, status)
  select v_room.id, coalesce(max(round_number), 0) + 1, 'playing'
  from public.rounds
  where room_id = v_room.id
  returning * into v_round;

  -- Search many rank-balanced candidate splits and favor players who have
  -- not recently shared a team. Recent rounds carry the strongest penalty.
  for v_attempt in 1..300 loop
    with shuffled as (
      select p.id,public.rl_rank_score(p.rocket_league_rank) rank_score,
        row_number() over(order by random()) rn
      from public.players p
      where p.room_id=v_room.id and p.left_at is null
        and p.last_seen_at>now()-interval '90 seconds'
    ), candidate as (
      select id,rank_score,case when mod(rn,2)=1 then 1 else 2 end team_number
      from shuffled
    ), totals as (
      select abs(coalesce(sum(rank_score) filter(where team_number=1),0)
        -coalesce(sum(rank_score) filter(where team_number=2),0)) rank_gap,
        jsonb_object_agg(id::text,team_number) team_map
      from candidate
    ), recent_rounds as (
      select id,row_number() over(order by round_number desc) age
      from public.rounds where room_id=v_room.id and status='completed'
      order by round_number desc limit 6
    ), repeated_pairs as (
      select coalesce(sum(7-rr.age),0)::integer repeat_count
      from candidate a
      join candidate b on a.team_number=b.team_number and a.id<b.id
      join public.round_team_members old_a on old_a.player_id=a.id
      join public.round_team_members old_b on old_b.round_id=old_a.round_id
        and old_b.player_id=b.id and old_b.team_number=old_a.team_number
      join recent_rounds rr on rr.id=old_a.round_id
    )
    select totals.team_map,totals.rank_gap,repeated_pairs.repeat_count
    into v_candidate,v_rank_imbalance,v_repeat_penalty
    from totals cross join repeated_pairs;

    v_candidate_score := (v_repeat_penalty*100)::numeric
      + (v_rank_imbalance*3)::numeric;
    if v_best_score is null or v_candidate_score<v_best_score then
      v_best_score:=v_candidate_score;
      v_best_teams:=v_candidate;
    end if;
  end loop;

  insert into public.round_team_members(round_id,player_id,team_number)
  select v_round.id,key::uuid,value::smallint
  from jsonb_each_text(v_best_teams);

  v_used_task_ids := '{}'::uuid[];
  for v_player in
    with shuffled as (
      select p.id as player_id,public.rl_rank_score(p.rocket_league_rank) as strength,
        row_number() over(order by random()) as rn
      from public.players p where p.room_id=v_room.id and p.left_at is null
        and p.last_seen_at>now()-interval '90 seconds'
    ), role_assignments as (
      select player_id,strength,case when rn<=v_imposters then 'imposter' else 'teammate' end as role
      from shuffled
    )
    select player_id,strength,role from role_assignments order by role,strength,random()
  loop
    select t.id,t.difficulty_points into v_task_id,v_task_points
    from public.tasks t where t.active and t.id=any(v_task_ids) and t.role=v_player.role
      and t.min_rank_score<=v_player.strength and not (t.id=any(v_used_task_ids))
    order by random() limit 1;
    if v_task_id is null then
      raise exception 'No unused selected task is eligible for a player rank. The host needs more eligible tasks in the rotation.';
    end if;
    insert into public.assignments(round_id,player_id,role,task_id,assigned_task_points)
    values(v_round.id,v_player.player_id,v_player.role,v_task_id,v_task_points);
    v_used_task_ids:=array_append(v_used_task_ids,v_task_id);
    v_task_id:=null;
  end loop;

  update public.rounds set imposter_player_id = (
    select player_id from public.assignments
    where round_id = v_round.id and role = 'imposter'
    order by random() limit 1
  ) where id = v_round.id;

  update public.rooms set status = 'playing' where id = v_room.id;
  return jsonb_build_object(
    'round_id', v_round.id,
    'round_number', v_round.round_number,
    'players_in_round', v_count
  );
end;
$$;
