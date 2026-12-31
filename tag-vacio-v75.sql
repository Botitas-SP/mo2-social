-- ============================================================
-- MO2 Social · v75: tag de clan OPCIONAL de verdad (sin generar)
-- Si el líder NO pone iniciales en la solicitud, el clan queda
-- SIN tag (null). Nada se auto-genera (corrección de Miguel a la
-- v74, que generaba un tag desde el nombre).
--
-- Qué hace este archivo (idempotente, se puede re-ejecutar):
-- 1) clans.tag deja de ser NOT NULL: acepta null.
-- 2) El índice único clans_tag_unique se deja TAL CUAL: está
--    definido sobre lower(tag) con where status <> 'rejected'.
--    En Postgres, lower(null) es null y los NULL de un índice
--    único se consideran distintos entre sí, así que muchos
--    clanes pueden tener tag null sin chocar; los tags escritos
--    siguen siendo únicos (sin contar rechazados). No hace
--    falta recrearlo: la sentencia de abajo es la misma
--    definición vigente, solo como constancia/verificación.
-- 3) Se recrean las RPC invite_to_clan, answer_clan_invite y
--    transfer_clan_leadership con la concatenación del tag
--    null-safe. Motivo: armaban títulos de notificación con
--    ' [' || v_clan.tag || ']' y en Postgres cualquier
--    concatenación con NULL da NULL; como notifications.title
--    es NOT NULL, invitar/aceptar/pasar liderazgo de un clan
--    sin tag habría FALLADO. Ahora el ' [TAG]' solo se agrega
--    cuando el clan tiene tag. (Misma definición que schema.sql.)
--
-- Ejecutar en Supabase ANTES de publicar el frontend v75 (si no,
-- el insert de la solicitud sin tag rebota por el NOT NULL).
-- ============================================================

-- 1) El tag acepta nulos.
alter table public.clans alter column tag drop not null;

-- 2) Índice único de tags: definición vigente, verificada para
--    nulos (ver comentario de arriba). No se recrea.
create unique index if not exists clans_tag_unique on public.clans (lower(tag)) where status <> 'rejected';

-- 3) RPC con el tag null-safe en los títulos de notificación.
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
       || ' te invitó a su clan ' || v_clan.name || case when v_clan.tag is null then '' else ' [' || v_clan.tag || ']' end,
     'Toca «Aceptar» para unirte al clan o «Rechazar» si no quieres entrar.',
     'clan_invite', v_invite::text);

  return jsonb_build_object('ok', true, 'invited', true,
                            'invite_id', v_invite);
end $$;
revoke all on function public.invite_to_clan(uuid, uuid) from public, anon;
grant execute on function public.invite_to_clan(uuid, uuid) to authenticated;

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
           || v_clan.name || case when v_clan.tag is null then '' else ' [' || v_clan.tag || ']' end,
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
       || v_clan.name || case when v_clan.tag is null then '' else ' [' || v_clan.tag || ']' end,
     '', 'clan', v_inv.clan_id::text);
  return jsonb_build_object('ok', true, 'accepted', false,
                            'clan_id', v_inv.clan_id);
end $$;
revoke all on function public.answer_clan_invite(uuid, boolean)
  from public, anon;
grant execute on function public.answer_clan_invite(uuid, boolean)
  to authenticated;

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
       || v_clan.name || case when v_clan.tag is null then '' else ' [' || v_clan.tag || ']' end,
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
         || v_clan.name || case when v_clan.tag is null then '' else ' [' || v_clan.tag || ']' end,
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
