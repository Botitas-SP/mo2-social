-- MO2 Social by botitasof — esquema Supabase (idempotente, seguro de re-ejecutar)
-- Pegar completo en Supabase Dashboard > SQL Editor > Run.
-- Sin puntos ni minijuegos. Autenticación solo por ID de MadOut 2
-- (correo interno derivado del ID: id-<hex del ID>@mo2social.app).

create extension if not exists pgcrypto;

-- ============ TABLAS ============
create table if not exists public.clans (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  tag text not null,
  flag_url text,
  description text default '',
  theme_color text default '#e50914',
  bg_image_url text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  leader_id uuid,
  chat_muted boolean not null default false,
  created_at timestamptz not null default now()
);
create unique index if not exists clans_tag_unique on public.clans (lower(tag)) where status <> 'rejected';
-- v54: nombre de clan único normalizado (sin mayúsculas/acentos/espacios extra),
-- igual que normClanName() en el frontend. Ver clanes-nombre-unico-v54.sql.
create unique index if not exists clans_name_norm_unique on public.clans (
  btrim(regexp_replace(
    translate(lower(name),
      'áàâäãåéèêëíìîïóòôöõúùûüýÿñç',
      'aaaaaaeeeeiiiiooooouuuuyync'),
    '\s+', ' ', 'g'))
) where status <> 'rejected';

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  player_id text not null unique,
  username text not null,
  country text not null default '',
  language text not null default 'es' check (language in ('es','en','pt','ru')),
  avatar_url text,
  status_text text not null default '' check (char_length(status_text) <= 100),
  activity_status text not null default 'Activo',
  theme_color text not null default '#e50914',
  bg_image_url text,
  page_bg_image_url text,
  story_privacy text not null default 'public' check (story_privacy in ('public','friends','clan')),
  posts_privacy text not null default 'public' check (posts_privacy in ('public','friends')),
  last_seen_at timestamptz,
  profile_likes_count bigint not null default 0,
  is_super_admin boolean not null default false,
  suspended boolean not null default false,
  clan_id uuid references public.clans(id) on delete set null,
  clan_role text check (clan_role in ('leader','subchief','member')),
  created_at timestamptz not null default now()
);

create table if not exists public.clan_members (
  clan_id uuid not null references public.clans(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('leader','subchief','member')),
  status text not null default 'pending' check (status in ('pending','accepted')),
  muted_until timestamptz,
  created_at timestamptz not null default now(),
  primary key (clan_id, user_id)
);

create table if not exists public.friendships (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references public.profiles(id) on delete cascade,
  addressee_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','accepted','blocked')),
  created_at timestamptz not null default now(),
  unique (requester_id, addressee_id),
  check (requester_id <> addressee_id)
);

create table if not exists public.posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  clan_id uuid references public.clans(id) on delete cascade,
  scope text not null default 'wall' check (scope in ('wall','clan','profile')),
  body text not null default '',
  media_url text,
  media_path text,
  media_type text check (media_type in ('image','video')),
  -- Collage: arreglo de {url,path,type}, máx. 10 fotos. media_url sigue
  -- siendo la primera foto (compatibilidad con posts/clientes viejos).
  media_urls jsonb not null default '[]'::jsonb
    check (jsonb_typeof(media_urls) = 'array' and jsonb_array_length(media_urls) <= 10),
  mentions jsonb not null default '[]'::jsonb,
  vis_public boolean not null default true,
  vis_friends boolean not null default false,
  vis_clan boolean not null default false,
  pinned boolean not null default false,
  is_notice boolean not null default false,
  -- v50: desaparición programada (1–24 h); null = limpieza normal
  timer_hours int check (timer_hours is null or (timer_hours >= 1 and timer_hours <= 24)),
  edited_at timestamptz,
  expires_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists posts_created_idx on public.posts (created_at desc);
create index if not exists posts_expires_idx on public.posts (expires_at);

create table if not exists public.comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts(id) on delete cascade,
  author_id uuid not null references public.profiles(id) on delete cascade,
  -- Responder a un comentario específico (cita) + amigos etiquetados (@)
  reply_to_id uuid references public.comments(id) on delete set null,
  mentions jsonb not null default '[]'::jsonb,
  body text not null,
  edited_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  type text not null check (type in ('dm','group','clan')),
  -- kind distingue el chat de ticket (type='dm' pero separado del personal)
  kind text not null default 'dm' check (kind in ('dm','group','clan','ticket')),
  ticket_status text check (ticket_status in ('pending','approved','rejected')),
  ticket_reason text,
  name text default '',
  photo_url text,
  theme_color text not null default '#e50914',
  bg_image_url text,
  clan_id uuid unique references public.clans(id) on delete cascade,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.conversation_members (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'accepted' check (status in ('invited','accepted')),
  last_read_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  primary key (conversation_id, user_id)
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  -- Responder a un mensaje específico (cita) + amigos etiquetados (@)
  reply_to_id uuid references public.messages(id) on delete set null,
  mentions jsonb not null default '[]'::jsonb,
  body text not null default '',
  media_url text,
  media_path text,
  media_type text check (media_type in ('image','video','audio')),
  duration_seconds numeric,
  edited_at timestamptz,
  expires_at timestamptz not null default (now() + interval '30 days'),
  created_at timestamptz not null default now()
);
create index if not exists messages_conv_idx on public.messages (conversation_id, created_at);
create index if not exists messages_expires_idx on public.messages (expires_at);

create table if not exists public.reactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  post_id uuid references public.posts(id) on delete cascade,
  message_id uuid references public.messages(id) on delete cascade,
  emoji text not null check (emoji in ('👍','❤️','😂','😮','😢','😡')),
  created_at timestamptz not null default now(),
  check ((post_id is null) <> (message_id is null))
);
create unique index if not exists reactions_post_unique on public.reactions (user_id, post_id) where post_id is not null;
create unique index if not exists reactions_msg_unique on public.reactions (user_id, message_id) where message_id is not null;

create table if not exists public.alliances (
  id uuid primary key default gen_random_uuid(),
  clan_id uuid not null references public.clans(id) on delete cascade,
  allied_clan_id uuid references public.clans(id) on delete cascade,
  external_name text,
  external_tag text,
  external_flag text,
  status text not null default 'pending' check (status in ('pending','accepted')),
  created_at timestamptz not null default now(),
  check (allied_clan_id is not null or external_name is not null)
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  actor_id uuid references public.profiles(id) on delete set null,
  type text not null default 'info',
  title text not null,
  body text not null default '',
  target_view text,
  target_id text,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications (user_id, is_read, created_at desc);

create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reported_user_id uuid references public.profiles(id) on delete set null,
  target_type text not null check (target_type in ('post','message','comment')),
  target_id uuid not null,
  content text not null default '',
  status text not null default 'open' check (status in ('open','resolved')),
  created_at timestamptz not null default now()
);

-- Estados / historias de 24 horas (foto o video de máx. 10 s para todos)
create table if not exists public.stories (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  media_url text not null,
  media_path text,
  media_type text not null check (media_type in ('image','video')),
  caption text not null default '',
  mentions jsonb not null default '[]'::jsonb,
  visibility text not null default 'public' check (visibility in ('public','friends','clan')),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  created_at timestamptz not null default now()
);
create index if not exists stories_expires_idx on public.stories (expires_at);
create index if not exists stories_author_idx on public.stories (author_id, created_at);

create table if not exists public.story_reactions (
  id uuid primary key default gen_random_uuid(),
  story_id uuid not null references public.stories(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null check (emoji in ('👍','❤️','😂','😮','😢','😡')),
  created_at timestamptz not null default now(),
  unique (story_id, user_id)
);

-- Likes de perfil: una persona puede dar like al mismo perfil cada
-- 10 minutos (validado por RPC like_profile; sin insert directo).
create table if not exists public.profile_likes (
  id uuid primary key default gen_random_uuid(),
  liker_id uuid not null references public.profiles(id) on delete cascade,
  profile_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
  -- sin check liker<>profile: el Super Admin sí puede darse like a sí mismo
);
create index if not exists profile_likes_pair_idx
  on public.profile_likes (liker_id, profile_id, created_at desc);
create index if not exists profile_likes_profile_idx
  on public.profile_likes (profile_id);

-- Imagen de fondo (temas completos) para BD ya existentes
alter table public.profiles add column if not exists bg_image_url text;
alter table public.profiles add column if not exists page_bg_image_url text;
alter table public.clans add column if not exists bg_image_url text;
alter table public.conversations add column if not exists bg_image_url text;
alter table public.posts add column if not exists pinned boolean not null default false;
-- Publicaciones con varias fotos tipo collage (máx. 10) para BD existentes
alter table public.posts add column if not exists media_urls jsonb not null default '[]'::jsonb;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'posts_media_urls_check') then
    alter table public.posts add constraint posts_media_urls_check
      check (jsonb_typeof(media_urls) = 'array' and jsonb_array_length(media_urls) <= 10);
  end if;
end $$;
update public.posts
   set media_urls = jsonb_build_array(jsonb_build_object(
         'url', media_url, 'path', media_path, 'type', media_type))
 where media_url is not null and media_type = 'image'
   and (media_urls is null or jsonb_array_length(media_urls) = 0);
-- (los videos viejos se quedan con media_url; el cliente ya los lee de ahí
-- y así el backfill no choca con el trigger de video solo-admin)
alter table public.posts add column if not exists is_notice boolean not null default false;
alter table public.messages add column if not exists duration_seconds numeric;
alter table public.profiles add column if not exists story_privacy text not null default 'public'
  check (story_privacy in ('public','friends','clan'));
alter table public.stories add column if not exists visibility text not null default 'public'
  check (visibility in ('public','friends','clan'));
-- Destino de la notificación (a dónde lleva al tocarla) para BD ya existentes
alter table public.notifications add column if not exists target_view text;
alter table public.notifications add column if not exists target_id text;
-- Tickets al Administrador: chat propio (kind='ticket') separado del
-- personal, con estado pendiente/aprobado/rechazado y motivo.
alter table public.conversations add column if not exists kind text not null default 'dm'
  check (kind in ('dm','group','clan','ticket'));
alter table public.conversations add column if not exists ticket_status text
  check (ticket_status in ('pending','approved','rejected'));
alter table public.conversations add column if not exists ticket_reason text;
update public.conversations set kind = type
  where type in ('group','clan') and kind = 'dm';
create index if not exists conversations_ticket_idx
  on public.conversations (kind, ticket_status);
-- Presencia en línea: última actividad (en línea si fue hace <= 1 minuto)
alter table public.profiles add column if not exists last_seen_at timestamptz;
alter table public.profiles add column if not exists profile_likes_count bigint not null default 0;
-- Backfill solo inicial (count=0): no pisar likes puestos/quitados por el
-- admin con admin_adjust_profile_likes al re-ejecutar el schema.
update public.profiles p set profile_likes_count =
  (select count(*) from public.profile_likes l where l.profile_id = p.id)
 where p.profile_likes_count = 0;
-- Responder a mensaje/comentario específico + etiquetar amigos (@)
alter table public.messages add column if not exists reply_to_id
  uuid references public.messages(id) on delete set null;
