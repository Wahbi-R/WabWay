-- Build 446: long-term memory for AI assistants (Grok in the car, Claude).
--
-- wabway-server's /grok/mcp (Grok voice assistant in the Tesla) and /mcp read
-- and write these with the service role key, always filtered by user_id:
--
--   memory_notes  durable facts about the user ("Prefers window seats"),
--                 full-text searchable; source says which assistant saved it.
--   user_profile  a short hand-written profile (markdown), edited in /admin.
--   car_turns     one line per car exchange, so Grok remembers what was asked
--                 before. wabway-server deletes rows older than 90 days.
--   ai_audit_log  one row per call to /grok/mcp (source 'grok').
--
-- Users can read (and delete) their own memory from the app later; no client
-- inserts: writes go through wabway-server.

create table public.memory_notes (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  text        text not null check (char_length(text) between 1 and 1000),
  tags        text[] not null default '{}',
  source      text not null default 'manual' check (source in ('grok', 'claude', 'manual')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  text_search tsvector generated always as (to_tsvector('english', text)) stored
);

create index memory_notes_user_created_idx on public.memory_notes (user_id, created_at desc);
create index memory_notes_text_search_idx on public.memory_notes using gin (text_search);

create trigger trg_memory_notes_updated_at
  before update on public.memory_notes
  for each row execute function public.set_updated_at();

create table public.user_profile (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  profile_md  text not null default '' check (char_length(profile_md) <= 4000),
  updated_at  timestamptz not null default now()
);

create trigger trg_user_profile_updated_at
  before update on public.user_profile
  for each row execute function public.set_updated_at();

create table public.car_turns (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  summary     text not null check (char_length(summary) between 1 and 500),
  created_at  timestamptz not null default now()
);

create index car_turns_user_created_idx on public.car_turns (user_id, created_at desc);

create table public.ai_audit_log (
  id          bigint generated always as identity primary key,
  user_id     uuid references auth.users(id) on delete cascade,
  source      text not null,
  method      text,
  tool        text,
  ok          boolean,
  detail      text,
  ip          text,
  created_at  timestamptz not null default now()
);

create index ai_audit_log_created_idx on public.ai_audit_log (created_at desc);

-- ── RLS: owners read/delete their own memory; the service role does the rest ──

alter table public.memory_notes enable row level security;
alter table public.user_profile enable row level security;
alter table public.car_turns enable row level security;
alter table public.ai_audit_log enable row level security;

create policy "memory_notes: owner reads" on public.memory_notes
  for select to authenticated using (user_id = (select auth.uid()));
create policy "memory_notes: owner deletes" on public.memory_notes
  for delete to authenticated using (user_id = (select auth.uid()));
create policy "user_profile: owner reads" on public.user_profile
  for select to authenticated using (user_id = (select auth.uid()));
create policy "car_turns: owner reads" on public.car_turns
  for select to authenticated using (user_id = (select auth.uid()));

revoke all on public.memory_notes, public.user_profile, public.car_turns, public.ai_audit_log
  from anon, authenticated;
grant select, delete on public.memory_notes to authenticated;
grant select on public.user_profile, public.car_turns to authenticated;

-- ── Search: full-text rank, falling back to ILIKE when nothing matches ──────

create or replace function public.search_memory_notes(p_user_id uuid, p_query text, p_limit int default 10)
 returns table (id uuid, text text, tags text[], source text, created_at timestamptz, rank real)
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
declare
  v_q   text := btrim(coalesce(p_query, ''));
  v_lim int  := least(greatest(coalesce(p_limit, 10), 1), 50);
  v_ts  tsquery;
begin
  if v_q = '' then
    return query
      select n.id, n.text, n.tags, n.source, n.created_at, 0::real
        from public.memory_notes n
       where n.user_id = p_user_id
       order by n.created_at desc
       limit v_lim;
    return;
  end if;

  -- websearch syntax, but OR the words so "wife birthday" finds either.
  v_ts := to_tsquery('english', coalesce(nullif(
            array_to_string(array(
              select quote_literal(w) || ':*'
                from unnest(regexp_split_to_array(lower(v_q), '[^[:alnum:]]+')) w
               where w <> ''), ' | '), ''), 'x_no_words_x'));

  return query
    select n.id, n.text, n.tags, n.source, n.created_at, ts_rank(n.text_search, v_ts)
      from public.memory_notes n
     where n.user_id = p_user_id and n.text_search @@ v_ts
     order by 6 desc, n.created_at desc
     limit v_lim;
  if found then
    return;
  end if;

  return query
    select n.id, n.text, n.tags, n.source, n.created_at, 0::real
      from public.memory_notes n
     where n.user_id = p_user_id
       and (n.text ilike '%' || v_q || '%'
            or exists (select 1 from unnest(n.tags) t where t ilike '%' || v_q || '%'))
     order by n.created_at desc
     limit v_lim;
end;
$function$;

revoke execute on function public.search_memory_notes(uuid, text, int) from public, anon, authenticated;
grant execute on function public.search_memory_notes(uuid, text, int) to service_role;
