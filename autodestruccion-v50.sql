-- ============================================================
-- MO2 Social · v50: publicaciones con desaparición programada
-- El usuario puede elegir que su publicación desaparezca en
-- 1–24 horas. La app fija posts.expires_at = ahora + horas y
-- posts.timer_hours = horas elegidas; cleanup_expired (que ya
-- borra todo post con expires_at vencido) lo elimina a tiempo.
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES de publicar el frontend v50.
-- (Si no se ejecuta, el frontend no se rompe: inserta sin la
-- columna y el expires_at igual viaja; solo los avisos/fijadas
-- con temporizador necesitan este SQL para no quedar exentos.)
-- ============================================================

-- ------------------------------------------------------------
-- 1) Columna timer_hours: distingue un post con temporizador
--    de uno normal (null = limpieza normal de siempre).
-- ------------------------------------------------------------
alter table public.posts
  add column if not exists timer_hours int;

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'posts_timer_hours_check'
  ) then
    alter table public.posts
      add constraint posts_timer_hours_check
      check (timer_hours is null or (timer_hours >= 1 and timer_hours <= 24));
  end if;
end $$;

-- ------------------------------------------------------------
-- 2) Trigger set_post_expiry: LA EXENCIÓN DE AVISOS/FIJADAS
--    VIVE AQUÍ (les pone expires_at := null), no en
--    cleanup_expired. Se recrea la función con UN solo cambio:
--    si el post trae timer_hours, se respeta su expires_at
--    (o se calcula desde timer_hours) AUNQUE sea aviso o fijada.
--    Un aviso/fijada SIN temporizador sigue exento, como hoy.
--    cleanup_expired NO cambia: ya borra cualquier post con
--    expires_at < now(), sin mirar is_notice ni pinned.
-- ------------------------------------------------------------
create or replace function public.set_post_expiry()
returns trigger language plpgsql as $$
begin
  if new.timer_hours is not null then
    -- Con temporizador: manda el temporizador, sea aviso o no.
    new.expires_at := coalesce(new.expires_at,
                               now() + make_interval(hours => new.timer_hours));
  elsif new.is_notice or new.pinned then
    new.expires_at := null;
  elsif new.expires_at is null then
    if new.scope = 'profile' then new.expires_at := now() + interval '14 days';
    elsif new.media_url is not null
       or jsonb_array_length(coalesce(new.media_urls, '[]'::jsonb)) > 0
      then new.expires_at := now() + interval '7 days';
    end if;
  end if;
  return new;
end $$;
-- El trigger posts_expiry ya existe y usa esta función:
-- no hace falta recrearlo.