alter table public.messages add column if not exists mentions jsonb not null default '[]'::jsonb;
alter table public.comments add column if not exists reply_to_id
  uuid references public.comments(id) on delete set null;
alter table public.comments add column if not exists mentions jsonb not null default '[]'::jsonb;
alter table public.posts add column if not exists mentions jsonb not null default '[]'::jsonb;
alter table public.stories add column if not exists mentions jsonb not null default '[]'::jsonb;
-- El admin puede darse like a sí mismo: fuera el check viejo si existe
alter table public.profile_likes drop constraint if exists profile_likes_check;
create index if not exists profiles_last_seen_idx on public.profiles (last_seen_at desc);
create index if not exists posts_pinned_idx on public.posts (pinned desc, created_at desc);
create index if not exists posts_notice_idx on public.posts (is_notice, created_at desc);

-- Notas de audio en mensajes (BD ya existentes): media_type admite 'audio'
-- (las publicaciones NO llevan audio; su check sigue en image/video)
do $$
begin
  if exists (select 1 from pg_constraint where conname = 'messages_media_type_check') then
    alter table public.messages drop constraint messages_media_type_check;
  end if;
  alter table public.messages
    add constraint messages_media_type_check
    check (media_type in ('image','video','audio'));
end $$;

-- ============ FUNCIONES AUXILIARES ============
create or replace function public.is_super_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select is_super_admin from public.profiles where id = auth.uid()), false);
$$;

create or replace function public.is_clan_member(p_clan uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.clan_members
                 where clan_id = p_clan and user_id = auth.uid() and status = 'accepted');
$$;

create or replace function public.is_clan_staff(p_clan uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.clan_members
                 where clan_id = p_clan and user_id = auth.uid() and status = 'accepted'
                   and role in ('leader','subchief'));
$$;

create or replace function public.is_conv_member(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.conversation_members
                 where conversation_id = p_conv and user_id = auth.uid() and status = 'accepted')
      or exists (select 1 from public.conversations c
                 where c.id = p_conv and c.type = 'clan' and public.is_clan_member(c.clan_id));
$$;

-- ¿Ya existe este ID? (para el registro, antes de iniciar sesión)
create or replace function public.player_id_exists(p_player_id text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where lower(player_id) = lower(trim(p_player_id)));
$$;
grant execute on function public.player_id_exists(text) to anon, authenticated;

-- Contador público de usuarios en línea / registrados (pantalla de
-- inicio de sesión y registro, antes de entrar): solo números, sin datos
-- personales. En línea = actividad en los últimos 15 segundos (v60).
create or replace function public.online_stats()
returns table (en_linea integer, total integer)
language sql stable security definer set search_path = public as $$
  select
    (select count(*)::integer from public.profiles
      where last_seen_at > now() - interval '15 seconds'),
    (select count(*)::integer from public.profiles);
$$;
grant execute on function public.online_stats() to anon, authenticated;

-- ===== VELOCIDAD: índices de consultas frecuentes =====
create index if not exists posts_scope_notice_idx
  on public.posts (scope, is_notice, pinned desc, created_at desc);
create index if not exists posts_clan_idx
  on public.posts (scope, clan_id, created_at desc);
create index if not exists posts_author_idx
  on public.posts (author_id, created_at desc);
create index if not exists comments_post_idx
  on public.comments (post_id, created_at);
create index if not exists friendships_requester_idx
  on public.friendships (requester_id, status);
create index if not exists friendships_addressee_idx
  on public.friendships (addressee_id, status);
create index if not exists clan_members_user_idx
  on public.clan_members (user_id, status);
create index if not exists clan_members_clan_idx
  on public.clan_members (clan_id, status, role);
create index if not exists stories_active_idx
  on public.stories (expires_at, created_at);
create index if not exists reactions_post_idx
  on public.reactions (post_id);
create index if not exists reactions_message_idx
  on public.reactions (message_id);
create index if not exists conv_members_user_idx
  on public.conversation_members (user_id, status);
create index if not exists conversations_type_clan_idx
  on public.conversations (type, clan_id);
create index if not exists messages_unread_idx
  on public.messages (conversation_id, sender_id, created_at);

-- No leídos en UNA consulta (antes el cliente contaba chat por chat).
-- Incluye chats de clan de mis clanes aunque aún no tenga fila de miembro
-- (y todos los de clan para el Super Admin), igual que la lista de chats.
create or replace function public.unread_by_conversation()
returns table (conversation_id uuid, no_leidos bigint)
language sql stable security definer set search_path = public as $$
  with mis_chats as (
    select cm.conversation_id, cm.last_read_at
      from public.conversation_members cm
     where cm.user_id = auth.uid() and cm.status = 'accepted'
    union
    select c.id, coalesce(cm.last_read_at, 'epoch'::timestamptz)
      from public.conversations c
      left join public.conversation_members cm
        on cm.conversation_id = c.id and cm.user_id = auth.uid()
     where c.type = 'clan'
       and (public.is_super_admin() or public.is_clan_member(c.clan_id))
  )
  select mc.conversation_id, count(m.id)
    from mis_chats mc
    left join public.messages m
      on m.conversation_id = mc.conversation_id
     and m.sender_id <> auth.uid()
     and m.created_at > mc.last_read_at
   group by mc.conversation_id;
$$;
grant execute on function public.unread_by_conversation() to authenticated;

create or replace function public.unread_counts()
returns table (notificaciones bigint, mensajes bigint)
language sql stable security definer set search_path = public as $$
  select
    (select count(*) from public.notifications
      where user_id = auth.uid() and is_read = false),
    (select coalesce(sum(no_leidos), 0) from public.unread_by_conversation());
$$;
grant execute on function public.unread_counts() to authenticated;

-- Dar like a un perfil: cooldown 10 min por persona-perfil, validado
-- en BD. 👑 El Super Admin da like sin espera y también a sí mismo.
create or replace function public.like_profile(target uuid)
returns table (ok boolean, total bigint, wait_seconds integer)
language plpgsql security definer set search_path = public as $$
declare v_last timestamptz; v_total bigint; v_admin boolean;
begin
  if auth.uid() is null then raise exception 'Inicia sesión para dar like.'; end if;
  v_admin := public.is_super_admin();
  if target = auth.uid() and not v_admin then
    raise exception 'No puedes darte like a ti mismo.';
  end if;
  if not exists (select 1 from public.profiles where id = target) then
    raise exception 'Perfil no encontrado.';
  end if;
  if not v_admin then
    select max(created_at) into v_last from public.profile_likes
     where liker_id = auth.uid() and profile_id = target;
    if v_last is not null and v_last > now() - interval '10 minutes' then
      select profile_likes_count into v_total from public.profiles where id = target;
      return query select false, coalesce(v_total,0),
        ceil(extract(epoch from (v_last + interval '10 minutes' - now())))::integer;
      return;
    end if;
  end if;
  insert into public.profile_likes (liker_id, profile_id) values (auth.uid(), target);
  update public.profiles set profile_likes_count = profile_likes_count + 1
   where id = target returning profile_likes_count into v_total;
  return query select true, v_total, 0;
end $$;
grant execute on function public.like_profile(uuid) to authenticated;

-- 👑 Solo Super Admin: poner o quitar likes sin límite a cualquier
-- usuario (incluido él). delta suma/resta; set_exact pone el total
-- exacto. Nunca baja de 0. Devuelve el total nuevo.
create or replace function public.admin_adjust_profile_likes(
  target uuid, delta bigint default 0, set_exact bigint default null)
returns table (total bigint)
language plpgsql security definer set search_path = public as $$
declare v_total bigint;
begin
  if auth.uid() is null or not public.is_super_admin() then
    raise exception 'No puedes poner o quitar likes.';
  end if;
  if set_exact is not null and set_exact < 0 then
    raise exception 'La cantidad exacta no puede ser negativa.';
  end if;
  update public.profiles
     set profile_likes_count = greatest(0,
       case when set_exact is not null then set_exact
            else profile_likes_count + coalesce(delta,0) end)
   where id = target
   returning profile_likes_count into v_total;
  if v_total is null then raise exception 'Perfil no encontrado.'; end if;
  return query select v_total;
end $$;
grant execute on function public.admin_adjust_profile_likes(uuid, bigint, bigint) to authenticated;

-- Crear perfil automáticamente al registrarse en Auth
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, player_id, username, country, language)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'player_id', new.id::text),
          coalesce(new.raw_user_meta_data->>'username', 'Jugador'),
          coalesce(new.raw_user_meta_data->>'country', ''),
          coalesce(new.raw_user_meta_data->>'language', 'es'))
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Expiración de publicaciones: muro/clan con imagen 7 días, perfil 14 días
create or replace function public.set_post_expiry()
returns trigger language plpgsql as $$
begin
  if new.timer_hours is not null then
    -- v50: con temporizador manda el temporizador, aunque sea aviso/fijada
    new.expires_at := coalesce(new.expires_at,
                               now() + make_interval(hours => new.timer_hours));
  elsif new.is_notice or new.pinned then
    new.expires_at := null;
  elsif new.expires_at is null then
    if new.scope = 'profile' then new.expires_at := now() + interval '14 days';
    elsif new.media_url is not null
       or jsonb_array_length(coalesce(new.media_urls, '[]'::jsonb)) > 0
      then new.expires_at := now() + interval '7 days';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists posts_expiry on public.posts;
create trigger posts_expiry before insert on public.posts
  for each row execute function public.set_post_expiry();

-- Máximo 15 subjefes por clan
create or replace function public.check_subchief_limit()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.role = 'subchief' and new.status = 'accepted' and
     (select count(*) from public.clan_members
      where clan_id = new.clan_id and role = 'subchief' and status = 'accepted'
        and user_id <> new.user_id) >= 15 then
    raise exception 'Este clan ya tiene 15 subjefes (máximo).';
  end if;
  return new;
end $$;
drop trigger if exists clan_subchief_limit on public.clan_members;
create trigger clan_subchief_limit before insert or update on public.clan_members
  for each row execute function public.check_subchief_limit();

-- Solo el Super Admin sube videos (posts y mensajes)
create or replace function public.check_video_admin()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_media jsonb := coalesce(to_jsonb(new)->'media_urls', '[]'::jsonb);
begin
  if (new.media_type = 'video'
      or exists (select 1 from jsonb_array_elements(v_media) e
                  where e->>'type' = 'video'))
     and not public.is_super_admin() then
    raise exception 'No puedes subir videos. Solo puedes subir fotos.';
  end if;
  return new;
end $$;
drop trigger if exists posts_video_admin on public.posts;
create trigger posts_video_admin before insert or update on public.posts
  for each row execute function public.check_video_admin();
drop trigger if exists messages_video_admin on public.messages;
create trigger messages_video_admin before insert or update on public.messages
  for each row execute function public.check_video_admin();

-- Solo el Super Admin fija publicaciones y publica avisos
create or replace function public.check_pin_notice_admin()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' and (new.pinned or new.is_notice) and not public.is_super_admin() then
    raise exception 'No puedes fijar publicaciones ni publicar avisos.';
  end if;
  if tg_op = 'UPDATE' and ((new.pinned and not old.pinned) or (new.is_notice and not old.is_notice)
      or (old.pinned and not new.pinned) or (old.is_notice and not new.is_notice))
     and not public.is_super_admin() then
    raise exception 'No puedes fijar publicaciones ni publicar avisos.';
  end if;
  return new;
