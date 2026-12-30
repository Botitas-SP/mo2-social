-- ============================================================
-- MO2 Social · v48: «Eliminar para mí» en los mensajes
-- Borrado estilo WhatsApp: además de «Eliminar para todos» (el
-- delete de siempre, solo mensajes propios o del Super Admin),
-- cada usuario puede OCULTAR un mensaje solo para sí mismo.
-- El mensaje NO se borra de la base: se guarda una fila aquí y
-- la app deja de mostrárselo a ese usuario. Los demás lo siguen
-- viendo normal.
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES de publicar el frontend v48.
-- (Si no se ejecuta, el frontend no se rompe: la opción
-- «Eliminar para mí» avisa que todavía no está disponible.)
-- ============================================================

-- Una fila por (usuario, mensaje oculto). Si el mensaje se borra
-- para todos, la fila cae sola (cascade); si se borra la cuenta,
-- también (su id en profiles ES el id de auth.users).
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
-- Ni siquiera el Super Admin ve los ocultos de otros (son gustos
-- personales de vista, no contenido).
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
