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