end $$;
drop trigger if exists posts_pin_notice_admin on public.posts;
create trigger posts_pin_notice_admin before insert or update on public.posts
  for each row execute function public.check_pin_notice_admin();

-- Tickets: solo el Super Admin aprueba/rechaza. Un ticket nace pendiente,
-- solo puede pasar a aprobado o rechazado, y ya resuelto no cambia.
create or replace function public.check_ticket_conversation()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return new; end if; -- SQL Editor / service role
  if tg_op = 'INSERT' then
    if new.kind = 'ticket' then
      if new.type <> 'dm' then
        raise exception 'Un chat de ticket debe ser de tipo dm.';
      end if;
      new.ticket_status := 'pending';
    elsif new.ticket_status is not null or new.ticket_reason is not null then
      raise exception 'Solo los chats de ticket tienen estado y motivo.';
    end if;
    return new;
  end if;
  -- UPDATE
  if (new.kind is distinct from old.kind
      or new.ticket_status is distinct from old.ticket_status
      or new.ticket_reason is distinct from old.ticket_reason)
     and not public.is_super_admin() then
    raise exception 'No puedes revisar este ticket.';
  end if;
  if old.kind = 'ticket' and new.kind <> 'ticket' then
    raise exception 'Un chat de ticket no puede convertirse en otro chat.';
  end if;
  if old.ticket_status in ('approved','rejected')
     and new.ticket_status is distinct from old.ticket_status then
    raise exception 'Este ticket ya fue revisado.';
  end if;
  if old.ticket_status = 'pending'
     and new.ticket_status not in ('pending','approved','rejected') then
    raise exception 'Estado de ticket no válido.';
  end if;
  return new;
end $$;
drop trigger if exists conversations_ticket_guard on public.conversations;
create trigger conversations_ticket_guard before insert or update on public.conversations
  for each row execute function public.check_ticket_conversation();

-- Mensajes en tickets: pendiente = solo el motivo inicial de quien lo
-- mandó (y el mensaje de rechazo del admin); rechazado = cerrado para
-- todos; aprobado = conversación normal.
create or replace function public.check_ticket_message()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_kind text; v_status text; v_creator uuid;
begin
  if auth.uid() is null then return new; end if;
  select kind, ticket_status, created_by into v_kind, v_status, v_creator
    from public.conversations where id = new.conversation_id;
  if v_kind is distinct from 'ticket' then return new; end if;
  if v_status = 'rejected' then
    raise exception '🎫 Ticket cerrado. Ya no se puede escribir en este chat.';
  end if;
  if v_status = 'pending' and not public.is_super_admin() then
    if new.sender_id = v_creator
       and not exists (select 1 from public.messages
                       where conversation_id = new.conversation_id) then
      return new; -- el motivo inicial del ticket
    end if;
    raise exception '🎫 Ticket pendiente de aprobación. Podrás escribir cuando el Administrador lo acepte.';
  end if;
  return new;
end $$;
drop trigger if exists messages_ticket_guard on public.messages;
create trigger messages_ticket_guard before insert on public.messages
  for each row execute function public.check_ticket_message();

-- ============ RPC ADMIN ============
-- Restablecer contraseña de un usuario (solo Super Admin)
create or replace function public.admin_set_password(p_user uuid, p_new_password text)
returns void language plpgsql security definer set search_path = public, auth, extensions as $$
begin
  if not public.is_super_admin() then raise exception 'No puedes hacer esto.'; end if;
  if char_length(p_new_password) < 6 then raise exception 'La contraseña debe tener al menos 6 caracteres.'; end if;
  update auth.users
     set encrypted_password = extensions.crypt(p_new_password, extensions.gen_salt('bf')),
         updated_at = now()
   where id = p_user;
end $$;
grant execute on function public.admin_set_password(uuid, text) to authenticated;

-- Cambiar el ID de un usuario (solo Super Admin); actualiza también su correo interno
create or replace function public.admin_change_player_id(p_user uuid, p_new_id text)
returns void language plpgsql security definer set search_path = public, auth as $$
begin
  if not public.is_super_admin() then raise exception 'No puedes hacer esto.'; end if;
  if exists (select 1 from public.profiles where lower(player_id) = lower(trim(p_new_id)) and id <> p_user) then
    raise exception 'Este ID ya está en uso.';
  end if;
  update public.profiles set player_id = trim(p_new_id) where id = p_user;
  update auth.users
     set email = 'id-' || encode(convert_to(trim(p_new_id), 'UTF8'), 'hex') || '@mo2social.app',
         updated_at = now()
   where id = p_user;
end $$;
grant execute on function public.admin_change_player_id(uuid, text) to authenticated;

-- Limpieza de expirados: filas + objetos de Storage asociados
create or replace function public.cleanup_expired()
returns integer language plpgsql security definer set search_path = public, storage as $$
declare n integer := 0; c integer;
begin
  -- Supabase bloquea borrar storage.objects por SQL; se intenta y si no
  -- deja, se borran igual las filas (los archivos se limpian por Storage API).
  begin
    delete from storage.objects o using public.posts p
     where p.expires_at < now()
       and o.bucket_id = 'media'
       and (o.name = p.media_path
            or exists (select 1
                         from jsonb_array_elements(coalesce(p.media_urls, '[]'::jsonb)) e
                        where e->>'path' = o.name));
  exception when others then null;
  end;
  delete from public.posts where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  begin
    delete from storage.objects o using public.messages m
     where m.expires_at < now() and m.media_path is not null
       and o.bucket_id = 'media' and o.name = m.media_path;
  exception when others then null;
  end;
  delete from public.messages where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  begin
    delete from storage.objects o using public.stories st
     where st.expires_at < now() and st.media_path is not null
       and o.bucket_id = 'media' and o.name = st.media_path;
  exception when others then null;
  end;
  delete from public.stories where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  delete from public.notifications where created_at < now() - interval '7 days';
  return n;
end $$;
grant execute on function public.cleanup_expired() to authenticated;

-- ============ RLS ============
alter table public.profiles enable row level security;
alter table public.clans enable row level security;
alter table public.clan_members enable row level security;
alter table public.friendships enable row level security;
alter table public.posts enable row level security;
alter table public.comments enable row level security;
alter table public.conversations enable row level security;
alter table public.conversation_members enable row level security;
alter table public.messages enable row level security;
alter table public.reactions enable row level security;
alter table public.alliances enable row level security;
alter table public.notifications enable row level security;
alter table public.reports enable row level security;
alter table public.stories enable row level security;
alter table public.story_reactions enable row level security;
alter table public.profile_likes enable row level security;

-- profiles: lectura para autenticados; cada quien edita el suyo (sin tocar
-- player_id, is_super_admin ni clan: eso lo hace el admin / flujos de clan);
-- el Super Admin puede todo.
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (true);
drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_super_admin())
  with check (public.is_super_admin() or (
    id = auth.uid()
    and player_id = (select player_id from public.profiles where id = auth.uid())
    and is_super_admin = (select is_super_admin from public.profiles where id = auth.uid())
    and suspended = (select suspended from public.profiles where id = auth.uid())
    and profile_likes_count = (select profile_likes_count from public.profiles where id = auth.uid())
  ));
drop policy if exists profiles_delete_admin on public.profiles;
create policy profiles_delete_admin on public.profiles for delete to authenticated
  using (public.is_super_admin());

-- clans
drop policy if exists clans_read on public.clans;
create policy clans_read on public.clans for select to authenticated using (true);
drop policy if exists clans_insert on public.clans;
create policy clans_insert on public.clans for insert to authenticated
  with check (leader_id = auth.uid());
drop policy if exists clans_update on public.clans;
create policy clans_update on public.clans for update to authenticated
  using (public.is_super_admin() or leader_id = auth.uid() or public.is_clan_staff(id))
  with check (public.is_super_admin() or leader_id = auth.uid() or public.is_clan_staff(id));
drop policy if exists clans_delete on public.clans;
create policy clans_delete on public.clans for delete to authenticated
  using (public.is_super_admin());

-- clan_members
drop policy if exists clan_members_read on public.clan_members;
create policy clan_members_read on public.clan_members for select to authenticated using (true);
drop policy if exists clan_members_insert on public.clan_members;
create policy clan_members_insert on public.clan_members for insert to authenticated
  with check (user_id = auth.uid() or public.is_super_admin() or public.is_clan_staff(clan_id));
drop policy if exists clan_members_update on public.clan_members;
create policy clan_members_update on public.clan_members for update to authenticated
  using (public.is_super_admin() or public.is_clan_staff(clan_id));
drop policy if exists clan_members_delete on public.clan_members;
create policy clan_members_delete on public.clan_members for delete to authenticated
  using (user_id = auth.uid() or public.is_super_admin() or public.is_clan_staff(clan_id));

-- friendships
drop policy if exists friendships_read on public.friendships;
create policy friendships_read on public.friendships for select to authenticated
  using (requester_id = auth.uid() or addressee_id = auth.uid() or public.is_super_admin());
drop policy if exists friendships_insert on public.friendships;
create policy friendships_insert on public.friendships for insert to authenticated
  with check (requester_id = auth.uid());
drop policy if exists friendships_update on public.friendships;
create policy friendships_update on public.friendships for update to authenticated
  using (requester_id = auth.uid() or addressee_id = auth.uid());
drop policy if exists friendships_delete on public.friendships;
create policy friendships_delete on public.friendships for delete to authenticated
  using (requester_id = auth.uid() or addressee_id = auth.uid() or public.is_super_admin());

-- posts: lectura autenticada (la visibilidad se filtra en la app y aquí por clan)
drop policy if exists posts_read on public.posts;
create policy posts_read on public.posts for select to authenticated using (
  public.is_super_admin() or author_id = auth.uid() or vis_public
  or (scope = 'clan' and public.is_clan_member(clan_id))
  or vis_clan and clan_id is not null and public.is_clan_member(clan_id)
  or vis_friends and exists (select 1 from public.friendships f where f.status = 'accepted'
       and ((f.requester_id = auth.uid() and f.addressee_id = author_id)
         or (f.addressee_id = auth.uid() and f.requester_id = author_id)))
);
drop policy if exists posts_insert on public.posts;
create policy posts_insert on public.posts for insert to authenticated
  with check (author_id = auth.uid());
drop policy if exists posts_update on public.posts;
create policy posts_update on public.posts for update to authenticated
  using (author_id = auth.uid() or public.is_super_admin()
         or (scope = 'clan' and public.is_clan_staff(clan_id)));
drop policy if exists posts_delete on public.posts;
create policy posts_delete on public.posts for delete to authenticated
  using (author_id = auth.uid() or public.is_super_admin()
         or (scope = 'clan' and public.is_clan_staff(clan_id)));

-- comments
drop policy if exists comments_read on public.comments;
create policy comments_read on public.comments for select to authenticated using (true);
drop policy if exists comments_insert on public.comments;
create policy comments_insert on public.comments for insert to authenticated
  with check (author_id = auth.uid());
