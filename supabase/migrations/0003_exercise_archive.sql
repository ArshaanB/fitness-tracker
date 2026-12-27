-- Deleted exercises that past workouts still use (mirrors local migration
-- v4-exercise-archive).
-- Run this in the Supabase SQL editor before re-enabling cloud backup.
alter table exercise add column if not exists "archivedAt" timestamptz;
