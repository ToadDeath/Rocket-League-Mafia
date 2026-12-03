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