drop policy if exists comments_update on public.comments;
create policy comments_update on public.comments for update to authenticated
  using (author_id = auth.uid() or public.is_super_admin());
drop policy if exists comments_delete on public.comments;
create policy comments_delete on public.comments for delete to authenticated
  using (author_id = auth.uid() or public.is_super_admin());

-- conversations / members / messages: solo participantes (o Super Admin)
drop policy if exists conversations_read on public.conversations;
create policy conversations_read on public.conversations for select to authenticated
  using (public.is_super_admin() or created_by = auth.uid() or public.is_conv_member(id)
         or exists (select 1 from public.conversation_members m
                    where m.conversation_id = id and m.user_id = auth.uid()));
drop policy if exists conversations_insert on public.conversations;
create policy conversations_insert on public.conversations for insert to authenticated
  with check (created_by = auth.uid());
drop policy if exists conversations_update on public.conversations;
create policy conversations_update on public.conversations for update to authenticated
  using (public.is_super_admin() or public.is_conv_member(id));
-- v44: borrar conversaciones (flujo de tickets: rechazar/concluir borra
-- el chat para ambos; mensajes y miembros caen en cascada). Solo admin.
drop policy if exists conversations_delete on public.conversations;
create policy conversations_delete on public.conversations for delete to authenticated
  using (public.is_super_admin());

drop policy if exists conv_members_read on public.conversation_members;
create policy conv_members_read on public.conversation_members for select to authenticated
  using (public.is_super_admin() or user_id = auth.uid() or public.is_conv_member(conversation_id));
drop policy if exists conv_members_insert on public.conversation_members;
create policy conv_members_insert on public.conversation_members for insert to authenticated
  with check (user_id = auth.uid() or public.is_super_admin()
              or exists (select 1 from public.conversations c
                         where c.id = conversation_id and c.created_by = auth.uid())
              or public.is_conv_member(conversation_id));
drop policy if exists conv_members_update on public.conversation_members;
create policy conv_members_update on public.conversation_members for update to authenticated
  using (user_id = auth.uid() or public.is_super_admin());
drop policy if exists conv_members_delete on public.conversation_members;
create policy conv_members_delete on public.conversation_members for delete to authenticated
  using (user_id = auth.uid() or public.is_super_admin());

drop policy if exists messages_read on public.messages;
create policy messages_read on public.messages for select to authenticated
  using (public.is_super_admin() or public.is_conv_member(conversation_id));
drop policy if exists messages_insert on public.messages;
create policy messages_insert on public.messages for insert to authenticated
  with check (sender_id = auth.uid()
              and (public.is_super_admin() or public.is_conv_member(conversation_id)));
drop policy if exists messages_update on public.messages;
create policy messages_update on public.messages for update to authenticated
  using (sender_id = auth.uid() or public.is_super_admin());
drop policy if exists messages_delete on public.messages;
create policy messages_delete on public.messages for delete to authenticated
  using (sender_id = auth.uid() or public.is_super_admin());

-- reactions
drop policy if exists reactions_read on public.reactions;
create policy reactions_read on public.reactions for select to authenticated using (true);
drop policy if exists reactions_write on public.reactions;
create policy reactions_write on public.reactions for all to authenticated
  using (user_id = auth.uid() or public.is_super_admin())
  with check (user_id = auth.uid());

-- alliances
drop policy if exists alliances_read on public.alliances;
create policy alliances_read on public.alliances for select to authenticated using (true);
drop policy if exists alliances_write on public.alliances;
create policy alliances_write on public.alliances for all to authenticated
  using (public.is_super_admin() or public.is_clan_staff(clan_id)
         or (allied_clan_id is not null and public.is_clan_staff(allied_clan_id)))
  with check (public.is_super_admin() or public.is_clan_staff(clan_id)
         or (allied_clan_id is not null and public.is_clan_staff(allied_clan_id)));

-- notifications: cada quien lee/edita las suyas; cualquiera puede crear para otro
drop policy if exists notifications_read on public.notifications;
create policy notifications_read on public.notifications for select to authenticated
  using (user_id = auth.uid() or public.is_super_admin());
drop policy if exists notifications_insert on public.notifications;
create policy notifications_insert on public.notifications for insert to authenticated
  with check (true);
drop policy if exists notifications_update on public.notifications;
create policy notifications_update on public.notifications for update to authenticated
  using (user_id = auth.uid() or public.is_super_admin());
drop policy if exists notifications_delete on public.notifications;
create policy notifications_delete on public.notifications for delete to authenticated
  using (user_id = auth.uid() or public.is_super_admin());

-- reports: reporta cualquiera; solo el Super Admin los ve/gestiona
drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports for insert to authenticated
  with check (reporter_id = auth.uid());
drop policy if exists reports_admin on public.reports;
create policy reports_admin on public.reports for all to authenticated
  using (public.is_super_admin()) with check (public.is_super_admin());

-- stories: privacidad real por RLS. Autor y Super Admin siempre;
-- 'public' todos los autenticados; 'friends' solo amigos aceptados del
-- autor; 'clan' solo miembros aceptados del mismo clan que el autor.
-- Expiradas: solo autor/admin. Video en historias: todos, máx. 10 s
-- (la duración la valida la app; aquí no aplica check_video_admin).
drop policy if exists stories_read on public.stories;
create policy stories_read on public.stories for select to authenticated
  using (
    author_id = auth.uid()
    or public.is_super_admin()
    or (
      expires_at > now()
      and (
        visibility = 'public'
        or (visibility = 'friends' and exists (
          select 1 from public.friendships f
          where f.status = 'accepted'
            and ((f.requester_id = author_id and f.addressee_id = auth.uid())
              or (f.addressee_id = author_id and f.requester_id = auth.uid()))
        ))
        or (visibility = 'clan' and exists (
          select 1
          from public.clan_members a
          join public.clan_members b on b.clan_id = a.clan_id
          where a.user_id = author_id and a.status = 'accepted'
            and b.user_id = auth.uid() and b.status = 'accepted'
        ))
      )
    )
  );
drop policy if exists stories_update on public.stories;
create policy stories_update on public.stories for update to authenticated
  using (author_id = auth.uid() or public.is_super_admin())
  with check (author_id = auth.uid() or public.is_super_admin());
drop policy if exists stories_insert on public.stories;
create policy stories_insert on public.stories for insert to authenticated
  with check (author_id = auth.uid());
drop policy if exists stories_delete on public.stories;
create policy stories_delete on public.stories for delete to authenticated
  using (author_id = auth.uid() or public.is_super_admin());

drop policy if exists story_reactions_read on public.story_reactions;
create policy story_reactions_read on public.story_reactions for select to authenticated
  using (exists (select 1 from public.stories st where st.id = story_id));
drop policy if exists story_reactions_insert on public.story_reactions;
create policy story_reactions_insert on public.story_reactions for insert to authenticated
  with check (user_id = auth.uid()
    and exists (select 1 from public.stories st where st.id = story_id));
drop policy if exists story_reactions_update on public.story_reactions;
create policy story_reactions_update on public.story_reactions for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists story_reactions_delete on public.story_reactions;
create policy story_reactions_delete on public.story_reactions for delete to authenticated
  using (user_id = auth.uid() or public.is_super_admin());

-- ============ STORAGE ============
insert into storage.buckets (id, name, public) values ('media', 'media', true)
on conflict (id) do update set public = true;

drop policy if exists media_read on storage.objects;
create policy media_read on storage.objects for select to public
  using (bucket_id = 'media');
drop policy if exists media_insert on storage.objects;
create policy media_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists media_update on storage.objects;
create policy media_update on storage.objects for update to authenticated
  using (bucket_id = 'media' and ((storage.foldername(name))[1] = auth.uid()::text or public.is_super_admin()));
drop policy if exists media_delete on storage.objects;
create policy media_delete on storage.objects for delete to authenticated
  using (bucket_id = 'media' and ((storage.foldername(name))[1] = auth.uid()::text or public.is_super_admin()));

-- ============ REALTIME ============
do $$
declare t text;
begin
  foreach t in array array['messages','notifications','posts','comments','reactions','friendships','clan_members','alliances','conversation_members','conversations','stories','story_reactions','profile_likes']
  loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null;
    end;
  end loop;
end $$;

-- ============ SUPER ADMIN (ejecutar DESPUÉS de que Miguel se registre) ============
-- update public.profiles set is_super_admin = true where player_id = 'ID_DE_MIGUEL';

-- profile_likes: solo lectura de mis propios likes (para el cooldown en
-- pantalla); insertar SOLO por RPC like_profile (sin política de insert,
-- update ni delete para usuarios).
drop policy if exists profile_likes_read_own on public.profile_likes;
create policy profile_likes_read_own on public.profile_likes for select to authenticated
  using (liker_id = auth.uid() or public.is_super_admin());

-- ===== v24: reacciones a comentarios (ver mo2-work/comentarios-v24.sql) =====
create table if not exists public.comment_reactions (
  id uuid primary key default gen_random_uuid(),
  comment_id uuid not null references public.comments(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null check (emoji in ('👍','❤️','😂','😮','😢','😡')),
  created_at timestamptz not null default now(),
  unique (comment_id, user_id)
);
create index if not exists comment_reactions_comment_idx
  on public.comment_reactions (comment_id);
alter table public.comment_reactions enable row level security;
drop policy if exists comment_reactions_read on public.comment_reactions;
create policy comment_reactions_read on public.comment_reactions
  for select to authenticated using (true);
drop policy if exists comment_reactions_insert on public.comment_reactions;
create policy comment_reactions_insert on public.comment_reactions
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists comment_reactions_update on public.comment_reactions;
create policy comment_reactions_update on public.comment_reactions
  for update to authenticated
  using (user_id = auth.uid() or public.is_super_admin())
  with check (user_id = auth.uid());
drop policy if exists comment_reactions_delete on public.comment_reactions;
create policy comment_reactions_delete on public.comment_reactions
  for delete to authenticated
  using (user_id = auth.uid() or public.is_super_admin());
grant select, insert, update, delete
  on public.comment_reactions to authenticated;
do $$
begin
  begin
    alter publication supabase_realtime add table public.comment_reactions;
  exception when duplicate_object then null;
  end;
end $$;
alter table public.comment_reactions replica identity full;

-- ===== v26: push al celular + limpieza semanal (ver mo2-work/push-v26.sql) =====
-- MO2 Social — Push al celular + limpieza semanal v26
-- Idempotente: se puede ejecutar varias veces. No borra datos de usuarios
-- (solo notificaciones de más de 7 días, que es lo pedido).
-- Orden de despliegue: 1) este SQL  2) Edge Function send-push + secrets
-- VAPID  3) insertar fila en push_config (ver final)  4) frontend con la
-- llave pública VAPID real. Sin esos pasos la app degrada sin romperse.

-- ===== Suscripciones push (una por dispositivo/navegador) =====
create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  user_agent text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx
  on public.push_subscriptions (user_id);

alter table public.push_subscriptions enable row level security;
drop policy if exists push_subs_read_own on public.push_subscriptions;
create policy push_subs_read_own on public.push_subscriptions
  for select to authenticated using (user_id = auth.uid());
