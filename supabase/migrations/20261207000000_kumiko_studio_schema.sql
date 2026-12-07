-- Kumiko Studio — User Supabase Schema & Storage Bucket
-- Run this SQL once in your Supabase SQL Editor (or via `supabase db push`).
-- Compatible with Supabase Dart v3 typed codegen (`supabase_typegen`).

create table if not exists public.kumiko_projects (
  id uuid primary key,
  name text not null,
  width_triangles integer not null,
  height_triangles integer not null,
  bed_preset text not null default 'medium250',
  config_json jsonb not null,
  cells_json jsonb not null default '{}'::jsonb,
  completed_plates jsonb not null default '[]'::jsonb,
  assembly_step_index integer not null default 0,
  rendered_panel_path text,
  rendered_panel_url text,
  threemf_path text,
  threemf_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists kumiko_projects_updated_at_idx
  on public.kumiko_projects (updated_at desc);

alter table public.kumiko_projects enable row level security;

drop policy if exists "kmk_projects_all" on public.kumiko_projects;
create policy "kmk_projects_all"
  on public.kumiko_projects
  for all
  to anon, authenticated
  using (true)
  with check (true);

-- Storage bucket for rendered Kumiko panel PNGs & exported .3mf files
insert into storage.buckets (id, name, public)
values ('kmk-renders', 'kmk-renders', true)
on conflict (id) do update set public = true;

drop policy if exists "kmk_renders_select" on storage.objects;
create policy "kmk_renders_select"
  on storage.objects
  for select
  to anon, authenticated
  using (bucket_id = 'kmk-renders');

drop policy if exists "kmk_renders_insert" on storage.objects;
create policy "kmk_renders_insert"
  on storage.objects
  for insert
  to anon, authenticated
  with check (bucket_id = 'kmk-renders');

drop policy if exists "kmk_renders_update" on storage.objects;
create policy "kmk_renders_update"
  on storage.objects
  for update
  to anon, authenticated
  using (bucket_id = 'kmk-renders')
  with check (bucket_id = 'kmk-renders');

drop policy if exists "kmk_renders_delete" on storage.objects;
create policy "kmk_renders_delete"
  on storage.objects
  for delete
  to anon, authenticated
  using (bucket_id = 'kmk-renders');
