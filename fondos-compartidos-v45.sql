-- ============================================================
-- MO2 Social · v45: fondo y color del chat COMPARTIDOS
-- El fondo del chat (conversations.bg_image_url, que también guarda
-- el marcador 'preset:<id>' para los mosaicos) y el color del chat
-- (conversations.theme_color) los ven TODOS los del chat, y cualquier
-- MIEMBRO de la conversación puede cambiarlos desde Ajustes del chat.
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES de publicar el frontend v45.
-- ============================================================

-- Política UPDATE de conversations: Super Admin o cualquier miembro
-- aceptado/invitado de la conversación (is_conv_member). Sin WITH
-- CHECK propio, Postgres usa el mismo USING como chequeo.
-- Alcance aceptado: la política permite a un miembro actualizar la
-- fila de la conversación; la app solo manda theme_color /
-- bg_image_url (y nombre/foto en grupos) desde Ajustes del chat.
drop policy if exists conversations_update on public.conversations;
create policy conversations_update on public.conversations for update to authenticated
  using (public.is_super_admin() or public.is_conv_member(id));
