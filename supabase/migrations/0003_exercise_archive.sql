-- Deleted exercises that past workouts still use, and the name an exercise had
-- before it was renamed (mirrors local migration v4-exercise-archive).
-- Run this in the Supabase SQL editor before re-enabling cloud backup.
alter table exercise add column if not exists "archivedAt" timestamptz;
alter table exercise add column if not exists "originalName" text;
