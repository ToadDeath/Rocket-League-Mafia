-- Shared role task pool, role-sensitive rewards, and live lobby task visibility.
-- Run after the existing rank and matchmaking migrations. Safe to rerun.

begin;

alter table public.tasks
  add column if not exists teammate_difficulty_points integer not null default 3,
  add column if not exists imposter_difficulty_points integer not null default 3;

update public.tasks
set teammate_difficulty_points = case task_text
  when 'Get MVP' then 4 when 'Get 2 assists' then 4
  when 'Score at least 1 goal' then 2 when 'Get at least 3 saves' then 2
  when 'Get 5 shots on goal' then 2 when 'Score the first goal' then 4
  when 'Score a pinch goal' then 5 when 'Score an aerial goal' then 3
  when 'Score a flick goal' then 4 when 'Force the game into Overtime' then 3
  when 'Do not score a goal' then 3 when 'Score an own goal' then 5
  when 'Finish with no more than 3 shots' then 3 when 'Get demoed at least 2 times' then 3
  when 'Finish with no more than 1 save' then 3 when 'Allow the opposing team to score first' then 3
  when 'Get at least 3 demos' then 4 when 'Score a ceiling shot' then 5 else 3 end,
imposter_difficulty_points = case task_text
  when 'Get MVP' then 5 when 'Get 2 assists' then 5
  when 'Score at least 1 goal' then 4 when 'Get at least 3 saves' then 3
  when 'Get 5 shots on goal' then 3 when 'Score the first goal' then 5
  when 'Score a pinch goal' then 5 when 'Score an aerial goal' then 4
  when 'Score a flick goal' then 5 when 'Force the game into Overtime' then 3
  when 'Do not score a goal' then 2 when 'Score an own goal' then 3
  when 'Finish with no more than 3 shots' then 3 when 'Get demoed at least 2 times' then 3
  when 'Finish with no more than 1 save' then 3 when 'Allow the opposing team to score first' then 3
  when 'Get at least 3 demos' then 4 when 'Score a ceiling shot' then 5 else 3 end;

update public.tasks
set difficulty_points = case when role='teammate'
  then teammate_difficulty_points else imposter_difficulty_points end;

create or replace function public.get_lobby_tasks(p_room_code text)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,auth as $$
declare v_room public.rooms%rowtype; v_selected_ids uuid[]; v_tasks jsonb;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  select * into v_room from public.rooms where code=upper(trim(p_room_code));
  if not found then raise exception 'Room not found'; end if;
  if v_room.status<>'waiting' then raise exception 'The task list is only available in the lobby'; end if;
  if not exists(select 1 from public.players where room_id=v_room.id and user_id=auth.uid() and left_at is null) then
    raise exception 'You must be in this lobby to view its tasks';
  end if;
  if v_room.settings ? 'selected_task_ids' then
    select coalesce(array_agg(value::uuid),'{}'::uuid[]) into v_selected_ids
    from jsonb_array_elements_text(v_room.settings->'selected_task_ids');
  else
    select coalesce(array_agg(id),'{}'::uuid[]) into v_selected_ids from public.tasks where active;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',t.id,'role',t.role,'task_text',t.task_text,'min_rank_score',t.min_rank_score,
    'difficulty_points',t.difficulty_points,
    'teammate_difficulty_points',t.teammate_difficulty_points,
    'imposter_difficulty_points',t.imposter_difficulty_points,
    'task_scope',t.task_scope,'selected',t.id=any(v_selected_ids)
  ) order by t.role,t.task_text),'[]'::jsonb)
  into v_tasks from public.tasks t where t.active;
  return jsonb_build_object('tasks',v_tasks,
    'shared_task_pool',coalesce((v_room.settings->>'shared_task_pool')::boolean,false));
end; $$;

create or replace function public.save_task_selection(p_room_code text,p_task_ids uuid[])
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,auth as $$
declare v_room public.rooms%rowtype; v_ids uuid[]; v_valid_count integer;
  v_team_count integer; v_imp_count integer; v_shared boolean;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  select * into v_room from public.rooms where code=upper(trim(p_room_code)) for update;
  if not found then raise exception 'Room not found'; end if;
  if v_room.created_by<>auth.uid() then raise exception 'Only the host can manage tasks'; end if;
  if v_room.status<>'waiting' then raise exception 'Task selection is locked after the game starts'; end if;
  select coalesce(array_agg(distinct id),'{}'::uuid[]) into v_ids
  from unnest(coalesce(p_task_ids,'{}'::uuid[])) requested(id);
  select count(*) into v_valid_count from public.tasks where active and id=any(v_ids);
  if v_valid_count<>cardinality(v_ids) then raise exception 'One or more selected tasks are no longer available'; end if;
  select count(*) into v_team_count from public.tasks where active and role='teammate' and id=any(v_ids);
  select count(*) into v_imp_count from public.tasks where active and role='imposter' and id=any(v_ids);
  v_shared:=coalesce((v_room.settings->>'shared_task_pool')::boolean,false);
  if v_shared then
    if cardinality(v_ids)=0 then raise exception 'Select at least one task for the shared task pool'; end if;
  elsif v_team_count=0 or v_imp_count=0 then
    raise exception 'Select at least one task for both roles';
  end if;
  update public.rooms set settings=settings||jsonb_build_object('selected_task_ids',to_jsonb(v_ids))
  where id=v_room.id;
  return jsonb_build_object('saved',true,'teammate_tasks',v_team_count,'imposter_tasks',v_imp_count,'shared_task_pool',v_shared);
