-- ============================================================
-- MO2 Social · v54: nombre de clan ÚNICO (normalizado)
-- Ningún clan puede repetir el nombre de otro: la comparación
-- ignora mayúsculas, acentos y espacios de más, igual que la
-- validación del frontend (normClanName en index.html).
-- Solo cuentan clanes aprobados o pendientes: un clan RECHAZADO
-- no bloquea el nombre (mismo criterio que clans_tag_unique).
-- Idempotente: se puede ejecutar varias veces sin error.
-- Ejecutar en Supabase ANTES de publicar el frontend v54.
-- (Si no se ejecuta, no pasa nada grave: el frontend ya bloquea
-- el duplicado al solicitar y al aprobar; esto es el blindaje
-- en la base por si dos peticiones entraran a la vez.)
-- Datos actuales: solo existe 1 clan (Barbies), sin duplicados,
-- así que crear el índice no tiene riesgo de fallar por datos.
-- ============================================================

create unique index if not exists clans_name_norm_unique on public.clans (
  btrim(regexp_replace(
    translate(lower(name),
      'áàâäãåéèêëíìîïóòôöõúùûüýÿñç',
      'aaaaaaeeeeiiiiooooouuuuyync'),
    '\s+', ' ', 'g'))
) where status <> 'rejected';
