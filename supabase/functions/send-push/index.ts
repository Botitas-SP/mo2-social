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
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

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
  const body = JSON.stringify({
    title: typeof n.title === "string" && n.title ? n.title : "MO2 Social",
    body: typeof n.body === "string" ? n.body.slice(0, 180) : "",
    // v59: diseño con logo — el SW los usa como icono de la
    // notificación e imagen grande al desplegarla en Android.
    // Si el SW no los recibiera, usa las mismas URL como respaldo.
    icon: appUrl + "icon-192.png",
    image: appUrl + "icon-512.png",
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
