-- ============================================================
-- MO2 Social · v52: «Borrar chat completo» SOLO PARA MÍ
-- Cada usuario puede borrar todo el historial de un chat solo
-- para sí mismo: se guarda UNA fila aquí con el momento del
-- borrado (cleared_at) y la app deja de mostrarle los mensajes
-- con created_at <= cleared_at. Los mensajes NO se borran de
-- la base y los demás usuarios siguen viendo el chat completo.
-- Si llega un mensaje nuevo (posterior a cleared_at), el chat
-- reaparece en su lista mostrando solo lo nuevo.
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES de publicar el frontend v52.
-- (Si no se ejecuta, el frontend no se rompe: la opción
-- «Borrar chat completo» avisa que todavía no está disponible.)
-- ============================================================

-- Una fila por (usuario, conversación borrada). Si la
-- conversación se borra de verdad, la fila cae sola (cascade);
-- si se borra la cuenta, también (su id en profiles ES el id
-- de auth.users).
create table if not exists public.conversation_cleared (
  user_id uuid not null references public.profiles(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  cleared_at timestamptz not null default now(),
  primary key (user_id, conversation_id)
);
create index if not exists conversation_cleared_conv_idx
  on public.conversation_cleared (conversation_id);

alter table public.conversation_cleared enable row level security;

-- RLS: cada quien solo ve / crea / actualiza / borra SUS filas.
-- Ni siquiera el Super Admin ve los borrados de otros (es una
-- preferencia personal de vista, no contenido).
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