drop policy if exists push_subs_insert_own on public.push_subscriptions;
create policy push_subs_insert_own on public.push_subscriptions
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists push_subs_update_own on public.push_subscriptions;
create policy push_subs_update_own on public.push_subscriptions
  for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists push_subs_delete_own on public.push_subscriptions;
create policy push_subs_delete_own on public.push_subscriptions
  for delete to authenticated using (user_id = auth.uid());
grant select, insert, update, delete
  on public.push_subscriptions to authenticated;

-- Registrar/reasignar la suscripción de ESTE dispositivo a mi cuenta.
-- (Si otra cuenta usó el mismo celular, el endpoint pasa a ser mío;
--  por eso es RPC security definer y no un upsert directo con RLS.)
create or replace function public.register_push_subscription(
  p_endpoint text, p_p256dh text, p_auth text, p_user_agent text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_endpoint is null or p_endpoint not like 'https://%'
     or length(coalesce(p_p256dh,'')) < 20
     or length(coalesce(p_auth,'')) < 10 then
    raise exception 'invalid_subscription';
  end if;
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth, user_agent)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_user_agent, 300))
  on conflict (endpoint) do update
    set user_id = excluded.user_id,
        p256dh = excluded.p256dh,
        auth = excluded.auth,
        user_agent = excluded.user_agent,
        updated_at = now();
end $$;
revoke all on function public.register_push_subscription(text,text,text,text)
  from public, anon;
grant execute on function public.register_push_subscription(text,text,text,text)
  to authenticated;

create or replace function public.unregister_push_subscription(p_endpoint text)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.push_subscriptions
   where endpoint = p_endpoint and user_id = auth.uid();
end $$;
revoke all on function public.unregister_push_subscription(text)
  from public, anon;
grant execute on function public.unregister_push_subscription(text)
  to authenticated;

-- ===== Config privada del webhook (sin políticas: nadie la lee por API;
-- solo se llena desde el SQL Editor con el rol postgres) =====
create table if not exists public.push_config (
  id integer primary key check (id = 1),
  function_url text,
  webhook_secret text
);
alter table public.push_config enable row level security;
revoke all on public.push_config from public, anon, authenticated;

-- ===== Al insertar una notificación, avisar a la Edge Function =====
-- Nunca rompe el insert: cualquier fallo (sin pg_net, sin config,
-- función caída) se traga y la notificación in-app queda igual.
create or replace function public.notify_push_on_insert()
returns trigger language plpgsql security definer
set search_path = public as $$
declare cfg record;
begin
  if NEW.actor_id is not null and NEW.actor_id = NEW.user_id then
    return NEW;
  end if;
  if not exists (select 1 from public.push_subscriptions
                  where user_id = NEW.user_id) then
    return NEW;
  end if;
  select function_url, webhook_secret into cfg
    from public.push_config where id = 1;
  if cfg.function_url is null or cfg.webhook_secret is null then
    return NEW;
  end if;
  begin
    perform net.http_post(
      cfg.function_url,
      jsonb_build_object('record', to_jsonb(NEW)),
      '{}'::jsonb,
      jsonb_build_object('Content-Type', 'application/json',
                         'x-push-secret', cfg.webhook_secret),
      5000);
  exception when others then null;
  end;
  return NEW;
end $$;
drop trigger if exists trg_notify_push on public.notifications;
create trigger trg_notify_push
  after insert on public.notifications
  for each row execute function public.notify_push_on_insert();

-- ===== Limpieza semanal: notificaciones de más de 7 días =====
create index if not exists notifications_created_idx
  on public.notifications (created_at);

create or replace function public.cleanup_old_notifications()
returns integer language plpgsql security definer
set search_path = public as $$
declare n integer;
begin
  delete from public.notifications
   where created_at < now() - interval '7 days';
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.cleanup_old_notifications() from public, anon;
grant execute on function public.cleanup_old_notifications() to authenticated;

-- cleanup_expired ahora también usa 7 días para notificaciones
-- (antes 30). El resto de la limpieza queda igual.
create or replace function public.cleanup_expired()
returns integer language plpgsql security definer
set search_path = public, storage as $$
declare n integer := 0; c integer;
begin
  begin
    delete from storage.objects o using public.posts p
     where p.expires_at < now()
       and o.bucket_id = 'media'
       and (o.name = p.media_path
            or exists (select 1
                         from jsonb_array_elements(coalesce(p.media_urls, '[]'::jsonb)) e
                        where e->>'path' = o.name));
  exception when others then null;
  end;
  delete from public.posts where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  begin
    delete from storage.objects o using public.messages m
     where m.expires_at < now() and m.media_path is not null
       and o.bucket_id = 'media' and o.name = m.media_path;
  exception when others then null;
  end;
  delete from public.messages where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  begin
    delete from storage.objects o using public.stories st
     where st.expires_at < now() and st.media_path is not null
       and o.bucket_id = 'media' and o.name = st.media_path;
  exception when others then null;
  end;
  delete from public.stories where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  delete from public.notifications where created_at < now() - interval '7 days';
  return n;
end $$;
grant execute on function public.cleanup_expired() to authenticated;

-- Cron diario si pg_cron está habilitado (si no, la app limpia al abrir).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    begin
      perform cron.unschedule('mo2-cleanup-notifications');
    exception when others then null;
    end;
    perform cron.schedule('mo2-cleanup-notifications', '17 4 * * *',
      'select public.cleanup_old_notifications()');
  end if;
exception when others then null;
end $$;

-- ===== PASO MANUAL tras desplegar la Edge Function send-push =====
-- (NO ejecutar con valores de ejemplo; usar la URL y el secreto reales,
--  el mismo secreto que PUSH_WEBHOOK_SECRET en los secrets de la función)
-- insert into public.push_config (id, function_url, webhook_secret)
-- values (1,
--   'https://otyailrwpuixnmoyyiln.supabase.co/functions/v1/send-push',
--   'EL_MISMO_SECRETO_QUE_PUSH_WEBHOOK_SECRET')
-- on conflict (id) do update
--   set function_url = excluded.function_url,
--       webhook_secret = excluded.webhook_secret;
-- Y habilitar la extensión pg_net (Dashboard > Database > Extensions)
-- si aún no está activa.

-- MO2 Social — Clan v27: alianzas solo líder/subjefes, avisos del clan,
-- dejar clan. Idempotente. No borra datos (salvo que el líder único deje
-- su clan con leave_clan(), que elimina ese clan vacío de miembros).

-- ===== Alianzas: SOLO líder/subjefes del clan involucrado =====
-- Ni siquiera el Super Admin, si no es líder/subjefe de ese clan.
drop policy if exists alliances_write on public.alliances;
drop policy if exists alliances_insert on public.alliances;
create policy alliances_insert on public.alliances
  for insert to authenticated
  with check (public.is_clan_staff(clan_id));
drop policy if exists alliances_update on public.alliances;
create policy alliances_update on public.alliances
  for update to authenticated
  using (allied_clan_id is not null and public.is_clan_staff(allied_clan_id))
  with check (allied_clan_id is not null and public.is_clan_staff(allied_clan_id));
drop policy if exists alliances_delete on public.alliances;
create policy alliances_delete on public.alliances
  for delete to authenticated
  using (public.is_clan_staff(clan_id)
         or (allied_clan_id is not null and public.is_clan_staff(allied_clan_id)));

-- Transiciones válidas (refuerzo además de RLS):
--  * solicitud a clan registrado nace 'pending' y la manda staff del origen
--  * aliado externo nace 'accepted' y lo agrega staff del clan
--  * aceptar: solo staff del clan destino, pending -> accepted, sin
--    cambiar los clanes de la alianza
create or replace function public.check_alliance_staff()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if not public.is_clan_staff(new.clan_id) then
      raise exception 'No puedes enviar alianzas. Solo el líder y los subjefes de este clan pueden hacerlo.';
    end if;
    if new.allied_clan_id is not null and new.status <> 'pending' then
      raise exception 'La solicitud de alianza debe nacer pendiente.';
    end if;
    if new.allied_clan_id is not null and new.allied_clan_id = new.clan_id then
      raise exception 'Un clan no puede aliarse consigo mismo.';
    end if;
    return new;
  end if;
  if tg_op = 'UPDATE' then
    if old.allied_clan_id is null
       or not public.is_clan_staff(old.allied_clan_id)
       or old.status <> 'pending' or new.status <> 'accepted'
       or new.clan_id <> old.clan_id
       or new.allied_clan_id is distinct from old.allied_clan_id then
      raise exception 'No puedes responder esta alianza. Solo el líder y los subjefes del clan destino pueden hacerlo.';
    end if;
    return new;
  end if;
  return new;
end $$;
drop trigger if exists alliances_staff_check on public.alliances;
create trigger alliances_staff_check
  before insert or update on public.alliances
  for each row execute function public.check_alliance_staff();

-- ===== Avisos del clan: líder/subjefes publican aviso en su clan =====
-- Fijar sigue siendo solo Super Admin; aviso en muro general también.
-- Aviso con scope='clan' lo puede publicar el staff de ese clan.
create or replace function public.check_pin_notice_admin()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_clan_notice boolean;
begin
  v_clan_notice := new.scope = 'clan' and new.clan_id is not null
                   and public.is_clan_staff(new.clan_id);
  if tg_op = 'INSERT' then
    if new.pinned and not public.is_super_admin() then
      raise exception 'No puedes fijar publicaciones.';
    end if;
    if new.is_notice and not public.is_super_admin() and not v_clan_notice then
      raise exception 'No puedes publicar avisos.';
    end if;
  end if;
  if tg_op = 'UPDATE' then
    if ((new.pinned and not old.pinned) or (old.pinned and not new.pinned))
       and not public.is_super_admin() then
      raise exception 'No puedes fijar publicaciones.';
    end if;
    if ((new.is_notice and not old.is_notice)
        or (old.is_notice and not new.is_notice))
       and not public.is_super_admin() and not v_clan_notice then
      raise exception 'No puedes publicar avisos.';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists posts_pin_notice_admin on public.posts;
create trigger posts_pin_notice_admin
  before insert or update on public.posts
  for each row execute function public.check_pin_notice_admin();

