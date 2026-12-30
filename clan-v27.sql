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
