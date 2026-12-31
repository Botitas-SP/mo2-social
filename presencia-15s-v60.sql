-- ============================================================
-- MO2 Social · v60: presencia «en línea» con margen de 15 segundos
-- Antes online_stats() contaba como «en línea» a quien hubiera
-- tenido actividad en el ÚLTIMO MINUTO. Ahora la regla de toda la
-- app es 15 s: profiles.last_seen_at guarda la última actividad
-- real y se está «en línea» solo si fue hace ≤ 15 s; al cumplirse,
-- el usuario sale «Desconectado · hace 15 s» y el contador corre
-- desde su última actividad (los 15 s ya van sumados).
-- Esta migración solo ajusta la RPC del contador público para que
-- use la misma ventana de 15 s que el frontend. Idempotente.
-- Ejecutar en Supabase ANTES o DESPUÉS de publicar el frontend
-- v60 (si no se ejecuta, el contador de la pantalla de inicio
-- sigue con la ventana vieja de 1 minuto; el resto de la app ya
-- usa los 15 s desde el cliente).
-- ============================================================

create or replace function public.online_stats()
returns table (en_linea integer, total integer)
language sql stable security definer set search_path = public as $$
  select
    (select count(*)::integer from public.profiles
      where last_seen_at > now() - interval '15 seconds'),
    (select count(*)::integer from public.profiles);
$$;
grant execute on function public.online_stats() to anon, authenticated;
