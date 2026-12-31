-- ============================================================
-- MO2 Social · v58: arreglo del push (error 401 «API Key Error»)
-- El trigger trg_notify_push llamaba a la Edge Function send-push
-- solo con el header x-push-secret, pero la puerta de Supabase
-- exige además el header apikey (aunque Verify JWT esté apagado);
-- por eso TODAS las llamadas rebotaban con 401 y ningún push
-- llegaba al celular (las notificaciones in-app sí se creaban).
-- Se agrega apikey + Authorization con la llave PUBLISHABLE
-- (es pública: ya viaja en el frontend de la página).
-- Idempotente.
-- ============================================================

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
                         'x-push-secret', cfg.webhook_secret,
                         'apikey', 'sb_publishable_6_KgZakECm-tadIprHtuEQ_idgk3Be4',
                         'Authorization', 'Bearer sb_publishable_6_KgZakECm-tadIprHtuEQ_idgk3Be4'),
      5000);
  exception when others then null;
  end;
  return NEW;
end $$;
