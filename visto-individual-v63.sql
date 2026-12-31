-- ============================================================
-- MO2 Social · v63: «Visto» INDIVIDUAL por mensaje
-- Antes el «Visto · hace X» salía de la marca general de lectura
-- (conversation_members.last_read_at): al leer el mensaje más
-- nuevo, TODOS los anteriores heredaban esa misma hora y se
-- ponían «visto ahora mismo». Ahora cada mensaje tiene sus
-- propios recibos: una fila por (mensaje, lector) con la hora
-- REAL en que ese lector lo leyó. Los lotes leídos en momentos
-- distintos conservan su hora; un recibo ya guardado NUNCA se
-- reescribe (on conflict do nothing).
-- Los mensajes viejos sin recibo no se rompen: el frontend cae
-- a la marca general de antes solo para esos.
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES de publicar el frontend v63.
-- (Si no se ejecuta, el frontend lo detecta y sigue con el
-- comportamiento v62, sin romperse.)
-- ============================================================

-- Una fila por (mensaje, lector). Si el mensaje se borra para
-- todos, sus recibos caen solos (cascade); si se borra la
-- cuenta del lector, también (su id en profiles ES auth.users).
create table if not exists public.message_receipts (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  read_at timestamptz not null default now(),
  primary key (message_id, user_id)
);
-- Consultas típicas: recibos de UN mensaje (la PK ya los cubre
-- por message_id, este índice lo deja explícito) y recibos de
-- un lector.
create index if not exists message_receipts_msg_idx
  on public.message_receipts (message_id);
create index if not exists message_receipts_user_idx
  on public.message_receipts (user_id);

alter table public.message_receipts enable row level security;

-- RLS · LECTURA: solo miembros aceptados de la conversación de
-- ese mensaje pueden ver sus recibos (para pintar el «visto»
-- de cada quien en MIS mensajes y en los del grupo/clan).
drop policy if exists message_receipts_read_member on public.message_receipts;
create policy message_receipts_read_member on public.message_receipts
  for select to authenticated
  using (
    exists (
      select 1
      from public.messages m
      join public.conversation_members cm
        on cm.conversation_id = m.conversation_id
       and cm.user_id = auth.uid()
       and cm.status = 'accepted'
      where m.id = message_receipts.message_id
    )
  );

-- RLS · INSERTAR: solo recibos PROPIOS, solo de mensajes de una
-- conversación donde soy miembro aceptado y que NO mandé yo
-- (nadie se marca «visto» a sí mismo). Sin política de UPDATE
-- ni de DELETE: la hora de lectura no se puede reescribir ni
-- borrar desde el cliente.
drop policy if exists message_receipts_insert_own on public.message_receipts;
create policy message_receipts_insert_own on public.message_receipts
  for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1
      from public.messages m
      join public.conversation_members cm
        on cm.conversation_id = m.conversation_id
       and cm.user_id = auth.uid()
       and cm.status = 'accepted'
      where m.id = message_receipts.message_id
        and m.sender_id <> auth.uid()
    )
  );

grant select, insert on public.message_receipts to authenticated;

-- RPC: marcar leídos EN LOTE los mensajes visibles de una
-- conversación. Inserta los recibos que falten con la hora de
-- ESTE momento (la lectura real de este lote) y NO toca los que
-- ya existían: cada mensaje conserva la hora de cuando se leyó
-- de verdad. Devuelve cuántos recibos nuevos se crearon.
create or replace function public.mark_messages_read(
  p_conversation_id uuid,
  p_message_ids uuid[]
) returns integer
language plpgsql security definer set search_path = public as $$
declare
  v_count integer := 0;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;
  -- Solo miembros aceptados de esa conversación.
  if not exists (
    select 1 from public.conversation_members
    where conversation_id = p_conversation_id
      and user_id = auth.uid()
      and status = 'accepted'
  ) then
    raise exception 'not a member of this conversation';
  end if;
  insert into public.message_receipts (message_id, user_id, read_at)
  select m.id, auth.uid(), now()
  from public.messages m
  where m.conversation_id = p_conversation_id
    and m.id = any (p_message_ids)
    and m.sender_id <> auth.uid()
  on conflict (message_id, user_id) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end $$;
grant execute on function public.mark_messages_read(uuid, uuid[]) to authenticated;

-- Realtime: que el «visto» de cada mensaje llegue al instante
-- al teléfono de quien lo mandó, sin refrescar.
do $$
begin
  begin
    alter publication supabase_realtime add table public.message_receipts;
  exception when duplicate_object then null;
  end;
end $$;
