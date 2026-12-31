// MO2 Social — envío de notificaciones push al celular (Web Push / VAPID).
// La invoca el trigger trg_notify_push (pg_net) al insertar en
// public.notifications, con header x-push-secret. No la llama el frontend.
//
// Secrets requeridos (Supabase > Edge Functions > Secrets):
//   VAPID_PUBLIC_KEY   llave pública VAPID (la misma del frontend)
//   VAPID_PRIVATE_KEY  llave privada VAPID (NUNCA en el frontend ni en git)
//   VAPID_SUBJECT      mailto: del responsable, ej. mailto:correo@ejemplo.com
//   PUSH_WEBHOOK_SECRET secreto compartido con push_config.webhook_secret
// Opcional:
//   APP_URL            base de la app (default GitHub Pages de MO2 Social)
// SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY los inyecta Supabase solo.
//
// Despliegue: supabase functions deploy send-push --no-verify-jwt
// (la autenticación es el header x-push-secret, no un JWT de usuario).
// v61: sin SQL nuevo — la foto de chat se resuelve aquí con service
// role desde public.messages; el trigger trg_notify_push no cambia.
// Hay que publicar también el sw.js nuevo (sin image de respaldo).
//
// v69 (pedido de Miguel): push al celular SOLO de mensajes (types
// message / message_reply); cualquier otra notificación se ignora
// aquí (200 sin enviar) y queda solo dentro de la app. El título se
// resuelve aquí: DM = nombre de quien manda; grupo/clan = nombre de
// la conversación (o del clan). El payload lleva badge_count con los
// mensajes no leídos del destinatario para el contador del icono.
//
// ⚠️ v62 (2026-12-30): NO cambiar esta librería. La versión que SÍ
// funciona en producción (v26→v61) es `npm:web-push@3.6.7` con
// setVapidDetails()/sendNotification() y los secrets VAPID en
// base64url crudo. Un redespliegue con `jsr:@negrel/webpush@0.2.0`
// (API ApplicationServer/importVapidKeys, espera llaves JWK/CryptoKey,
// no strings base64url) compiló pero dejó de enviar push en runtime.
// Al desplegar, pegar ESTE archivo tal cual, sin reescribir imports.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

// v61: ¿cuál foto de chat corresponde a este aviso de mensaje?
// Recibe las últimas fotos (messages.media_url) de ESA conversación
// mandadas por el actor y devuelve la URL de la que corresponde al
// mensaje que originó la notificación, o null si ninguna calza:
//  - ventana de tiempo: el frontend inserta el mensaje y enseguida la
//    notificación, así que la foto debe ser de ese momento (de 3 min
//    antes a 10 s después de la fecha del aviso);
//  - el texto debe coincidir: el cuerpo del aviso es la vista previa
//    del mensaje (sus primeros 120 caracteres; '' si la foto no lleva
//    texto). En 'message_reply' el aviso de una foto sin texto puede
//    venir como '' o como la etiqueta '📷 Foto'.
// Así un mensaje de SOLO TEXTO nunca arrastra una foto anterior del
// mismo chat, y una foto sin texto sí se encuentra.
function pickChatPhotoImage(
  rows: Array<Record<string, unknown>>,
  notifBody: string,
  notifType: string,
  notifAtMs: number,
): string | null {
  for (const r of rows) {
    const url = typeof r.media_url === "string" ? r.media_url : "";
    if (!url.startsWith("https://")) continue;
    const msgAt = typeof r.created_at === "string"
      ? Date.parse(r.created_at)
      : NaN;
    if (Number.isFinite(notifAtMs) && Number.isFinite(msgAt)) {
      if (msgAt < notifAtMs - 180_000 || msgAt > notifAtMs + 10_000) continue;
    }
    const preview = (typeof r.body === "string" ? r.body : "").slice(0, 120);
    const matches = notifType === "message_reply"
      ? (preview === notifBody ||
        (notifBody === "📷 Foto" && preview === ""))
      : preview === notifBody;
    if (matches) return url;
  }
  return null;
}

// v69: título de la notificación. El título guardado en la fila es
// siempre «<usuario> te envió un mensaje», así que se resuelve aquí:
//  - DM: nombre de quien manda (profiles.username del actor).
//  - Grupo: nombre de la conversación.
//  - Clan: nombre del clan (conversations.name o clans.name).
// Cualquier fallo cae al título guardado / nombre del actor.
// deno-lint-ignore no-explicit-any
type SbClient = any;