-- ===== Dejar clan (atómico) =====
-- Miembro/subjefe: sale. Líder con miembros: el liderazgo pasa al
-- subjefe aceptado más antiguo (o miembro más antiguo) y luego sale.
-- Líder único: se elimina el clan. Devuelve {left, new_leader_id,
-- clan_deleted} para que la app avise al nuevo líder.
create or replace function public.leave_clan(p_clan uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_role text;
  v_new_leader uuid;
  v_others integer;
begin
  if v_me is null then raise exception 'Inicia sesión.'; end if;
  select role into v_role from public.clan_members
   where clan_id = p_clan and user_id = v_me and status = 'accepted'
   for update;
  if v_role is null then raise exception 'No eres miembro de este clan.'; end if;

  select count(*) into v_others from public.clan_members
   where clan_id = p_clan and status = 'accepted' and user_id <> v_me;

  if v_role = 'leader' and v_others = 0 then
    delete from public.clans where id = p_clan;
    return jsonb_build_object('left', true, 'new_leader_id', null,
                              'clan_deleted', true);
  end if;

  if v_role = 'leader' then
    select user_id into v_new_leader from public.clan_members
     where clan_id = p_clan and status = 'accepted' and user_id <> v_me
     order by (role = 'subchief') desc, created_at asc
     limit 1;
    update public.clan_members set role = 'leader'
     where clan_id = p_clan and user_id = v_new_leader;
    update public.clans set leader_id = v_new_leader where id = p_clan;
  end if;

  delete from public.conversation_members cm
   using public.conversations c
   where cm.conversation_id = c.id and c.type = 'clan'
     and c.clan_id = p_clan and cm.user_id = v_me;
  delete from public.clan_members
   where clan_id = p_clan and user_id = v_me;

  return jsonb_build_object('left', true,
                            'new_leader_id', v_new_leader,
                            'clan_deleted', false);
end $$;
revoke all on function public.leave_clan(uuid) from public, anon;
grant execute on function public.leave_clan(uuid) to authenticated;


-- ===== v28: sonidos y gustos de avisos (ver sonidos-v28.sql) =====
-- MO2 Social — Sonidos y gustos de avisos v28
-- Idempotente: se puede ejecutar varias veces. No borra datos.
-- 1) Gustos push por usuario: qué tipos recibir (jsonb), de quiénes
--    NO (muted: ids de actor) y sonido elegido dentro de la app.
-- 2) El trigger de push (v26) respeta tipos y personas silenciadas
--    ANTES de llamar a la Edge Function: si no quiere ese tipo o
--    silenció a esa persona, no sale push (la notificación dentro
--    de la app SÍ queda guardada, como siempre).
-- 3) like_profile ahora también crea la notificación 'profile_like'
--    (protegida: si falla, el like NO se cae), para que la categoría
--    «Likes de perfil» funcione de verdad.
-- Orden: ejecutar este SQL y DESPUÉS publicar el frontend v28.
-- Sin este SQL el frontend degrada: gustos solo locales y sonido ok.

-- ===== Categoría de cada tipo real de notifications.type =====
-- messages:      message, message_reply
-- comments:      comment, comment_reply, reaction
-- mentions:      mention
-- friends:       friend_request, friend_accepted, group_invite
-- clan:          clan_request, clan_join, clan_accepted, clan_expelled,
--                clan_approved, clan_rejected, clan_leader,
--                alliance_request y mensajes cuyo destino es el chat
--                de un clan (conversations.type = 'clan')
-- stories:       new_story, story_reaction, story_comment
-- notices:       clan_notice, new_post
-- tickets:       ticket, ticket_approved, ticket_rejected
-- profile_likes: profile_like
-- system:        report y cualquier tipo futuro/desconocido
create or replace function public.notif_category(p_type text,
    p_target_view text, p_target_id text)
returns text language sql stable set search_path = public as $$
  select case
    when p_type in ('message','message_reply') then
      case when p_target_view = 'chat' and p_target_id is not null
            and exists (select 1 from public.conversations c
                         where c.id::text = p_target_id
                           and c.type = 'clan')
           then 'clan' else 'messages' end
    when p_type in ('comment','comment_reply','reaction') then 'comments'
    when p_type = 'mention' then 'mentions'
    when p_type in ('friend_request','friend_accepted','group_invite')
      then 'friends'
    when p_type in ('clan_request','clan_join','clan_accepted',
                    'clan_expelled','clan_approved','clan_rejected',
                    'clan_leader','alliance_request') then 'clan'
    when p_type in ('new_story','story_reaction','story_comment')
      then 'stories'
    when p_type in ('clan_notice','new_post') then 'notices'
    when p_type in ('ticket','ticket_approved','ticket_rejected')
      then 'tickets'
    when p_type = 'profile_like' then 'profile_likes'
    else 'system'
  end;
$$;
revoke all on function public.notif_category(text,text,text)
  from public, anon;
grant execute on function public.notif_category(text,text,text)
  to authenticated;

-- ===== Tabla de gustos (una fila por usuario) =====
create table if not exists public.push_prefs (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  types jsonb not null default '{}'::jsonb,
  muted uuid[] not null default '{}',
  sound text not null default 'classic',
  updated_at timestamptz not null default now()
);
alter table public.push_prefs enable row level security;
drop policy if exists push_prefs_read_own on public.push_prefs;
create policy push_prefs_read_own on public.push_prefs
  for select to authenticated using (user_id = auth.uid());
drop policy if exists push_prefs_write_own on public.push_prefs;
create policy push_prefs_write_own on public.push_prefs
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update, delete
  on public.push_prefs to authenticated;

-- Gustos por defecto: TODO activado, nadie silenciado, sonido clásico.
create or replace function public.default_push_prefs()
returns jsonb language sql immutable as $$
  select jsonb_build_object(
    'types', jsonb_build_object(
      'messages', true, 'comments', true, 'mentions', true,
      'friends', true, 'clan', true, 'stories', true, 'notices', true,
      'tickets', true, 'profile_likes', true, 'system', true),
    'muted', '[]'::jsonb,
    'sound', 'classic');
$$;
revoke all on function public.default_push_prefs() from public, anon;
grant execute on function public.default_push_prefs() to authenticated;

-- Leer MIS gustos (si no tengo fila, los de por defecto).
create or replace function public.get_push_prefs()
returns jsonb language plpgsql security definer
set search_path = public as $$
declare r public.push_prefs%rowtype; d jsonb := public.default_push_prefs();
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select * into r from public.push_prefs where user_id = auth.uid();
  if not found then return d; end if;
  return jsonb_build_object(
    'types', (d -> 'types') || coalesce(r.types, '{}'::jsonb),
    'muted', coalesce(to_jsonb(r.muted), '[]'::jsonb),
    'sound', coalesce(nullif(r.sound, ''), 'classic'));
end $$;
revoke all on function public.get_push_prefs() from public, anon;
grant execute on function public.get_push_prefs() to authenticated;

-- Guardar MIS gustos (valida categorías, sonido y tope de silenciados).
create or replace function public.set_push_prefs(
  p_types jsonb, p_muted uuid[], p_sound text)
returns jsonb language plpgsql security definer
set search_path = public as $$
declare
  v_cats text[] := array['messages','comments','mentions','friends',
    'clan','stories','notices','tickets','profile_likes','system'];
  v_sounds text[] := array['none','classic','bell','arcade','bubble',
    'crystal','wood','digital','soft','alert','madout'];
  v_types jsonb := '{}'::jsonb;
  v_muted uuid[] := '{}';
  c text;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  foreach c in array v_cats loop
    v_types := v_types || jsonb_build_object(c,
      coalesce((p_types ->> c)::boolean, true));
  end loop;
  if p_muted is not null then
    select coalesce(array_agg(distinct m), '{}') into v_muted
      from unnest(p_muted) as m
     where m is not null and m <> auth.uid();
    if array_length(v_muted, 1) > 500 then
      raise exception 'too_many_muted';
    end if;
  end if;
  insert into public.push_prefs (user_id, types, muted, sound)
  values (auth.uid(), v_types, v_muted,
          case when p_sound = any (v_sounds) then p_sound
               else 'classic' end)
  on conflict (user_id) do update
    set types = excluded.types, muted = excluded.muted,
        sound = excluded.sound, updated_at = now();
  return public.get_push_prefs();
end $$;
revoke all on function public.set_push_prefs(jsonb, uuid[], text)
  from public, anon;
grant execute on function public.set_push_prefs(jsonb, uuid[], text)
  to authenticated;

-- ===== El trigger de push respeta los gustos (v26 + v28) =====
-- Igual que v26, pero antes de llamar a la Edge Function revisa:
-- tipo desactivado o actor silenciado => NO sale push. Nunca rompe
-- el insert: la notificación dentro de la app queda igual.
create or replace function public.notify_push_on_insert()
returns trigger language plpgsql security definer
set search_path = public as $$
declare cfg record; prefs public.push_prefs%rowtype; v_cat text;
begin
  if NEW.actor_id is not null and NEW.actor_id = NEW.user_id then
    return NEW;
  end if;
  if not exists (select 1 from public.push_subscriptions
                  where user_id = NEW.user_id) then
    return NEW;
  end if;
  -- Gustos del dueño de la notificación (sin fila = todo activado)
  select * into prefs from public.push_prefs where user_id = NEW.user_id;
  if found then
    if NEW.actor_id is not null and NEW.actor_id = any (prefs.muted) then
      return NEW; -- persona silenciada: sin push (en la app sí queda)
    end if;
    v_cat := public.notif_category(NEW.type, NEW.target_view,
                                   NEW.target_id);
    if coalesce((prefs.types ->> v_cat)::boolean, true) = false then
      return NEW; -- tipo desactivado: sin push
    end if;
  end if;
  select function_url, webhook_secret into cfg
    from public.push_config where id = 1;
  if cfg.function_url is null or cfg.webhook_secret is null then
    return NEW;
  end if;
  begin
    perform net.http_post(
      cfg.function_url,
      jsonb_build_object('record', to_jsonb(NEW)),
      '{}'::jsonb,
      jsonb_build_object('Content-Type', 'application/json',
                         'x-push-secret', cfg.webhook_secret),
      5000);
  exception when others then null;
  end;
  return NEW;
end $$;
drop trigger if exists trg_notify_push on public.notifications;
create trigger trg_notify_push
  after insert on public.notifications
  for each row execute function public.notify_push_on_insert();

-- ===== Likes de perfil: ahora también avisan (tipo profile_like) =====
-- Mismo cuerpo que la versión vigente; solo se agrega, protegido con
-- exception, el insert en notifications tras un like exitoso (el
-- admin dándose like a sí mismo no se avisa a sí mismo).
create or replace function public.like_profile(target uuid)
returns table (ok boolean, total bigint, wait_seconds integer)
language plpgsql security definer set search_path = public as $$
declare v_last timestamptz; v_total bigint; v_admin boolean;
begin
  if auth.uid() is null then raise exception 'Inicia sesión para dar like.'; end if;
  v_admin := public.is_super_admin();
  if target = auth.uid() and not v_admin then
    raise exception 'No puedes darte like a ti mismo.';
  end if;
  if not exists (select 1 from public.profiles where id = target) then
    raise exception 'Perfil no encontrado.';
  end if;
  if not v_admin then
    select max(created_at) into v_last from public.profile_likes
     where liker_id = auth.uid() and profile_id = target;
    if v_last is not null and v_last > now() - interval '10 minutes' then
      select profile_likes_count into v_total from public.profiles where id = target;
      return query select false, coalesce(v_total,0),
        ceil(extract(epoch from (v_last + interval '10 minutes' - now())))::integer;
      return;
    end if;
  end if;
  insert into public.profile_likes (liker_id, profile_id) values (auth.uid(), target);
  update public.profiles set profile_likes_count = profile_likes_count + 1
   where id = target returning profile_likes_count into v_total;
  if target <> auth.uid() then
    begin
      insert into public.notifications
        (user_id, actor_id, type, title, body, target_view, target_id)
      values (target, auth.uid(), 'profile_like',
        '❤️ Nuevo like en tu perfil',
        'Alguien dio like a tu perfil. Ya tienes ' ||
          coalesce(v_total, 0) || ' likes.',
        'profile', target::text);
    exception when others then null; -- el like nunca se cae por el aviso
    end;
  end if;
  return query select true, v_total, 0;
