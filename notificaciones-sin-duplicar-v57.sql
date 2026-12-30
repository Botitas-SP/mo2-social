-- ============================================================
-- MO2 Social · v57: notificaciones de mensajes SIN DUPLICAR
-- Si un mismo usuario te manda «hola» y luego «¿cómo estás?» en el
-- mismo chat, la bandeja ya no se llena con una notificación por
-- mensaje: la anterior NO LEÍDA de ese chat se borra y queda solo
-- la más reciente, con el texto y la hora del último mensaje.
--
-- Cómo funciona: las notificaciones de mensaje las inserta el
-- frontend en public.notifications (tipo 'message' y su variante
-- 'message_reply', con target_view='chat' y target_id = id de la
-- conversación). Este trigger BEFORE INSERT actúa sobre TODAS las
-- inserciones en notifications, vengan de donde vengan: antes de
-- guardar la nueva, borra las notificaciones de mensaje NO LEÍDAS
-- del mismo destinatario, del mismo tipo y de la misma
-- conversación. Las ya leídas se conservan (son su historial) y
-- los demás tipos (comentarios, likes, solicitudes, clan, etc.)
-- NO se tocan.
--
-- La función va SECURITY DEFINER a propósito: la política RLS
-- notifications_delete solo permite borrar las notificaciones
-- PROPIAS, pero quien inserta la notificación es el remitente y
-- las filas a borrar son del destinatario; sin SECURITY DEFINER
-- el borrado no afectaría a ninguna fila. La función solo borra
-- dentro de ese alcance exacto (mismo user_id + tipo mensaje +
-- misma conversación + no leída).
--
-- El push al celular: el trigger existente trg_notify_push sigue
-- disparándose con la fila nueva; la Edge Function send-push ahora
-- manda tag «msg-<conversación>» en los mensajes, así que en la
-- bandeja del teléfono también se reemplaza la anterior del mismo
-- chat en vez de apilarse (sw.js ya reenviaba el tag con renotify).
--
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES o DESPUÉS de publicar el frontend v57
-- (son independientes; el «visto» persistente no necesita SQL).
-- ============================================================

create or replace function public.dedupe_message_notifications()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.type in ('message','message_reply') and new.target_id is not null then
    delete from public.notifications n
     where n.user_id = new.user_id
       and n.type = new.type
       and n.target_id = new.target_id
       and n.is_read = false;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_dedupe_message_notifications on public.notifications;
create trigger trg_dedupe_message_notifications
  before insert on public.notifications
  for each row execute function public.dedupe_message_notifications();

-- Índice de apoyo para que ese borrado sea instantáneo.
create index if not exists notifications_msg_dedupe_idx
  on public.notifications (user_id, type, target_id)
  where is_read = false;

-- Limpieza única de los duplicados que YA existan sin leer:
-- por destinatario + tipo + conversación se conserva solo la
-- notificación más reciente; las anteriores no leídas se borran.
-- (Al volver a ejecutar el archivo, ya no encuentra duplicados.)
delete from public.notifications n
 using (
   select id,
          row_number() over (
            partition by user_id, type, target_id
            order by created_at desc, id desc
          ) as rn
     from public.notifications
    where type in ('message','message_reply')
      and target_id is not null
      and is_read = false
 ) d
 where n.id = d.id
   and d.rn > 1;
