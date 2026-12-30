-- ============================================================
-- MO2 Social · v44: tickets que se BORRAN al rechazar/concluir
-- + privacidad de publicaciones por autor (posts_privacy)
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES de publicar el frontend v44.
-- ============================================================

-- ------------------------------------------------------------
-- 1) BORRADO DE CONVERSACIONES DE TICKET
-- Hasta hoy NO existía política DELETE para conversations, así que
-- ningún cliente podía borrar una conversación (RLS lo negaba todo).
-- Solo el Super Admin borra, y solo lo usa el flujo de tickets
-- (rechazar / concluir). El borrado es en cascada, ya definido en
-- el esquema base:
--   conversation_members.conversation_id -> conversations ON DELETE CASCADE
--   messages.conversation_id             -> conversations ON DELETE CASCADE
--   reactions.message_id                 -> messages      ON DELETE CASCADE
--   messages.reply_to_id                 -> messages      ON DELETE SET NULL
-- Las notificaciones SOBREVIVEN a propósito: notifications.target_id
-- es texto, SIN llave foránea a conversations, y la notificación de
-- rechazo/conclusión se inserta antes del borrado.
-- ------------------------------------------------------------
drop policy if exists conversations_delete on public.conversations;
create policy conversations_delete on public.conversations for delete to authenticated
  using (public.is_super_admin());

-- ------------------------------------------------------------
-- 2) PRIVACIDAD DE PUBLICACIONES: profiles.posts_privacy
-- 'public'  = todos ven las publicaciones del muro/perfil del autor.
-- 'friends' = solo sus amigos aceptados (y él mismo y el Super Admin).
-- El filtrado se hace en la app (loadPosts); la RLS de posts no cambia.
-- profiles_update_own ya permite que cada quien actualice su fila
-- (posts_privacy no es una columna protegida de esa política), así
-- que no hace falta tocar esa política.
-- ------------------------------------------------------------
alter table public.profiles
  add column if not exists posts_privacy text not null default 'public';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'profiles_posts_privacy_check'
  ) then
    alter table public.profiles
      add constraint profiles_posts_privacy_check
      check (posts_privacy in ('public','friends'));
  end if;
end $$;