end $$;
grant execute on function public.like_profile(uuid) to authenticated;

-- ===== v48: «Eliminar para mí» en los mensajes (ver ocultar-mensajes-v48.sql) =====
-- Borrado estilo WhatsApp: además de «Eliminar para todos» (el delete de
-- siempre), cada usuario puede OCULTAR un mensaje solo para sí mismo.
-- El mensaje no se borra: se guarda una fila aquí y la app deja de
-- mostrárselo a ese usuario. Los demás lo siguen viendo normal.
create table if not exists public.message_hidden (
  user_id uuid not null references public.profiles(id) on delete cascade,
  message_id uuid not null references public.messages(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, message_id)
);
create index if not exists message_hidden_msg_idx
  on public.message_hidden (message_id);
alter table public.message_hidden enable row level security;
-- RLS: cada quien solo ve / crea / borra SUS propias filas.
drop policy if exists message_hidden_read_own on public.message_hidden;
create policy message_hidden_read_own on public.message_hidden
  for select to authenticated
  using (user_id = auth.uid());
drop policy if exists message_hidden_insert_own on public.message_hidden;
create policy message_hidden_insert_own on public.message_hidden
  for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists message_hidden_delete_own on public.message_hidden;
create policy message_hidden_delete_own on public.message_hidden
  for delete to authenticated
  using (user_id = auth.uid());
grant select, insert, delete on public.message_hidden to authenticated;

-- ===== v52: «Borrar chat completo» solo para mí (ver borrar-chat-v52.sql) =====
-- No borra ningún mensaje: guarda el momento en que YO borré el chat
-- (cleared_at) y la app deja de mostrarme los mensajes anteriores o
-- iguales a ese momento. Los demás siguen viendo el chat completo, y
-- si llega un mensaje nuevo el chat reaparece para mí solo con lo nuevo.
create table if not exists public.conversation_cleared (
  user_id uuid not null references public.profiles(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  cleared_at timestamptz not null default now(),
  primary key (user_id, conversation_id)
);
create index if not exists conversation_cleared_conv_idx
  on public.conversation_cleared (conversation_id);
alter table public.conversation_cleared enable row level security;
-- RLS: cada quien solo ve / crea / actualiza / borra SUS propias filas.
drop policy if exists conversation_cleared_read_own on public.conversation_cleared;
create policy conversation_cleared_read_own on public.conversation_cleared
  for select to authenticated
  using (user_id = auth.uid());
drop policy if exists conversation_cleared_insert_own on public.conversation_cleared;
create policy conversation_cleared_insert_own on public.conversation_cleared
  for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists conversation_cleared_update_own on public.conversation_cleared;
create policy conversation_cleared_update_own on public.conversation_cleared
  for update to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());
drop policy if exists conversation_cleared_delete_own on public.conversation_cleared;
create policy conversation_cleared_delete_own on public.conversation_cleared
  for delete to authenticated
  using (user_id = auth.uid());
grant select, insert, update, delete on public.conversation_cleared to authenticated;

-- ============================================================
-- v57: notificaciones de mensajes sin duplicar (ver
-- notificaciones-sin-duplicar-v57.sql para la explicación
-- completa). Al insertar una notificación de mensaje se borran
-- las anteriores NO LEÍDAS del mismo destinatario, tipo y
-- conversación: queda solo la última. SECURITY DEFINER porque
-- quien inserta es el remitente y las filas a borrar son del
-- destinatario (la RLS de borrado solo permite las propias).
-- ============================================================
create or replace function public.dedupe_message_notifications()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.type in ('message','message_reply') and new.target_id is not null then
    delete from public.notifications n
     where n.user_id = new.user_id
       and n.type = new.type
       and n.target_id = new.target_id
       and n.is_read = false;
  end if;
  return new;
end;
$$;
drop trigger if exists trg_dedupe_message_notifications on public.notifications;
create trigger trg_dedupe_message_notifications
  before insert on public.notifications
  for each row execute function public.dedupe_message_notifications();
create index if not exists notifications_msg_dedupe_idx
  on public.notifications (user_id, type, target_id)
  where is_read = false;


-- ============================================================
-- v66: invitar integrantes al clan (solo líder/subjefes).
-- Contenido idéntico a clan-invitar-v66.sql (archivo suelto).
-- ============================================================
-- MO2 Social — Clan v66: INVITAR integrantes al clan, solo líder y
-- sublíderes de ESE clan. Idempotente. No borra datos.
--
-- Diseño (consistente con alianzas v27):
--  * Ni siquiera el Super Admin puede invitar si no es líder/subjefe
--    de ese clan: la validación de staff se hace EN EL SERVIDOR con
--    public.is_clan_staff() dentro de la RPC (no solo en el frontend).
--  * Tabla propia public.clan_invites (no se reutiliza clan_members
--    'pending', que es para SOLICITUDES de ingreso del propio jugador;
--    una invitación es al revés: la manda el staff y la responde el
--    invitado).
--  * Sin duplicadas: índice único parcial (clan_id, invited_id)
--    donde status='pending' + chequeo previo en la RPC.
--  * Todo el flujo va por RPCs SECURITY DEFINER; la tabla no tiene
--    políticas de INSERT/UPDATE/DELETE para clientes.
--  * Notificaciones: al invitar -> al invitado, tipo 'clan_invite'
--    (target_view='clan_invite', target_id = id de la invitación),
--    creada DENTRO de la RPC para que salga también el push
--    (trg_notify_push) con categoría 'clan'. Al aceptar -> al staff
--    del clan, tipo 'clan_invite_accepted'. Al rechazar -> a quien
--    invitó, tipo 'clan_invite_rejected'.
-- Orden: ejecutar este SQL y DESPUÉS publicar el frontend v66.
-- Sin este SQL el frontend degrada: el botón «Invitar» avisa que la
-- función aún no está disponible y no rompe nada.

-- ===== Tabla de invitaciones =====
create table if not exists public.clan_invites (
  id uuid primary key default gen_random_uuid(),
  clan_id uuid not null references public.clans(id) on delete cascade,
  invited_id uuid not null references public.profiles(id) on delete cascade,
  invited_by uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending','accepted','rejected')),
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  check (invited_id <> invited_by)
);
create index if not exists clan_invites_invited_idx
  on public.clan_invites (invited_id, status, created_at desc);
create index if not exists clan_invites_clan_idx
  on public.clan_invites (clan_id, status, created_at desc);
-- Una sola invitación pendiente por jugador y clan.
create unique index if not exists clan_invites_one_pending
  on public.clan_invites (clan_id, invited_id) where status = 'pending';

alter table public.clan_invites enable row level security;
-- Lectura: el invitado ve las suyas; quien invitó ve las que mandó;
-- el staff del clan ve las de su clan. Sin políticas de escritura:
-- todo pasa por las RPCs SECURITY DEFINER de abajo.
drop policy if exists clan_invites_read on public.clan_invites;
create policy clan_invites_read on public.clan_invites
  for select to authenticated
  using (invited_id = auth.uid()
         or invited_by = auth.uid()
         or public.is_clan_staff(clan_id));

-- Tiempo real (guardado, como en v63): por si el cliente la escucha.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                      where pubname = 'supabase_realtime'
                        and schemaname = 'public'
                        and tablename = 'clan_invites') then
    alter publication supabase_realtime add table public.clan_invites;
  end if;
end $$;