end; $$;

create or replace function public.save_shared_task_pool(p_room_code text,p_enabled boolean)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,auth as $$
declare v_room public.rooms%rowtype; v_ids uuid[]; v_team_count integer; v_imp_count integer;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  select * into v_room from public.rooms where code=upper(trim(p_room_code)) for update;
  if not found then raise exception 'Room not found'; end if;
  if v_room.created_by<>auth.uid() then raise exception 'Only the host can change this setting'; end if;
  if v_room.status<>'waiting' then raise exception 'Task settings are locked after the game starts'; end if;
  if not coalesce(p_enabled,false) then
    if v_room.settings ? 'selected_task_ids' then
      select coalesce(array_agg(value::uuid),'{}'::uuid[]) into v_ids
      from jsonb_array_elements_text(v_room.settings->'selected_task_ids');
    else
      select coalesce(array_agg(id),'{}'::uuid[]) into v_ids from public.tasks where active;
    end if;
    select count(*) into v_team_count from public.tasks where active and role='teammate' and id=any(v_ids);
    select count(*) into v_imp_count from public.tasks where active and role='imposter' and id=any(v_ids);
    if v_team_count=0 or v_imp_count=0 then
      raise exception 'Select at least one task from each role before turning off the shared task pool';
    end if;
  end if;
  update public.rooms set settings=settings||jsonb_build_object('shared_task_pool',coalesce(p_enabled,false))
  where id=v_room.id;
  return jsonb_build_object('saved',true,'shared_task_pool',coalesce(p_enabled,false));
end; $$;

create or replace function public.start_round(p_room_code text)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,auth as $$
declare
  v_uid uuid:=auth.uid(); v_room public.rooms%rowtype; v_round public.rounds%rowtype;
  v_count integer; v_imposters integer; v_task_ids uuid[]; v_shared boolean;
  v_available_count integer; v_player record; v_task_id uuid; v_task_points integer;
  v_used_task_ids uuid[]:='{}'::uuid[]; v_best_teams jsonb; v_candidate jsonb;
  v_candidate_score numeric; v_best_score numeric:=null; v_attempt integer;
  v_rank_imbalance integer; v_repeat_penalty integer;
