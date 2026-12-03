-- COMPLETE RANK + TASK UPDATE
-- Apply this one SQL file in Supabase SQL Editor after your current game migrations.
-- Adds rank selection, rank-paired balanced Rocket League teams, rank-gated unique tasks,
-- task-specific rewards, and updated task rotation details.
-- Do not separately run the three component rank migrations.

-- Add Rocket League ranks, rank-balanced teams, and task metadata.
-- Run once in Supabase SQL Editor after the existing game migrations.
alter table public.players add column if not exists rocket_league_rank text not null default 'Unranked';
alter table public.tasks add column if not exists min_rank_score integer not null default 0,
  add column if not exists difficulty_points integer not null default 3,
  add column if not exists task_scope text not null default 'individual';
create table if not exists public.round_team_members (
  round_id uuid not null references public.rounds(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  team_number smallint not null check (team_number in (1,2)),
  primary key (round_id,player_id)
);
alter table public.round_team_members enable row level security;
revoke all on public.round_team_members from anon,authenticated;
create or replace function public.rl_rank_score(p_rank text) returns integer
language sql immutable set search_path=pg_catalog as $$
select case p_rank
when 'Unranked' then 0
when 'Bronze I' then 1 when 'Bronze II' then 2 when 'Bronze III' then 3
when 'Silver I' then 4 when 'Silver II' then 5 when 'Silver III' then 6
when 'Gold I' then 7 when 'Gold II' then 8 when 'Gold III' then 9
when 'Platinum I' then 10 when 'Platinum II' then 11 when 'Platinum III' then 12
when 'Diamond I' then 13 when 'Diamond II' then 14 when 'Diamond III' then 15
when 'Champion I' then 16 when 'Champion II' then 17 when 'Champion III' then 18
when 'Grand Champion I' then 19 when 'Grand Champion II' then 20 when 'Grand Champion III' then 21
when 'Supersonic Legend' then 22 else 0 end;
$$;
create or replace function public.set_player_rank(p_room_code text,p_rank text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare v_id uuid; v_rank text:=trim(coalesce(p_rank,''));
begin
if auth.uid() is null then raise exception 'Sign in is required'; end if;
if public.rl_rank_score(v_rank)=0 and v_rank<>'Unranked' then raise exception 'Choose a valid Rocket League rank'; end if;
update public.players p set rocket_league_rank=v_rank,last_seen_at=now()
from public.rooms r where r.id=p.room_id and r.code=upper(trim(p_room_code))
and p.user_id=auth.uid() and p.left_at is null returning p.id into v_id;
if v_id is null then raise exception 'You are not an active player in this lobby'; end if;
return jsonb_build_object('saved',true,'rank',v_rank);
end; $$;
create or replace function public.get_lobby_players(p_room_code text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare v_room public.rooms%rowtype; v_players jsonb;
begin
if auth.uid() is null then raise exception 'Sign in is required'; end if;
select * into v_room from public.rooms where code=upper(trim(p_room_code));
if not found then raise exception 'Room not found'; end if;
if not exists(select 1 from public.players where room_id=v_room.id and user_id=auth.uid()) then raise exception 'You are not a member of this room'; end if;
select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'display_name',p.display_name,'rank',p.rocket_league_rank,
'team_number',tm.team_number,'is_me',p.user_id=auth.uid()) order by p.joined_at),'[]'::jsonb)
into v_players from public.players p
left join public.rounds rd on rd.id=(select r2.id from public.rounds r2 where r2.room_id=p.room_id order by r2.round_number desc limit 1)
left join public.round_team_members tm on tm.round_id=rd.id and tm.player_id=p.id
where p.room_id=v_room.id and p.left_at is null;
return jsonb_build_object('players',v_players);
end; $$;

