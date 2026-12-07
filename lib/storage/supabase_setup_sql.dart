/// Default host Edge Function CORS proxy URL (deployed on `kmk-studio` Free tier).
const String kSupabaseProxyBaseUrl =
    'https://ektswbbeenmkreaoejpn.supabase.co/functions/v1/supabase-proxy';

/// URL where users generate their Supabase Personal Access Token (`sbp_...`).
const String kSupabaseAccessTokensUrl =
    'https://supabase.com/dashboard/account/tokens';

/// Default Supabase Storage bucket name for rendered panel PNGs & `.3mf` files.
const String kSupabaseRendersBucket = 'kmk-renders';

/// Copyable SQL setup script for a user's own Supabase project.
/// Kept in lockstep with `supabase/migrations/20261207000000_kumiko_studio_schema.sql`.
const String kKumikoSupabaseSetupSql = '''
-- Kumiko Studio — Run once in your Supabase SQL Editor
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

grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on table public.kumiko_projects to anon, authenticated;

alter table public.kumiko_projects enable row level security;

drop policy if exists "kmk_projects_all" on public.kumiko_projects;
create policy "kmk_projects_all"
  on public.kumiko_projects
  for all
  to anon, authenticated
  using (true)
  with check (true);

-- Storage bucket for rendered panel PNGs & .3mf archives
insert into storage.buckets (id, name, public)
values ('kmk-renders', 'kmk-renders', true)
on conflict (id) do update set public = true;

drop policy if exists "kmk_renders_select" on storage.objects;
create policy "kmk_renders_select"
  on storage.objects for select to anon, authenticated
  using (bucket_id = 'kmk-renders');

drop policy if exists "kmk_renders_insert" on storage.objects;
create policy "kmk_renders_insert"
  on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'kmk-renders');

drop policy if exists "kmk_renders_update" on storage.objects;
create policy "kmk_renders_update"
  on storage.objects for update to anon, authenticated
  using (bucket_id = 'kmk-renders')
  with check (bucket_id = 'kmk-renders');

drop policy if exists "kmk_renders_delete" on storage.objects;
create policy "kmk_renders_delete"
  on storage.objects for delete to anon, authenticated
  using (bucket_id = 'kmk-renders');

notify pgrst, 'reload schema';
''';