async function resolvePushTitle(
  supabase: SbClient,
  n: Record<string, unknown>,
  fallbackTitle: string,
): Promise<string> {
  const actorId = typeof n.actor_id === "string" ? n.actor_id : "";
  const target = typeof n.target_id === "string" ? n.target_id : "";
  const view = typeof n.target_view === "string" ? n.target_view : "";
  let senderName = "";
  try {
    if (actorId) {
      const { data: prof } = await supabase
        .from("profiles").select("username").eq("id", actorId).maybeSingle();
      if (prof && typeof prof.username === "string") senderName = prof.username;
    }
    if (view === "chat" && target) {
      const { data: conv } = await supabase
        .from("conversations").select("type, name, clan_id")
        .eq("id", target).maybeSingle();
      if (conv) {
        if (conv.type === "dm") {
          if (senderName) return senderName;
        } else {
          let name = typeof conv.name === "string" ? conv.name.trim() : "";
          if (conv.type === "clan" && conv.clan_id) {
            const { data: clan } = await supabase
              .from("clans").select("name").eq("id", conv.clan_id).maybeSingle();
            if (clan && typeof clan.name === "string" && clan.name.trim()) {
              name = clan.name.trim();
            }
          }
          if (name) return name;
        }
      }
    }
  } catch { /* cae a los respaldos de abajo */ }
  return senderName || fallbackTitle;
}

