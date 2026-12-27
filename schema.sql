-- DeckForge Academy database setup.
-- Safe to run more than once. It does not delete students, lessons, progress or reviews.
-- Run it ONLY in the academy's Supabase project, never in Tavelya's.

-- Safety check: stops if this is the Tavelya project.
do $$ begin
  if to_regclass('public.books') is not null or to_regclass('public.orders') is not null then
    raise exception 'STOP: this looks like the Tavelya project. Open the DeckForge Academy project and run it there.';
  end if;
end $$;

-- Tables
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  full_name text default '',
  status text not null default 'pending' check (status in ('pending','approved','removed')),
  is_admin boolean not null default false,
  created_at timestamptz not null default now()
);
create table if not exists public.modules (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  position int not null default 0
);
create table if not exists public.lessons (
  id uuid primary key default gen_random_uuid(),
  module_id uuid not null references public.modules(id) on delete cascade,
  title text not null,
  youtube_url text not null default '',
  position int not null default 0
);
create table if not exists public.progress (
  user_id uuid not null references auth.users(id) on delete cascade,
  lesson_id uuid not null references public.lessons(id) on delete cascade,
  completed_at timestamptz not null default now(),
  primary key (user_id, lesson_id)
);
create table if not exists public.reviews (
  user_id uuid not null references auth.users(id) on delete cascade,
  lesson_id uuid not null references public.lessons(id) on delete cascade,
  rating int check (rating between 1 and 5),
  comment text default '',
  updated_at timestamptz not null default now(),
  primary key (user_id, lesson_id)
);
create table if not exists public.announcements (
  id uuid primary key default gen_random_uuid(),
  message text not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Every new signup gets a pending profile
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, email, full_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data->>'full_name',''))
  on conflict (id) do nothing;
  return new;
end; $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute function public.handle_new_user();

-- Give a profile to any login that is missing one
insert into public.profiles (id, email, full_name)
select id, email, coalesce(raw_user_meta_data->>'full_name','') from auth.users
on conflict (id) do nothing;

-- Helper checks
create or replace function public.is_admin() returns boolean
language sql security definer stable set search_path = public as $$
  select coalesce((select is_admin from public.profiles where id = auth.uid()), false)
$$;
create or replace function public.is_approved() returns boolean
language sql security definer stable set search_path = public as $$
  select coalesce((select status = 'approved' from public.profiles where id = auth.uid()), false)
$$;

-- Security
alter table public.profiles enable row level security;
alter table public.modules enable row level security;
alter table public.lessons enable row level security;
alter table public.progress enable row level security;
alter table public.reviews enable row level security;
alter table public.announcements enable row level security;

grant usage on schema public to authenticated;
grant select, insert, update, delete on public.profiles, public.modules, public.lessons,
  public.progress, public.reviews, public.announcements to authenticated;
grant execute on function public.is_admin(), public.is_approved() to authenticated;

drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select using (id = auth.uid() or public.is_admin());
drop policy if exists profiles_admin_update on public.profiles;
create policy profiles_admin_update on public.profiles for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists profiles_admin_delete on public.profiles;
create policy profiles_admin_delete on public.profiles for delete using (public.is_admin());

drop policy if exists modules_read on public.modules;
create policy modules_read on public.modules for select using (public.is_approved() or public.is_admin());
drop policy if exists modules_admin on public.modules;
create policy modules_admin on public.modules for all using (public.is_admin()) with check (public.is_admin());

drop policy if exists lessons_read on public.lessons;
create policy lessons_read on public.lessons for select using (public.is_approved() or public.is_admin());
drop policy if exists lessons_admin on public.lessons;
create policy lessons_admin on public.lessons for all using (public.is_admin()) with check (public.is_admin());

drop policy if exists progress_own on public.progress;
create policy progress_own on public.progress for all
  using (user_id = auth.uid() and public.is_approved()) with check (user_id = auth.uid() and public.is_approved());
drop policy if exists progress_admin_read on public.progress;
create policy progress_admin_read on public.progress for select using (public.is_admin());

drop policy if exists reviews_own on public.reviews;
create policy reviews_own on public.reviews for all
  using (user_id = auth.uid() and public.is_approved()) with check (user_id = auth.uid() and public.is_approved());
drop policy if exists reviews_admin_read on public.reviews;
create policy reviews_admin_read on public.reviews for select using (public.is_admin());

drop policy if exists announcements_read on public.announcements;
create policy announcements_read on public.announcements for select using ((active and public.is_approved()) or public.is_admin());
drop policy if exists announcements_admin on public.announcements;
create policy announcements_admin on public.announcements for all using (public.is_admin()) with check (public.is_admin());

-- ===== SITE SETTINGS (WhatsApp link, support email). Safe to run again. =====
create table if not exists public.settings (
  key text primary key,
  value text not null default '',
  public boolean not null default false
);
alter table public.settings enable row level security;
grant usage on schema public to anon;
grant select on public.settings to anon;
grant select, insert, update, delete on public.settings to authenticated;
grant execute on function public.is_admin(), public.is_approved() to anon;
drop policy if exists settings_read on public.settings;
create policy settings_read on public.settings for select using (public or public.is_approved() or public.is_admin());
drop policy if exists settings_admin on public.settings;
create policy settings_admin on public.settings for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- The course outline is private: only approved students and the admin can read modules and lessons.
drop function if exists public.course_outline();

-- ===== DOWNLOADABLE FILES for lessons and modules. Safe to run again. =====
create table if not exists public.materials (
  id uuid primary key default gen_random_uuid(),
  lesson_id uuid references public.lessons(id) on delete cascade,
  module_id uuid references public.modules(id) on delete cascade,
  title text not null check (length(trim(title)) > 0),
  path text not null unique,
  ext text not null default '',
  size bigint not null default 0,
  created_at timestamptz not null default now(),
  check ((lesson_id is null) <> (module_id is null))
);
create index if not exists materials_lesson on public.materials(lesson_id);
create index if not exists materials_module on public.materials(module_id);
alter table public.materials enable row level security;
revoke all on public.materials from anon;
grant select, insert, update, delete on public.materials to authenticated;
drop policy if exists materials_read on public.materials;
create policy materials_read on public.materials for select to authenticated using (public.is_approved() or public.is_admin());
drop policy if exists materials_admin on public.materials;
create policy materials_admin on public.materials for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Private storage: 50 MB per file. Approved students can download, only the admin can add or remove.
insert into storage.buckets (id, name, public, file_size_limit) values ('materials','materials',false,52428800)
on conflict (id) do update set public = false, file_size_limit = 52428800;
drop policy if exists academy_files_read on storage.objects;
create policy academy_files_read on storage.objects for select to authenticated using (bucket_id = 'materials' and (public.is_approved() or public.is_admin()));
drop policy if exists academy_files_insert on storage.objects;
create policy academy_files_insert on storage.objects for insert to authenticated with check (bucket_id = 'materials' and public.is_admin());
drop policy if exists academy_files_update on storage.objects;
create policy academy_files_update on storage.objects for update to authenticated using (bucket_id = 'materials' and public.is_admin()) with check (bucket_id = 'materials' and public.is_admin());
drop policy if exists academy_files_delete on storage.objects;
create policy academy_files_delete on storage.objects for delete to authenticated using (bucket_id = 'materials' and public.is_admin());