-- Preserve the latest task-selection/presence-aware round-start behavior.
create or replace function public.start_round(p_room_code text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare
v_uid uuid:=auth.uid(); v_room public.rooms%rowtype; v_round public.rounds%rowtype;
v_count integer; v_imposters integer; v_teammates integer; v_task_ids uuid[];
v_team_tasks integer; v_imp_tasks integer;
v_first_team smallint := case when random()<0.5 then 1 else 2 end;
begin
if v_uid is null then raise exception 'Sign in is required'; end if;
select * into v_room from public.rooms where code=upper(trim(p_room_code)) for update;
if not found then raise exception 'Room not found'; end if;
update public.players set last_seen_at=now() where room_id=v_room.id and user_id=v_uid and left_at is null;
if not found then raise exception 'You are not an active member of this room'; end if;
if exists(select 1 from public.rounds where room_id=v_room.id and status<>'completed') then raise exception 'The previous round is not finished'; end if;
select count(*) into v_count from public.players where room_id=v_room.id and left_at is null and last_seen_at>now()-interval '90 seconds';
v_imposters:=greatest(1,coalesce((v_room.settings->>'imposter_count')::integer,1)); v_teammates:=v_count-v_imposters;
if v_count<3 then raise exception 'At least 3 active players are needed to start'; end if;
if v_imposters>=v_count then raise exception 'There must be at least one teammate'; end if;
if v_room.settings ? 'selected_task_ids' then
select coalesce(array_agg(value::uuid),'{}'::uuid[]) into v_task_ids from jsonb_array_elements_text(v_room.settings->'selected_task_ids');
else select coalesce(array_agg(id),'{}'::uuid[]) into v_task_ids from public.tasks where active; end if;
select count(*) into v_team_tasks from public.tasks where active and role='teammate' and id=any(v_task_ids);
select count(*) into v_imp_tasks from public.tasks where active and role='imposter' and id=any(v_task_ids);
if v_team_tasks<v_teammates then raise exception 'You need at least % selected teammate tasks for this round. Currently selected: %.',v_teammates,v_team_tasks; end if;
if v_imp_tasks<v_imposters then raise exception 'You need at least % selected imposter tasks for this round. Currently selected: %.',v_imposters,v_imp_tasks; end if;
insert into public.rounds(room_id,round_number,status) select v_room.id,coalesce(max(round_number),0)+1,'playing' from public.rounds where room_id=v_room.id returning * into v_round;
with ordered_players as (
select p.id,row_number() over(order by public.rl_rank_score(p.rocket_league_rank) desc,random()) rn,
count(*) over() player_total
from public.players p where p.room_id=v_room.id and p.left_at is null and p.last_seen_at>now()-interval '90 seconds'
), rank_pairs as (
select id,rn,player_total,least(rn,player_total-rn+1) pair_number from ordered_players
), deal as (
select id,case when rn=(player_total+1)/2 then v_first_team
when pair_number%2=1 then v_first_team else 3-v_first_team end team_number
from rank_pairs
)
insert into public.round_team_members(round_id,player_id,team_number)
select v_round.id,id,team_number from deal;
with ranked as (
select p.id player_id,row_number() over(order by random()) rn from public.players p
where p.room_id=v_room.id and p.left_at is null and p.last_seen_at>now()-interval '90 seconds'
), chosen as (
select player_id,case when rn<=v_imposters then 'imposter' else 'teammate' end role,
case when rn<=v_imposters then rn else rn-v_imposters end role_rn from ranked
), tasks as (
select t.id,t.role,row_number() over(partition by t.role order by random()) role_rn
from public.tasks t where t.active and t.id=any(v_task_ids)
)
insert into public.assignments(round_id,player_id,role,task_id)
select v_round.id,c.player_id,c.role,t.id from chosen c join tasks t on t.role=c.role and t.role_rn=c.role_rn;
update public.rounds set imposter_player_id=(select player_id from public.assignments where round_id=v_round.id and role='imposter' order by random() limit 1) where id=v_round.id;
update public.rooms set status='playing' where id=v_room.id;
return jsonb_build_object('round_id',v_round.id,'round_number',v_round.round_number,'players_in_round',v_count);
end; $$;
revoke all on function public.set_player_rank(text,text) from public,anon;
revoke all on function public.get_lobby_players(text) from public,anon;
grant execute on function public.set_player_rank(text,text) to authenticated;
grant execute on function public.get_lobby_players(text) to authenticated;


-- Rank-gated secret tasks and task-specific reward points.
-- Run after rank-balanced-teams-migration.sql.
alter table public.assignments add column if not exists assigned_task_points integer not null default 3;
update public.tasks set min_rank_score=0,difficulty_points=2 where role='teammate' and task_text in ('Score at least 1 goal','Get at least 3 saves','Get 5 shots on goal');
update public.tasks set min_rank_score=4,difficulty_points=4 where role='teammate' and task_text='Get 2 assists';
update public.tasks set min_rank_score=7,difficulty_points=4 where role='teammate' and task_text='Get MVP';
update public.tasks set min_rank_score=7,difficulty_points=5 where role='teammate' and task_text='Score the first goal';
update public.tasks set min_rank_score=13,difficulty_points=8 where role='teammate' and task_text='Score a pinch goal';
update public.tasks set min_rank_score = case when min_rank_score<=0 then 0 when min_rank_score between 1 and 3 then 1 when min_rank_score between 4 and 6 then 4 when min_rank_score between 7 and 9 then 7 when min_rank_score between 10 and 12 then 10 when min_rank_score between 13 and 15 then 13 when min_rank_score between 16 and 18 then 16 when min_rank_score between 19 and 21 then 19 else 22 end;
update public.tasks set min_rank_score=4,difficulty_points=4 where role='teammate' and task_text='Score an aerial goal';
update public.tasks set min_rank_score=16,difficulty_points=6 where role='teammate' and task_text='Score a flick goal';
update public.tasks set min_rank_score=10,difficulty_points=6 where role='teammate' and task_text='Force the game into Overtime';
update public.tasks set min_rank_score=0,difficulty_points=3 where role='imposter';
insert into public.tasks(role,task_text,active,min_rank_score,difficulty_points,task_scope)
select 'teammate','Score a ceiling shot',true,19,10,'individual'
where not exists(select 1 from public.tasks where role='teammate' and task_text='Score a ceiling shot');
insert into public.tasks(role,task_text,active,min_rank_score,difficulty_points,task_scope)
select 'teammate','Get at least 3 demos',true,7,5,'individual'
where not exists(select 1 from public.tasks where role='teammate' and task_text='Get at least 3 demos');
update public.tasks set active=true,min_rank_score=19,difficulty_points=10,task_scope='individual'
where role='teammate' and task_text='Score a ceiling shot';
update public.tasks set active=true,min_rank_score=7,difficulty_points=5,task_scope='individual'
where role='teammate' and task_text='Get at least 3 demos';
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
create or replace function public.get_my_assignment(p_round_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_result jsonb;
begin
  if v_uid is null then raise exception 'Sign in is required'; end if;
  select jsonb_build_object('role',a.role,'task',t.task_text,'task_points',coalesce(a.assigned_task_points,t.difficulty_points,3),'task_completed',a.task_completed,
                            'round_status',r.status,'round_number',r.round_number)
  into v_result
  from public.assignments a
  join public.players p on p.id=a.player_id
  join public.tasks t on t.id=a.task_id
  join public.rounds r on r.id=a.round_id
  where a.round_id=p_round_id and p.user_id=v_uid;
  if v_result is null then raise exception 'No assignment found for you in this round'; end if;
  return v_result;
end;
$$;
create or replace function public.finalize_round(p_round_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_room_id uuid;
  v_status text;
  v_players integer;
  v_votes integer;
  v_max integer;
  v_leaders integer;
  v_majority uuid;
  v_imposters uuid[];
  v_correct boolean := false;
  v_tie boolean := false;
  v_settings jsonb;
  v_correct_pts integer;
  v_imp_bonus integer;
  v_imp_loss integer;
  v_changes jsonb;
  v_caller_id uuid;
begin
  if v_uid is null then raise exception 'Sign in is required'; end if;

  select r.room_id, r.status, rm.settings
  into v_room_id, v_status, v_settings
  from public.rounds r
  join public.rooms rm on rm.id = r.room_id
  where r.id = p_round_id
  for update of r;
  if v_room_id is null then raise exception 'Round not found'; end if;
  if v_status = 'completed' then raise exception 'This round has already been finalized'; end if;
  if v_status <> 'voting' then raise exception 'This round is not ready to finalize'; end if;

  -- The caller is active because this request itself is a check-in.
  update public.players
  set last_seen_at = now()
  where room_id = v_room_id and user_id = v_uid and left_at is null
    and id in (select player_id from public.assignments where round_id = p_round_id)
  returning id into v_caller_id;
  if v_caller_id is null then
    raise exception 'You are not an active player in this round';
  end if;

  select count(*) into v_players
  from public.assignments a
  join public.players p on p.id = a.player_id
  where a.round_id = p_round_id
    and p.left_at is null
    and p.last_seen_at > now() - interval '90 seconds';

  select count(*) into v_votes
  from public.votes v
  join public.players p on p.id = v.voter_player_id
  join public.players target on target.id = v.target_player_id
  where v.round_id = p_round_id
    and p.left_at is null
    and p.last_seen_at > now() - interval '90 seconds'
    and target.left_at is null
    and target.last_seen_at > now() - interval '90 seconds';

  if v_votes <> v_players then raise exception 'Waiting for all active players to vote'; end if;
  if v_players < 2 then raise exception 'Not enough active players remain to finalize this round'; end if;

  select max(n) into v_max
  from (
    select count(*) n
    from public.votes v
    join public.players p on p.id = v.voter_player_id
    join public.players target on target.id = v.target_player_id
    where v.round_id = p_round_id
      and p.left_at is null
      and p.last_seen_at > now() - interval '90 seconds'
      and target.left_at is null
      and target.last_seen_at > now() - interval '90 seconds'
    group by v.target_player_id
  ) q;

  select count(*) into v_leaders
  from (
    select v.target_player_id, count(*) n
    from public.votes v
    join public.players p on p.id = v.voter_player_id
    where v.round_id = p_round_id
      and p.left_at is null
      and p.last_seen_at > now() - interval '90 seconds'
    group by v.target_player_id
    having count(*) = v_max
  ) q;

  select v.target_player_id into v_majority
  from public.votes v
  join public.players p on p.id = v.voter_player_id
  join public.players target on target.id = v.target_player_id
  where v.round_id = p_round_id
    and p.left_at is null
    and p.last_seen_at > now() - interval '90 seconds'
    and target.left_at is null
    and target.last_seen_at > now() - interval '90 seconds'
  group by v.target_player_id
  having count(*) = v_max
  limit 1;

  v_tie := v_leaders <> 1;
  select array_agg(a.player_id) into v_imposters
  from public.assignments a
  join public.players p on p.id = a.player_id
  where a.round_id = p_round_id
    and a.role = 'imposter'
    and p.left_at is null
    and p.last_seen_at > now() - interval '90 seconds';

  v_correct := not v_tie and exists (
    select 1
    from public.assignments a
    join public.players p on p.id = a.player_id
    where a.round_id = p_round_id
      and a.player_id = v_majority
      and a.role = 'imposter'
      and p.left_at is null
      and p.last_seen_at > now() - interval '90 seconds'
  );

  -- Score only players who are active members of this round at finalization.
  update public.players p
  set score = p.score +
    case when a.role = 'teammate' then
      (case when rr.task_completed then coalesce(a.assigned_task_points,(v_settings->>'teammate_task_points')::integer,3) else 0 end) +
      (case when rr.match_result = 'win' then coalesce((v_settings->>'teammate_win_points')::integer, 2) else 0 end)
    else
      (case when rr.task_completed then coalesce(a.assigned_task_points,(v_settings->>'imposter_task_points')::integer,3) else 0 end) +
      (case when rr.match_result = 'loss' then coalesce((v_settings->>'imposter_loss_points')::integer, 5) else 0 end)
    end
  from public.assignments a
  join public.round_reports rr on rr.round_id = a.round_id and rr.player_id = a.player_id
  where a.round_id = p_round_id
    and p.id = a.player_id
    and p.left_at is null
    and p.last_seen_at > now() - interval '90 seconds';

  v_correct_pts := coalesce((v_settings->>'correct_vote_points')::integer, 2);
  v_imp_bonus := coalesce((v_settings->>'imposter_majority_alignment_bonus')::integer, 2);
  v_imp_loss := coalesce((v_settings->>'imposter_loss_points')::integer, 5);

  if v_correct then
    -- Only teammates who personally voted for the imposter receive the voting bonus.
    update public.players p
    set score = p.score + v_correct_pts
    from public.assignments a
    join public.votes v
      on v.round_id = a.round_id
     and v.voter_player_id = a.player_id
     and v.target_player_id = v_majority
    where a.round_id = p_round_id
      and a.player_id = p.id
      and a.role = 'teammate'
      and p.left_at is null
      and p.last_seen_at > now() - interval '90 seconds';

    update public.players p
    set score = p.score - v_imp_loss
    where p.id = any(v_imposters);
  elsif not v_tie then
    update public.players p
    set score = p.score + v_imp_bonus
    where p.id in (
      select a.player_id
      from public.assignments a
      join public.votes v on v.round_id = a.round_id and v.voter_player_id = a.player_id
      join public.players voter on voter.id = a.player_id
      where a.round_id = p_round_id
        and a.role = 'imposter'
        and v.target_player_id = v_majority
        and voter.left_at is null
        and voter.last_seen_at > now() - interval '90 seconds'
    );
  end if;

  update public.rounds set status = 'completed' where id = p_round_id;
  if not exists (
    select 1 from public.rounds
    where room_id = v_room_id and status <> 'completed'
  ) then
    update public.rooms set status = 'waiting' where id = v_room_id;
  end if;

  select coalesce(
    jsonb_agg(jsonb_build_object('player_id', p.id, 'display_name', p.display_name, 'score', p.score)
              order by p.score desc),
    '[]'::jsonb
  )
  into v_changes
  from public.players p
  where p.room_id = v_room_id;

  return jsonb_build_object(
    'tie', v_tie,
    'correct_vote', v_correct,
    'identified_player_id', case when v_tie then null else v_majority end,
    'imposter_player_ids', to_jsonb(v_imposters),
    'leaderboard', v_changes,
    'active_players_counted', v_players
  );
end;
$$;
create or replace function public.get_round_results(p_round_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_room_id uuid;
  v_status text;
  v_settings jsonb;
  v_my_player_id uuid;
  v_my_role text;
  v_max_votes integer := 0;
  v_leader_count integer := 0;
  v_majority uuid;
  v_tie boolean := false;
  v_correct boolean := false;
  v_imposters jsonb := '[]'::jsonb;
  v_leaderboard jsonb := '[]'::jsonb;
  v_identified_name text;
  v_my_delta integer := 0;
  v_round_number integer;
  v_cards jsonb := '[]'::jsonb;
  v_match_result text;
  v_task_completed boolean := false;
  v_match_points integer := 0;
  v_task_points integer := 0;
  v_assigned_task_points integer := 3;
  v_vote_points integer := 0;
  v_correct_pts integer;
  v_imp_bonus integer;
  v_imp_loss integer;
begin
  if v_uid is null then raise exception 'Sign in is required'; end if;

  select r.room_id, r.status, rm.settings, r.round_number
    into v_room_id, v_status, v_settings, v_round_number
  from public.rounds r
  join public.rooms rm on rm.id = r.room_id
  where r.id = p_round_id;

  if v_room_id is null then raise exception 'Round not found'; end if;
  if v_status <> 'completed' then raise exception 'Results are not available yet'; end if;

  select p.id into v_my_player_id
  from public.players p
  where p.room_id = v_room_id and p.user_id = v_uid
  limit 1;
  if v_my_player_id is null then raise exception 'You are not in this room'; end if;

  select a.role,coalesce(a.assigned_task_points,3) into v_my_role,v_assigned_task_points
  from public.assignments a
  where a.round_id = p_round_id and a.player_id = v_my_player_id;

  select rr.match_result, rr.task_completed
    into v_match_result, v_task_completed
  from public.round_reports rr
  where rr.round_id = p_round_id and rr.player_id = v_my_player_id;

  v_correct_pts := coalesce((v_settings->>'correct_vote_points')::integer, 2);
  v_imp_bonus := coalesce((v_settings->>'imposter_majority_alignment_bonus')::integer, 2);
  v_imp_loss := coalesce((v_settings->>'imposter_loss_points')::integer, 5);

  if v_my_role = 'teammate' then
    v_match_points := case when v_match_result = 'win'
      then coalesce((v_settings->>'teammate_win_points')::integer, 2) else 0 end;
    v_task_points := case when coalesce(v_task_completed, false)
      then v_assigned_task_points else 0 end;
  else
    v_match_points := case when v_match_result = 'loss'
      then v_imp_loss else 0 end;
    v_task_points := case when coalesce(v_task_completed, false)
      then v_assigned_task_points else 0 end;
  end if;

  select coalesce(max(vote_count), 0) into v_max_votes
  from (
    select count(*) as vote_count
    from public.votes
    where round_id = p_round_id
    group by target_player_id
  ) counts;

  select count(*) into v_leader_count
  from (
    select target_player_id
    from public.votes
    where round_id = p_round_id
    group by target_player_id
    having count(*) = v_max_votes
  ) leaders
  where v_max_votes > 0;

  v_tie := v_leader_count <> 1;

  if not v_tie then
    select target_player_id into v_majority
    from public.votes
    where round_id = p_round_id
    group by target_player_id
    having count(*) = v_max_votes
    limit 1;

    select p.display_name into v_identified_name
    from public.players p where p.id = v_majority;

    select exists (
      select 1 from public.assignments a
      where a.round_id = p_round_id
        and a.player_id = v_majority
        and a.role = 'imposter'
    ) into v_correct;
  end if;

  if v_my_role = 'teammate' and v_correct and exists (
    select 1 from public.votes v
    where v.round_id = p_round_id
      and v.voter_player_id = v_my_player_id
      and v.target_player_id = v_majority
  ) then
    v_vote_points := v_correct_pts;
  elsif v_my_role = 'imposter' and v_correct then
    v_vote_points := -v_imp_loss;
  elsif v_my_role = 'imposter' and not v_tie and exists (
    select 1 from public.votes v
    where v.round_id = p_round_id
      and v.voter_player_id = v_my_player_id
      and v.target_player_id = v_majority
  ) then
    v_vote_points := v_imp_bonus;
  end if;

  select coalesce(jsonb_agg(
    jsonb_build_object('player_id', p.id, 'display_name', p.display_name)
    order by p.display_name
  ), '[]'::jsonb)
  into v_imposters
  from public.assignments a
  join public.players p on p.id = a.player_id
  where a.round_id = p_round_id and a.role = 'imposter';

  select coalesce(jsonb_agg(
    jsonb_build_object('player_id', p.id, 'display_name', p.display_name,
      'role', a.role, 'task_text', t.task_text)
    order by p.display_name
  ), '[]'::jsonb)
  into v_cards
  from public.assignments a
  join public.players p on p.id = a.player_id
  join public.tasks t on t.id = a.task_id
  where a.round_id = p_round_id;

  with standings as (
    select
      p.id,
      p.display_name,
      p.score,
      coalesce(p.score - snap.score_before, 0) as delta,
      row_number() over (order by p.score desc, p.display_name asc) as rank_after,
      row_number() over (order by coalesce(snap.score_before, p.score) desc, p.display_name asc) as rank_before
    from public.players p
    left join public.round_score_snapshots snap
      on snap.player_id = p.id and snap.round_id = p_round_id
    where p.room_id = v_room_id
  )
  select
    coalesce(jsonb_agg(
      jsonb_build_object(
        'player_id', id,
        'display_name', display_name,
        'score', score,
        'round_points', delta,
        'rank_before', rank_before,
        'rank_after', rank_after,
        'rank_change', rank_before - rank_after,
        'is_you', id = v_my_player_id
      ) order by rank_after
    ), '[]'::jsonb),
    coalesce(max(delta) filter (where id = v_my_player_id), 0)
  into v_leaderboard, v_my_delta
  from standings;

  return jsonb_build_object(
    'tie', v_tie,
    'correct_vote', v_correct,
    'identified_player_id', v_majority,
    'identified_player', v_identified_name,
    'imposters', v_imposters,
    'my_role', v_my_role,
    'round_number', v_round_number,
    'cards', v_cards,
    'my_round_points', v_my_delta,
    'my_match_result', v_match_result,
    'my_task_completed', coalesce(v_task_completed, false),
    'match_points', v_match_points,
    'task_points', v_task_points,
    'vote_points', v_vote_points,
    'teammate_vote_bonus', case when v_vote_points > 0 and v_my_role = 'teammate'
      then v_vote_points else 0 end,
    'imposter_alignment_bonus', case when v_vote_points > 0 and v_my_role = 'imposter'
      then v_vote_points else 0 end,
    'leaderboard', v_leaderboard
  );
end;
$$;


-- Allow any signed-in player with the room code to view the lobby task list.
-- Task visibility is not secret; only the host can change task selection.
-- Run this as a new query in the Supabase SQL Editor.

create or replace function public.get_lobby_tasks(p_room_code text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  v_room public.rooms%rowtype;
  v_selected_ids uuid[];
  v_tasks jsonb;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required';
  end if;

  select * into v_room
  from public.rooms
  where code = upper(trim(p_room_code));

  if not found then
    raise exception 'Room not found';
  end if;

  if v_room.status <> 'waiting' then
    raise exception 'The task list is only available in the lobby';
  end if;

  if v_room.settings ? 'selected_task_ids' then
    select coalesce(array_agg(value::uuid), '{}'::uuid[])
    into v_selected_ids
    from jsonb_array_elements_text(v_room.settings->'selected_task_ids');
  else
    select coalesce(array_agg(id), '{}'::uuid[])
    into v_selected_ids
    from public.tasks
    where active;
  end if;

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', t.id,
      'role', t.role,
      'task_text', t.task_text,
      'min_rank_score', t.min_rank_score,
      'difficulty_points', t.difficulty_points,
      'task_scope', t.task_scope,
      'selected', t.id = any(v_selected_ids)
    ) order by t.role, t.task_text
  ), '[]'::jsonb)
  into v_tasks
  from public.tasks t
  where t.active;

  return jsonb_build_object('tasks', v_tasks);
end;
$$;

revoke all on function public.get_lobby_tasks(text) from public, anon;
grant execute on function public.get_lobby_tasks(text) to authenticated;