begin
  if v_uid is null then raise exception 'Sign in is required'; end if;
  select * into v_room from public.rooms where code=upper(trim(p_room_code)) for update;
  if not found then raise exception 'Room not found'; end if;
  update public.players set last_seen_at=now()
  where room_id=v_room.id and user_id=v_uid and left_at is null;
  if not found then raise exception 'You are not an active member of this room'; end if;
  if exists(select 1 from public.rounds where room_id=v_room.id and status<>'completed') then
    raise exception 'The previous round is not finished';
  end if;
  select count(*) into v_count from public.players
  where room_id=v_room.id and left_at is null and last_seen_at>now()-interval '90 seconds';
  v_imposters:=greatest(1,coalesce((v_room.settings->>'imposter_count')::integer,1));
  if v_count<3 then raise exception 'At least 3 active players are needed to start'; end if;
  if v_imposters>=v_count then raise exception 'There must be at least one teammate'; end if;
  v_shared:=coalesce((v_room.settings->>'shared_task_pool')::boolean,false);
  if v_room.settings ? 'selected_task_ids' then
    select coalesce(array_agg(value::uuid),'{}'::uuid[]) into v_task_ids
    from jsonb_array_elements_text(v_room.settings->'selected_task_ids');
  else
    select coalesce(array_agg(id),'{}'::uuid[]) into v_task_ids from public.tasks where active;
  end if;
  select count(*) into v_available_count from public.tasks where active and id=any(v_task_ids);
  if v_available_count<v_count then
    raise exception 'There are % selected tasks for % players. Add more tasks to the rotation.',v_available_count,v_count;
  end if;

  insert into public.rounds(room_id,round_number,status)
  select v_room.id,coalesce(max(round_number),0)+1,'playing' from public.rounds
  where room_id=v_room.id returning * into v_round;

  for v_attempt in 1..300 loop
    with shuffled as (
      select p.id,public.rl_rank_score(p.rocket_league_rank) rank_score,
        row_number() over(order by random()) rn
      from public.players p where p.room_id=v_room.id and p.left_at is null
        and p.last_seen_at>now()-interval '90 seconds'
    ), candidate as (
      select id,rank_score,case when mod(rn,2)=1 then 1 else 2 end team_number from shuffled
    ), totals as (
      select abs(coalesce(sum(rank_score) filter(where team_number=1),0)-
        coalesce(sum(rank_score) filter(where team_number=2),0)) rank_gap,
        jsonb_object_agg(id::text,team_number) team_map from candidate
    ), recent_rounds as (
      select id,row_number() over(order by round_number desc) age from public.rounds
      where room_id=v_room.id and status='completed' order by round_number desc limit 6
    ), repeated_pairs as (
      select coalesce(sum(7-rr.age),0)::integer repeat_count from candidate a
      join candidate b on a.team_number=b.team_number and a.id<b.id
      join public.round_team_members old_a on old_a.player_id=a.id
      join public.round_team_members old_b on old_b.round_id=old_a.round_id
        and old_b.player_id=b.id and old_b.team_number=old_a.team_number
      join recent_rounds rr on rr.id=old_a.round_id
    )
    select totals.team_map,totals.rank_gap,repeated_pairs.repeat_count
    into v_candidate,v_rank_imbalance,v_repeat_penalty
    from totals cross join repeated_pairs;
    v_candidate_score:=(v_repeat_penalty*100)::numeric+(v_rank_imbalance*3)::numeric;
    if v_best_score is null or v_candidate_score<v_best_score then
      v_best_score:=v_candidate_score; v_best_teams:=v_candidate;
    end if;
  end loop;

  insert into public.round_team_members(round_id,player_id,team_number)
  select v_round.id,key::uuid,value::smallint from jsonb_each_text(v_best_teams);

  -- Assign the least flexible rank/role combinations first.
  for v_player in
    with shuffled as (
      select p.id player_id,public.rl_rank_score(p.rocket_league_rank) strength,
        row_number() over(order by random()) rn
      from public.players p where p.room_id=v_room.id and p.left_at is null
        and p.last_seen_at>now()-interval '90 seconds'
    ), role_assignments as (
      select player_id,strength,case when rn<=v_imposters then 'imposter' else 'teammate' end role
      from shuffled
    )
    select ra.player_id,ra.strength,ra.role,
      (select count(*) from public.tasks t where t.active and t.id=any(v_task_ids)
        and t.min_rank_score<=ra.strength and (v_shared or t.role=ra.role)) eligible_count
    from role_assignments ra
    order by eligible_count,strength desc,random()
  loop
    if v_player.eligible_count=0 then
      raise exception 'No selected tasks are eligible for a % player at their rank. Add more eligible tasks.',v_player.role;
    end if;
    v_task_id:=null;
    select t.id,case when v_player.role='teammate'
      then coalesce(t.teammate_difficulty_points,t.difficulty_points,3)
      else coalesce(t.imposter_difficulty_points,t.difficulty_points,3) end
    into v_task_id,v_task_points
    from public.tasks t where t.active and t.id=any(v_task_ids)
      and t.min_rank_score<=v_player.strength and (v_shared or t.role=v_player.role)
      and not (t.id=any(v_used_task_ids))
    order by random() limit 1;
    if v_task_id is null then
      raise exception 'Not enough unique selected tasks are eligible for every player. Add more tasks to the rotation.';
    end if;
    insert into public.assignments(round_id,player_id,role,task_id,assigned_task_points)
    values(v_round.id,v_player.player_id,v_player.role,v_task_id,v_task_points);
    v_used_task_ids:=array_append(v_used_task_ids,v_task_id);
  end loop;

  update public.rounds set imposter_player_id=(
    select player_id from public.assignments where round_id=v_round.id and role='imposter'
    order by random() limit 1
  ) where id=v_round.id;
  update public.rooms set status='playing' where id=v_room.id;
  return jsonb_build_object('round_id',v_round.id,'round_number',v_round.round_number,'players_in_round',v_count);
end; $$;

revoke all on function public.get_lobby_tasks(text) from public,anon;
revoke all on function public.save_task_selection(text,uuid[]) from public,anon;
revoke all on function public.save_shared_task_pool(text,boolean) from public,anon;
grant execute on function public.get_lobby_tasks(text) to authenticated;
grant execute on function public.save_task_selection(text,uuid[]) to authenticated;
grant execute on function public.save_shared_task_pool(text,boolean) to authenticated;

commit;
