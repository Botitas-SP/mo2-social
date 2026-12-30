# MO2 Social by botitasof

Red social y mensajería para la comunidad de MadOut 2. Sin puntos ni minijuegos.
App de una sola página (`index.html`, HTML+CSS+JS vanilla + supabase-js v2 por CDN),
tema oscuro negro carbón / rojo vivo / plata, móvil primero, logo en `logo.jpg`.

## Puesta en marcha (cuando se cree el proyecto Supabase)

1. Crear el proyecto Supabase nuevo y pegar `schema.sql` completo en el SQL Editor (idempotente).
2. En Authentication → Providers → Email: **desactivar "Confirm email"** (el correo es interno, derivado del ID).
3. Reemplazar en `index.html` los marcadores `__SUPABASE_URL__` y `__SUPABASE_ANON_KEY__` por la URL y la clave anon/publishable del proyecto. Nunca poner la `service_role`.
4. Miguel se registra con su ID y luego se activa como Super Admin con el SQL comentado al final de `schema.sql`.
5. Publicar `index.html` + `logo.jpg` (p. ej. GitHub Pages).

## Cómo se mapea la especificación

1. **Registro/login solo por ID**: correo interno `id-<hex del ID>@mo2social.app` con Supabase Auth; trigger crea el perfil. ID único (RPC `player_id_exists` + unique), aviso de ID no modificable y de contraseña sin recuperación, botón 👁️ en todos los campos de contraseña. Cambiar contraseña en Ajustes con reautenticación. Super Admin cambia ID (`admin_change_player_id`, actualiza también el correo interno) y restablece contraseñas (`admin_set_password`, bcrypt vía pgcrypto, solo Super Admin).
2. **Idiomas** ES/EN/PT/RU: diccionario de textos principales, idioma automático por país al registrarse y selector independiente en Ajustes.
3. **Roles**: `is_super_admin` en `profiles`; líder/subjefe/miembro en `clan_members` (máx. 15 subjefes, trigger). Panel Admin: aprobar/rechazar clanes, reportes, suspender, cambiar ID, restablecer contraseña, borrar contenido; el admin puede ver/moderar chats de clan y recibir DMs sin amistad.
4. **Notificaciones**: campana con contador; amistad, ingreso a clan, alianzas, invitaciones a grupo, reacciones/comentarios y mensajes crean filas en `notifications` (realtime).
5. **Moderación**: solo el Super Admin sube videos (UI + aviso exacto + trigger en BD). Sin filtro de texto. Botón Reportar en posts/comentarios/mensajes → bandeja del admin. Compresión WebP ~80% antes de subir (avatar/bandera/grupo 400 px, resto 1080 px). Emojis UTF-8. Links clicables con modal de salida exacto.
6. **Edición** de mensajes, avisos y publicaciones por su autor (avisos de clan también staff/admin), etiqueta «(editado)».
7. **Perfil**: avatar, nombre, ID, país, actividad, rango; frase con contador /100; 👑 líder / ⭐ subjefe / 🛡️ miembro + bandera y nombre del clan junto al nombre en toda la app; color de tema por perfil, clan, grupo y chat.
8. **Reacciones desplegables** (6 emojis) en publicaciones y mensajes, con resumen compacto.
9. **Fotos en perfil** con texto y visibilidad combinable (público/amigos/clan, RLS + UI), sincronizadas al muro, expiración 14 días con aviso.
10. **Muro** global y de clan con reacciones, comentarios, editar y reportar.
11. **Amigos y chat 1 a 1**: solicitudes, candado sin amistad (excepción Super Admin) con aviso exacto, eliminar/bloquear/desbloquear, contador de no leídos por `last_read_at`.
12. **Grupos de amigos**: crear con nombre/foto/color, invitar solo amigos, aviso de desconocidos con «Unirse al grupo» / «No unirse», mensajería interna sin abrir el 1 a 1.
13. **Clanes**: registro con petición al admin, buscador por nombre/tag, solicitar unirse, espacio con avisos/muro, chat grupal, miembros con rango, alianzas por solicitud entre registrados (mutuas) y externas manuales, deshacer alianza, panel Administrar Clan (identidad/color, subjefes solo líder, solicitudes, expulsar, silenciar chat y usuario).
14. **Limpieza**: RPC `cleanup_expired()` llamada al entrar; borra mensajes >30 días, posts de muro/clan con imagen >7 días, fotos de perfil >14 días, junto con sus objetos de Storage, y notificaciones >30 días. Avisos fijos en chats y muros.

Seguridad: RLS en todas las tablas, políticas por dueño/autor/participante/staff, función `is_super_admin()`, bucket `media` público de lectura y escritura solo en carpeta propia (`<uid>/…`). Sin `service_role` en el cliente.

## Limitaciones honestas

- **Filtro +18/NSFW automático: NO activo.** No hay clave de Sightengine/SafeSearch. Queda el gancho `moderateImage()` en `index.html`, claramente marcado, para conectar un servicio real (idealmente vía Edge Function para no exponer la clave). Mientras tanto la moderación es Reportar + Super Admin. La UI no afirma que haya filtro automático.
- **Restablecer contraseña ajena**: implementado vía RPC `admin_set_password` que actualiza `auth.users` con bcrypt (pgcrypto). Es el mecanismo habitual en Supabase self-managed/hosted vía SQL, pero debe probarse en el proyecto real tras crearlo; si Supabase lo bloqueara, la alternativa es la Admin API con `service_role` desde una Edge Function.
- **Limpieza automática**: se ejecuta al entrar cualquier usuario (RPC), no con un cron del servidor. Para borrado garantizado aunque nadie entre, programar `cleanup_expired()` con pg_cron en Supabase.
- **Visibilidad de posts**: aplicada en RLS; los comentarios/reacciones son legibles por autenticados si conocen el ID del post.
- **Silencio de clan / usuario silenciado**: se aplica en la UI del chat; un usuario técnico podría saltárselo vía API. Para endurecerlo, añadir chequeo en la política de insert de `messages`.
- **Notificaciones de mensajes de clan**: se notifica a miembros del `conversation_members`; el chat de clan no crea filas por miembro, así que ahí el aviso principal es el contador al abrir Mensajes.
- Textos secundarios (avisos exactos de Miguel) están en español en todos los idiomas; el diccionario cubre la navegación y acciones principales.
