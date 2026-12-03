-- Normalize task rank gates to the first division of each major rank.
-- Run once in Supabase after the rank/task migration.
update public.tasks
set min_rank_score = case
  when min_rank_score <= 0 then 0
  when min_rank_score between 1 and 3 then 1
  when min_rank_score between 4 and 6 then 4
  when min_rank_score between 7 and 9 then 7
  when min_rank_score between 10 and 12 then 10
  when min_rank_score between 13 and 15 then 13
  when min_rank_score between 16 and 18 then 16
  when min_rank_score between 19 and 21 then 19
  else 22
end;
update public.tasks
set min_rank_score=13
where role='teammate' and task_text='Score a pinch goal';