// v69: mensajes NO leídos del destinatario, con la misma regla que
// unread_by_conversation() del SQL: mensajes de otros posteriores a
// mi last_read_at en cada conversación aceptada, más los chats de
// clan de mis clanes aunque no tenga fila de miembro (epoch), y
// todos los de clan si es Super Admin. Es el número del contador
// rojo sobre el icono de la app instalada (badge_count del payload).
async function countUnreadMessages(
  supabase: SbClient,
  userId: string,
): Promise<number> {
  const since = new Map<string, number>(); // conversation_id -> last_read ms
  const { data: mems } = await supabase
    .from("conversation_members")
    .select("conversation_id, last_read_at")
    .eq("user_id", userId).eq("status", "accepted");
  for (const m of (mems ?? []) as Array<Record<string, unknown>>) {
    const cid = String(m.conversation_id);
    const t = typeof m.last_read_at === "string"
      ? Date.parse(m.last_read_at) : 0;
    since.set(cid, Number.isFinite(t) ? t : 0);
  }
  // Chats de clan sin fila de miembro: cuentan desde epoch.
  const { data: prof } = await supabase
    .from("profiles").select("is_super_admin").eq("id", userId).maybeSingle();
  let clanQuery = supabase.from("conversations").select("id").eq("type", "clan");
  if (!prof?.is_super_admin) {
    const { data: myClans } = await supabase
      .from("clan_members").select("clan_id")
      .eq("user_id", userId).eq("status", "accepted");
    const clanIds = ((myClans ?? []) as Array<Record<string, unknown>>)
      .map((r) => String(r.clan_id));
    if (clanIds.length) clanQuery = clanQuery.in("clan_id", clanIds);
    else clanQuery = null;
  }
  if (clanQuery) {
    const { data: clanConvs } = await clanQuery;
    for (const c of (clanConvs ?? []) as Array<Record<string, unknown>>) {
      const cid = String(c.id);
      if (!since.has(cid)) since.set(cid, 0);
    }
  }
  let total = 0;
  await Promise.all([...since.entries()].map(async ([cid, ms]) => {
    const { count } = await supabase
      .from("messages")
      .select("id", { count: "exact", head: true })
      .eq("conversation_id", cid)
      .neq("sender_id", userId)
      .gt("created_at", new Date(ms).toISOString());
    if (typeof count === "number") total += count;
  }));
  return total;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method" }, 405);

  const webhookSecret = Deno.env.get("PUSH_WEBHOOK_SECRET");
  if (!webhookSecret) return json({ error: "not_configured" }, 500);
  if (req.headers.get("x-push-secret") !== webhookSecret) {
    return json({ error: "unauthorized" }, 401);
  }

  const vapidPublic = Deno.env.get("VAPID_PUBLIC_KEY");
  const vapidPrivate = Deno.env.get("VAPID_PRIVATE_KEY");
  const vapidSubject = Deno.env.get("VAPID_SUBJECT");
  if (!vapidPublic || !vapidPrivate || !vapidSubject) {
    return json({ error: "vapid_not_configured" }, 500);
  }
  webpush.setVapidDetails(vapidSubject, vapidPublic, vapidPrivate);

  let payload: Record<string, unknown>;
  try {
    payload = await req.json();
  } catch {
    return json({ error: "bad_json" }, 400);
  }
  // Formato del trigger: { record: { ...fila de notifications... } }
  const n = (payload.record ?? payload) as Record<string, unknown>;
  const userId = typeof n.user_id === "string" ? n.user_id : null;
  if (!userId) return json({ error: "missing_user" }, 400);
  if (n.actor_id && n.actor_id === userId) return json({ sent: 0, skipped: "self" });

  // v69: al celular SOLO llegan mensajes. Todo lo demás (likes,
  // amistad, clan, historias, tickets, etc.) se queda dentro de la
  // app: se responde 200 sin enviar nada, para que el trigger no
  // registre errores ni reintente.
  if (n.type !== "message" && n.type !== "message_reply") {
    return json({ sent: 0, skipped: "not_message" });
  }

  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );
  const { data: subs, error } = await supabase
    .from("push_subscriptions")
    .select("id, endpoint, p256dh, auth")
    .eq("user_id", userId);
  if (error) return json({ error: "db" }, 500);
  if (!subs?.length) return json({ sent: 0 });

  const appUrl = (Deno.env.get("APP_URL") ??
    "https://botitas-sp.github.io/mo2-social/").replace(/\/?$/, "/");
  const view = typeof n.target_view === "string" ? n.target_view : "";
  const target = typeof n.target_id === "string" ? n.target_id : "";
  const qs = new URLSearchParams();
  if (view) qs.set("push_view", view);
  if (target) qs.set("push_target", target);
  const url = appUrl + "index.html" + (qs.toString() ? "?" + qs : "");

  // v57: en mensajes el tag es POR CONVERSACIÓN («msg-<id>»), no por
  // notificación: si el mismo chat manda otro mensaje, el push nuevo
  // REEMPLAZA al anterior en la bandeja del teléfono en vez de
  // apilarse (sw.js reenvía el tag tal cual, con renotify). El resto
  // de tipos conserva su tag único por notificación.
  const isMsg = (n.type === "message" || n.type === "message_reply") &&
    typeof n.target_id === "string" && n.target_id !== "";
  const rawBody = typeof n.body === "string" ? n.body : "";
  let bodyText = rawBody.slice(0, 180);

  // v61: imagen grande SOLO cuando el aviso es de un mensaje de chat
  // CON FOTO: se busca esa foto en public.messages (service role) y se
  // manda como `image`. En todos los demás casos NO se manda `image`:
  // al desplegar la notificación en Android se ve solo el texto del
  // mensaje, sin la imagen grande del logo (eso era el diseño v59).
  // El icono pequeño (logo) se queda como está. Cualquier fallo de la
  // búsqueda se traga: el push sale igual, solo que sin imagen.
  // No hace falta SQL nuevo: el trigger ya manda la fila completa de
  // notifications (type, actor_id, target_view, target_id=conversación,
  // body, created_at) y la foto se resuelve aquí.
  let image: string | undefined;
  if (isMsg && view === "chat" &&
      /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
        .test(target) &&
      typeof n.actor_id === "string" && n.actor_id) {
    try {
      const { data: rows } = await supabase
        .from("messages")
        .select("body, media_url, created_at")
        .eq("conversation_id", target)
        .eq("sender_id", n.actor_id)
        .eq("media_type", "image")
        .not("media_url", "is", null)
        .order("created_at", { ascending: false })
        .limit(5);
      const found = pickChatPhotoImage(
        (rows ?? []) as Array<Record<string, unknown>>,
        rawBody,
        String(n.type),
        typeof n.created_at === "string" ? Date.parse(n.created_at) : NaN,
      );
      if (found) {
        image = found;
        // Foto sin texto: que el aviso diga algo junto a la imagen.
        if (!bodyText) bodyText = "📷 Foto";
      }
    } catch { /* sin imagen: el push sale solo con texto */ }
  }

  // v69: título real (quien manda, o el grupo/clan) y contador de
  // mensajes no leídos para la insignia del icono de la app.
  // v70: estilo WhatsApp — el icono grande de la notificación es la
  // FOTO DE PERFIL de quien manda el mensaje; el logo de la app va
  // como `badge` (la esquinita pequeña que pone Android/Chrome).
  let senderAvatar = "";
  if (typeof n.actor_id === "string" && n.actor_id) {
    try {
      const { data: ap } = await supabase.from("profiles")
        .select("avatar_url").eq("id", n.actor_id).maybeSingle();
      if (ap && typeof ap.avatar_url === "string" && ap.avatar_url.startsWith("https://")) senderAvatar = ap.avatar_url;
    } catch { /* sin foto: icono de la app */ }
  }
  const storedTitle = typeof n.title === "string" && n.title
    ? n.title : "MO2 Social";
  let pushTitle = storedTitle;
  let badgeCount = 0;
  try { pushTitle = await resolvePushTitle(supabase, n, storedTitle); } catch { /* título guardado */ }
  try { badgeCount = await countUnreadMessages(supabase, userId); } catch { /* sin contador */ }

  const body = JSON.stringify({
    title: pushTitle,
    body: bodyText,
    badge_count: badgeCount,
    icon: senderAvatar || (appUrl + "icon-192.png"),
    badge: appUrl + "icon-192.png",
    // Solo presente si es foto de chat (ver arriba); si no, la llave
    // ni siquiera va en el payload y el SW no pone imagen grande.
    ...(image ? { image } : {}),
    url,
    view,
    target,
    tag: isMsg ? "msg-" + n.target_id
               : "mo2-notif-" + (typeof n.id === "string" ? n.id : "nueva"),
  });

  let sent = 0, removed = 0, failed = 0;
  await Promise.all(subs.map(async (s) => {
    try {
      await webpush.sendNotification(
        { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        body,
        { TTL: 86400, urgency: "high" },
      );
      sent++;
    } catch (e) {
      const status = (e as { statusCode?: number })?.statusCode;
      if (status === 404 || status === 410) {
        // Suscripción muerta (app desinstalada / permiso revocado): limpiar.
        await supabase.from("push_subscriptions").delete().eq("id", s.id);
        removed++;
      } else {
        failed++;
      }
    }
  }));

  // Sin endpoints ni llaves en la respuesta/logs.
  return json({ sent, removed, failed });
});
