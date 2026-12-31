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

  const body = JSON.stringify({
    title: typeof n.title === "string" && n.title ? n.title : "MO2 Social",
    body: bodyText,
    icon: appUrl + "icon-192.png",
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
        { TTL: 86400, urgency: n.type === "message" ? "high" : "normal" },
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
