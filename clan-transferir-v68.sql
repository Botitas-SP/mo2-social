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
