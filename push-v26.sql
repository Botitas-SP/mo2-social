-- MO2 Social — Push al celular + limpieza semanal v26
-- Idempotente: se puede ejecutar varias veces. No borra datos de usuarios
-- (solo notificaciones de más de 7 días, que es lo pedido).
-- Orden de despliegue: 1) este SQL  2) Edge Function send-push + secrets
-- VAPID  3) insertar fila en push_config (ver final)  4) frontend con la
-- llave pública VAPID real. Sin esos pasos la app degrada sin romperse.

-- ===== Suscripciones push (una por dispositivo/navegador) =====
create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  user_agent text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx
  on public.push_subscriptions (user_id);

alter table public.push_subscriptions enable row level security;
drop policy if exists push_subs_read_own on public.push_subscriptions;
create policy push_subs_read_own on public.push_subscriptions
  for select to authenticated using (user_id = auth.uid());
drop policy if exists push_subs_insert_own on public.push_subscriptions;
create policy push_subs_insert_own on public.push_subscriptions
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists push_subs_update_own on public.push_subscriptions;
create policy push_subs_update_own on public.push_subscriptions
  for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists push_subs_delete_own on public.push_subscriptions;
create policy push_subs_delete_own on public.push_subscriptions
  for delete to authenticated using (user_id = auth.uid());
grant select, insert, update, delete
  on public.push_subscriptions to authenticated;

-- Registrar/reasignar la suscripción de ESTE dispositivo a mi cuenta.
-- (Si otra cuenta usó el mismo celular, el endpoint pasa a ser mío;
--  por eso es RPC security definer y no un upsert directo con RLS.)
create or replace function public.register_push_subscription(
  p_endpoint text, p_p256dh text, p_auth text, p_user_agent text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if p_endpoint is null or p_endpoint not like 'https://%'
     or length(coalesce(p_p256dh,'')) < 20
     or length(coalesce(p_auth,'')) < 10 then
    raise exception 'invalid_subscription';
  end if;
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth, user_agent)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_user_agent, 300))
  on conflict (endpoint) do update
    set user_id = excluded.user_id,
        p256dh = excluded.p256dh,
        auth = excluded.auth,
        user_agent = excluded.user_agent,
        updated_at = now();
end $$;
revoke all on function public.register_push_subscription(text,text,text,text)
  from public, anon;
grant execute on function public.register_push_subscription(text,text,text,text)
  to authenticated;

create or replace function public.unregister_push_subscription(p_endpoint text)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.push_subscriptions
   where endpoint = p_endpoint and user_id = auth.uid();
end $$;
revoke all on function public.unregister_push_subscription(text)
  from public, anon;
grant execute on function public.unregister_push_subscription(text)
  to authenticated;

-- ===== Config privada del webhook (sin políticas: nadie la lee por API;
-- solo se llena desde el SQL Editor con el rol postgres) =====
create table if not exists public.push_config (
  id integer primary key check (id = 1),
  function_url text,
  webhook_secret text
);
alter table public.push_config enable row level security;
revoke all on public.push_config from public, anon, authenticated;

-- ===== Al insertar una notificación, avisar a la Edge Function =====
-- Nunca rompe el insert: cualquier fallo (sin pg_net, sin config,
-- función caída) se traga y la notificación in-app queda igual.
create or replace function public.notify_push_on_insert()
returns trigger language plpgsql security definer
set search_path = public as $$
declare cfg record;
begin
  if NEW.actor_id is not null and NEW.actor_id = NEW.user_id then
    return NEW;
  end if;
  if not exists (select 1 from public.push_subscriptions
                  where user_id = NEW.user_id) then
    return NEW;
  end if;
  select function_url, webhook_secret into cfg
    from public.push_config where id = 1;
  if cfg.function_url is null or cfg.webhook_secret is null then
    return NEW;
  end if;
  begin
    perform net.http_post(
      cfg.function_url,
      jsonb_build_object('record', to_jsonb(NEW)),
      '{}'::jsonb,
      jsonb_build_object('Content-Type', 'application/json',
                         'x-push-secret', cfg.webhook_secret),
      5000);
  exception when others then null;
  end;
  return NEW;
end $$;
drop trigger if exists trg_notify_push on public.notifications;
create trigger trg_notify_push
  after insert on public.notifications
  for each row execute function public.notify_push_on_insert();

-- ===== Limpieza semanal: notificaciones de más de 7 días =====
create index if not exists notifications_created_idx
  on public.notifications (created_at);

create or replace function public.cleanup_old_notifications()
returns integer language plpgsql security definer
set search_path = public as $$
declare n integer;
begin
  delete from public.notifications
   where created_at < now() - interval '7 days';
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.cleanup_old_notifications() from public, anon;
grant execute on function public.cleanup_old_notifications() to authenticated;

-- cleanup_expired ahora también usa 7 días para notificaciones
-- (antes 30). El resto de la limpieza queda igual.
create or replace function public.cleanup_expired()
returns integer language plpgsql security definer
set search_path = public, storage as $$
declare n integer := 0; c integer;
begin
  begin
    delete from storage.objects o using public.posts p
     where p.expires_at < now()
       and o.bucket_id = 'media'
       and (o.name = p.media_path
            or exists (select 1
                         from jsonb_array_elements(coalesce(p.media_urls, '[]'::jsonb)) e
                        where e->>'path' = o.name));
  exception when others then null;
  end;
  delete from public.posts where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  begin
    delete from storage.objects o using public.messages m
     where m.expires_at < now() and m.media_path is not null
       and o.bucket_id = 'media' and o.name = m.media_path;
  exception when others then null;
  end;
  delete from public.messages where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  begin
    delete from storage.objects o using public.stories st
     where st.expires_at < now() and st.media_path is not null
       and o.bucket_id = 'media' and o.name = st.media_path;
  exception when others then null;
  end;
  delete from public.stories where expires_at < now();
  get diagnostics c = row_count; n := n + c;
  delete from public.notifications where created_at < now() - interval '7 days';
  return n;
end $$;
grant execute on function public.cleanup_expired() to authenticated;

-- Cron diario si pg_cron está habilitado (si no, la app limpia al abrir).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    begin
      perform cron.unschedule('mo2-cleanup-notifications');
    exception when others then null;
    end;
    perform cron.schedule('mo2-cleanup-notifications', '17 4 * * *',
      'select public.cleanup_old_notifications()');
  end if;
exception when others then null;
end $$;

-- ===== PASO MANUAL tras desplegar la Edge Function send-push =====
-- (NO ejecutar con valores de ejemplo; usar la URL y el secreto reales,
--  el mismo secreto que PUSH_WEBHOOK_SECRET en los secrets de la función)
-- insert into public.push_config (id, function_url, webhook_secret)
-- values (1,
--   'https://otyailrwpuixnmoyyiln.supabase.co/functions/v1/send-push',
--   'EL_MISMO_SECRETO_QUE_PUSH_WEBHOOK_SECRET')
-- on conflict (id) do update
--   set function_url = excluded.function_url,
--       webhook_secret = excluded.webhook_secret;
-- Y habilitar la extensión pg_net (Dashboard > Database > Extensions)
-- si aún no está activa.
