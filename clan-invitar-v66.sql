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