-- ===== Invitar (solo staff del clan, validado en servidor) =====
create or replace function public.invite_to_clan(p_clan uuid, p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_clan public.clans%rowtype;
  v_target public.profiles%rowtype;
  v_invite uuid;
begin
  if v_me is null then raise exception 'Inicia sesión.'; end if;
  -- SOLO líder/subjefes de ESE clan (is_clan_staff NO incluye al
  -- Super Admin por ser admin: igual que las alianzas en v27).
  if not public.is_clan_staff(p_clan) then
    raise exception 'No puedes invitar a este clan. Solo el líder y los subjefes de este clan pueden hacerlo.';
  end if;
  select * into v_clan from public.clans where id = p_clan;
  if v_clan.id is null or v_clan.status <> 'approved' then
    raise exception 'Este clan no está disponible.';
  end if;
  if p_user = v_me then
    raise exception 'No puedes invitarte a ti mismo.';
  end if;
  select * into v_target from public.profiles where id = p_user;
  if v_target.id is null then raise exception 'Ese jugador no existe.'; end if;

  if exists (select 1 from public.clan_members
              where clan_id = p_clan and user_id = p_user
                and status = 'accepted') then
    raise exception 'Ese jugador ya es miembro de este clan.';
  end if;
  if exists (select 1 from public.clan_members
              where clan_id = p_clan and user_id = p_user
                and status = 'pending') then
    raise exception 'Ese jugador ya pidió unirse a este clan. Revisa las solicitudes de ingreso en los ajustes del clan.';
  end if;

  -- Sin duplicadas: si ya hay una pendiente, se devuelve tal cual.
  select id into v_invite from public.clan_invites
   where clan_id = p_clan and invited_id = p_user and status = 'pending';
  if v_invite is not null then
    return jsonb_build_object('ok', true, 'already', true,
                              'invite_id', v_invite);
  end if;

  insert into public.clan_invites (clan_id, invited_id, invited_by)
  values (p_clan, p_user, v_me)
  returning id into v_invite;

  -- Aviso al invitado (dentro de la RPC: también dispara el push).
  insert into public.notifications
    (user_id, actor_id, type, title, body, target_view, target_id)
  values
    (p_user, v_me, 'clan_invite',
     (select username from public.profiles where id = v_me)
       || ' te invitó a su clan ' || v_clan.name || ' [' || v_clan.tag || ']',
     'Toca «Aceptar» para unirte al clan o «Rechazar» si no quieres entrar.',
     'clan_invite', v_invite::text);

  return jsonb_build_object('ok', true, 'invited', true,
                            'invite_id', v_invite);
end $$;
revoke all on function public.invite_to_clan(uuid, uuid) from public, anon;
grant execute on function public.invite_to_clan(uuid, uuid) to authenticated;

-- ===== Responder una invitación (solo el invitado) =====
create or replace function public.answer_clan_invite(p_invite uuid,
                                                     p_accept boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_inv public.clan_invites%rowtype;
  v_clan public.clans%rowtype;
  v_my_name text;
  s record;
begin
  if v_me is null then raise exception 'Inicia sesión.'; end if;
  select * into v_inv from public.clan_invites
   where id = p_invite for update;
  if v_inv.id is null then raise exception 'Esta invitación ya no existe.'; end if;
  if v_inv.invited_id <> v_me then
    raise exception 'Esta invitación no es para ti.';
  end if;
  if v_inv.status <> 'pending' then
    raise exception 'Esta invitación ya fue respondida.';
  end if;
  select * into v_clan from public.clans where id = v_inv.clan_id;
  select username into v_my_name from public.profiles where id = v_me;

  if p_accept then
    if v_clan.id is null or v_clan.status <> 'approved' then
      raise exception 'Este clan ya no está disponible.';
    end if;
    -- Entra como miembro aceptado. Si tenía fila (p. ej. solicitud
    -- pendiente creada después de la invitación), se acepta esa fila
    -- sin tocar un rol de staff que ya tuviera.
    insert into public.clan_members (clan_id, user_id, role, status)
    values (v_inv.clan_id, v_me, 'member', 'accepted')
    on conflict (clan_id, user_id)
      do update set status = 'accepted';
    update public.clan_invites
       set status = 'accepted', responded_at = now()
     where id = p_invite;
    -- Aviso al staff del clan (líder y subjefes, menos yo).
    for s in
      select user_id from public.clan_members
       where clan_id = v_inv.clan_id and status = 'accepted'
         and role in ('leader','subchief') and user_id <> v_me
    loop
      insert into public.notifications
        (user_id, actor_id, type, title, body, target_view, target_id)
      values
        (s.user_id, v_me, 'clan_invite_accepted',
         v_my_name || ' aceptó la invitación y se unió al clan '
           || v_clan.name || ' [' || v_clan.tag || ']',
         '', 'clan', v_inv.clan_id::text);
    end loop;
    return jsonb_build_object('ok', true, 'accepted', true,
                              'clan_id', v_inv.clan_id);
  end if;

  update public.clan_invites
     set status = 'rejected', responded_at = now()
   where id = p_invite;
  -- Aviso solo a quien lo había invitado.
  insert into public.notifications
    (user_id, actor_id, type, title, body, target_view, target_id)
  values
    (v_inv.invited_by, v_me, 'clan_invite_rejected',
     v_my_name || ' rechazó la invitación al clan '
       || v_clan.name || ' [' || v_clan.tag || ']',
     '', 'clan', v_inv.clan_id::text);
  return jsonb_build_object('ok', true, 'accepted', false,
                            'clan_id', v_inv.clan_id);
end $$;
revoke all on function public.answer_clan_invite(uuid, boolean)
  from public, anon;
grant execute on function public.answer_clan_invite(uuid, boolean)
  to authenticated;

-- ===== Categoría push/sonido: los tipos nuevos son de 'clan' =====
-- Misma definición vigente (v28/schema) + clan_invite,
-- clan_invite_accepted y clan_invite_rejected en la lista de clan.
create or replace function public.notif_category(p_type text,
    p_target_view text, p_target_id text)
returns text language sql stable set search_path = public as $$
  select case
    when p_type in ('message','message_reply') then
      case when p_target_view = 'chat' and p_target_id is not null
            and exists (select 1 from public.conversations c
                         where c.id::text = p_target_id
                           and c.type = 'clan')
           then 'clan' else 'messages' end
    when p_type in ('comment','comment_reply','reaction') then 'comments'
    when p_type = 'mention' then 'mentions'
    when p_type in ('friend_request','friend_accepted','group_invite')
      then 'friends'
    when p_type in ('clan_request','clan_join','clan_accepted',
                    'clan_expelled','clan_approved','clan_rejected',
                    'clan_leader','alliance_request',
                    'clan_invite','clan_invite_accepted',
                    'clan_invite_rejected') then 'clan'
    when p_type in ('new_story','story_reaction','story_comment')
      then 'stories'
    when p_type in ('clan_notice','new_post') then 'notices'
    when p_type in ('ticket','ticket_approved','ticket_rejected')
      then 'tickets'
    when p_type = 'profile_like' then 'profile_likes'
    else 'system'
  end;
$$;
revoke all on function public.notif_category(text,text,text)
  from public, anon;
grant execute on function public.notif_category(text,text,text)
  to authenticated;


-- ===== v68: pasar liderazgo del clan (ver clan-transferir-v68.sql) =====
-- MO2 Social — Clan v68: PASAR LIDERAZGO del clan a otro integrante.
-- Idempotente. No borra datos.
--
-- Diseño (consistente con alianzas v27 e invitar v66):
--  * SOLO el líder ACTUAL del clan puede transferir: la validación
--    se hace EN EL SERVIDOR dentro de la RPC (no basta el frontend).
--    Ni los sublíderes ni el Super Admin (por ser admin) pueden
--    transferir un liderazgo que no es suyo.
--  * El destino debe ser un miembro ACEPTADO del clan (member o
--    subchief). Los roles se intercambian en UNA sola operación
--    (la función es atómica): destino -> 'leader', líder anterior
--    -> 'subchief'. Sin filas duplicadas de líder: antes de cerrar,
--    cualquier OTRA fila 'leader' aceptada del clan (dato viejo o
--    corrupto) baja a 'subchief'.
--  * Se sincroniza también public.clans.leader_id (lo usan las
--    políticas RLS de clans, igual que leave_clan v27) y
--    public.profiles.clan_role de ambos jugadores.
--  * Notificaciones creadas DENTRO de la RPC (disparan el push por
--    trg_notify_push, categoría 'clan'):
--      - Al nuevo líder: tipo 'clan_leader' (el mismo que usa
--        leave_clan cuando el liderazgo pasa solo).
--      - Aviso al resto del clan (miembros aceptados, menos el
--        líder anterior y el nuevo líder): tipo 'clan_leadership'.
-- Orden: ejecutar este SQL y DESPUÉS publicar el frontend v68.
-- Sin este SQL el frontend degrada: el botón «Pasar liderazgo»
-- avisa que la función aún no está disponible y no rompe nada.

-- ===== Transferir liderazgo (solo el líder actual, en servidor) =====
create or replace function public.transfer_clan_leadership(p_clan uuid,
                                                           p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_clan public.clans%rowtype;
  v_my_name text;
  v_new_name text;
  v_target_role text;
  s record;
begin
  if v_me is null then raise exception 'Inicia sesión.'; end if;

  select * into v_clan from public.clans where id = p_clan;
  if v_clan.id is null or v_clan.status <> 'approved' then
    raise exception 'Este clan no está disponible.';
  end if;
  if p_user = v_me then
    raise exception 'Ya eres el líder de este clan.';
  end if;

  -- SOLO el líder ACTUAL (fila aceptada con role='leader').
  -- is_clan_staff NO sirve aquí: incluye sublíderes; y el Super
  -- Admin no transfiere liderazgos ajenos.
  if not exists (select 1 from public.clan_members
                  where clan_id = p_clan and user_id = v_me
                    and status = 'accepted' and role = 'leader') then
    raise exception 'No puedes pasar el liderazgo. Solo el líder actual de este clan puede hacerlo.';
  end if;

  -- El destino debe ser miembro ACEPTADO del clan (member/subchief).
  select role into v_target_role from public.clan_members
   where clan_id = p_clan and user_id = p_user and status = 'accepted'
   for update;
  if v_target_role is null then
    raise exception 'Ese jugador no es miembro aceptado de este clan.';
  end if;
  if v_target_role = 'leader' then
    raise exception 'Ese jugador ya es el líder de este clan.';
  end if;

  select username into v_my_name from public.profiles where id = v_me;
  select username into v_new_name from public.profiles where id = p_user;

  -- Intercambio de roles en una sola operación (función atómica):
  -- yo bajo a sublíder y el destino sube a líder.
  update public.clan_members set role = 'subchief'
   where clan_id = p_clan and user_id = v_me and status = 'accepted';
  update public.clan_members set role = 'leader'
   where clan_id = p_clan and user_id = p_user and status = 'accepted';
  -- Sin duplicados: cualquier OTRO 'leader' aceptado que quedara
  -- (dato viejo/corrupto) baja a sublíder; queda UN solo líder.
  update public.clan_members set role = 'subchief'
   where clan_id = p_clan and status = 'accepted' and role = 'leader'
     and user_id <> p_user;

  -- Sincronía con clans.leader_id (RLS de clans) y profiles.clan_role.
  update public.clans set leader_id = p_user where id = p_clan;
  update public.profiles set clan_role = 'leader'
   where id = p_user and clan_id = p_clan;
  update public.profiles set clan_role = 'subchief'
   where id = v_me and clan_id = p_clan;

  -- Aviso al nuevo líder (también dispara el push, categoría clan).
  insert into public.notifications
    (user_id, actor_id, type, title, body, target_view, target_id)
  values
    (p_user, v_me, 'clan_leader',
     '👑 ' || v_my_name || ' te pasó el liderazgo del clan '
       || v_clan.name || ' [' || v_clan.tag || ']',
     'Ahora eres el líder del clan: tienes todos sus permisos. '
       || v_my_name || ' quedó como sublíder ⭐.',
     'clan', p_clan::text);

  -- Aviso al resto del clan (aceptados, menos los dos protagonistas).
  for s in
    select user_id from public.clan_members
     where clan_id = p_clan and status = 'accepted'
       and user_id not in (v_me, p_user)
  loop
    insert into public.notifications
      (user_id, actor_id, type, title, body, target_view, target_id)
    values
      (s.user_id, v_me, 'clan_leadership',
       '👑 ' || v_new_name || ' es el nuevo líder del clan '
         || v_clan.name || ' [' || v_clan.tag || ']',
       v_my_name || ' le pasó el liderazgo. '
         || v_my_name || ' ahora es sublíder ⭐ del clan.',
       'clan', p_clan::text);
  end loop;

  return jsonb_build_object('ok', true, 'clan_id', p_clan,
                            'new_leader_id', p_user,
                            'previous_leader_id', v_me);
end $$;
revoke all on function public.transfer_clan_leadership(uuid, uuid)
  from public, anon;
grant execute on function public.transfer_clan_leadership(uuid, uuid)
  to authenticated;

-- ===== Categoría push/sonido: 'clan_leadership' también es 'clan' =====
-- Misma definición vigente (v66) + clan_leadership en la lista de
-- clan. ('clan_leader' ya estaba en la categoría.)
create or replace function public.notif_category(p_type text,
    p_target_view text, p_target_id text)
returns text language sql stable set search_path = public as $$
  select case
    when p_type in ('message','message_reply') then
      case when p_target_view = 'chat' and p_target_id is not null
            and exists (select 1 from public.conversations c
                         where c.id::text = p_target_id
                           and c.type = 'clan')
           then 'clan' else 'messages' end
    when p_type in ('comment','comment_reply','reaction') then 'comments'
    when p_type = 'mention' then 'mentions'
    when p_type in ('friend_request','friend_accepted','group_invite')
      then 'friends'
    when p_type in ('clan_request','clan_join','clan_accepted',
                    'clan_expelled','clan_approved','clan_rejected',
                    'clan_leader','clan_leadership','alliance_request',
                    'clan_invite','clan_invite_accepted',
                    'clan_invite_rejected') then 'clan'
    when p_type in ('new_story','story_reaction','story_comment')
      then 'stories'
    when p_type in ('clan_notice','new_post') then 'notices'
    when p_type in ('ticket','ticket_approved','ticket_rejected')
      then 'tickets'
    when p_type = 'profile_like' then 'profile_likes'
    else 'system'
  end;
$$;
revoke all on function public.notif_category(text,text,text)
  from public, anon;
grant execute on function public.notif_category(text,text,text)
  to authenticated;
