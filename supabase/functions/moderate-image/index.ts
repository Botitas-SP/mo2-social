// MO2 Social — filtro +18 con Sightengine (Supabase Edge Function)
//
// Secrets requeridos en Supabase (Edge Functions > Secrets):
//   SIGHTENGINE_USER    api_user de la cuenta de Sightengine
//   SIGHTENGINE_SECRET  api_secret de la cuenta de Sightengine
// (También acepta los nombres SIGHTENGINE_API_USER / SIGHTENGINE_API_SECRET.)
// Secret opcional:
//   MODERATE_IMAGE_SECRET  si se define, acepta el header
//                          "x-moderate-secret" con ese valor como vía
//                          interna; si no, exige el JWT de un usuario
//                          autenticado (lo manda la app con su sesión).
// SUPABASE_URL y SUPABASE_ANON_KEY los inyecta Supabase solo.
//
// Despliegue: supabase functions deploy moderate-image
// (JWT activado: la propia función valida el token del usuario).
//
// Entrada (POST JSON): { url: "https://…/media/…" }
//                      o { path: "uid/archivo.webp", bucket?: "media" }
// Salida: { adult: boolean, score: number, reason: string,
//           quota_exceeded?: boolean, checked: boolean }
//
// UMBRAL +18: con el modelo nudity-2.1 de Sightengine se bloquea si
// cualquiera de estas clases llega a 0.7 o más:
//   sexual_activity, sexual_display o explicit (si el modelo la trae).
// Lo sugerente/erótica por debajo de ese umbral NO bloquea.
//
// REGLA DE MIGUEL (cuota): si Sightengine falla (status "fail", error
// HTTP, red caída o secrets sin configurar) se responde adult:false con
// quota_exceeded:true y la app PUBLICA la imagen igual, confiando en los
// reportes de los usuarios. Nunca se bloquea por un fallo del servicio.
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, x-moderate-secret",
};

const BLOCK_AT = 0.7;
const BLOCK_CLASSES = ["sexual_activity", "sexual_display", "explicit"];

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...cors, "Content-Type": "application/json" },
    });
  // Fallo del servicio = se publica (regla de cuota de Miguel).
  const passThrough = (reason: string) =>
    json({ adult: false, score: 0, reason, quota_exceeded: true, checked: false });

  if (req.method !== "POST") return json({ error: "method" }, 405);

  // ===== Autenticación: secreto interno O JWT de usuario =====
  const internalSecret = Deno.env.get("MODERATE_IMAGE_SECRET");
  const viaSecret = !!internalSecret &&
    req.headers.get("x-moderate-secret") === internalSecret;
  if (!viaSecret) {
    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.replace(/^Bearer\s+/i, "");
    if (!token) return json({ error: "unauthorized" }, 401);
    const sb = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_ANON_KEY")!,
    );
    const { data, error } = await sb.auth.getUser(token);
    if (error || !data?.user) return json({ error: "unauthorized" }, 401);
  }

  // ===== Entrada: url directa o path de Storage =====
  let payload: Record<string, unknown>;
  try {
    payload = await req.json();
  } catch {
    return json({ error: "bad_json" }, 400);
  }
  let imageUrl = typeof payload.url === "string" ? payload.url : "";
  if (!imageUrl && typeof payload.path === "string" && payload.path) {
    const bucket = typeof payload.bucket === "string" && payload.bucket
      ? payload.bucket
      : "media";
    const base = (Deno.env.get("SUPABASE_URL") || "").replace(/\/$/, "");
    imageUrl = `${base}/storage/v1/object/public/${bucket}/${payload.path}`;
  }
  if (!/^https:\/\//i.test(imageUrl)) return json({ error: "missing_url" }, 400);

  // ===== Sightengine =====
  const apiUser = Deno.env.get("SIGHTENGINE_USER") ||
    Deno.env.get("SIGHTENGINE_API_USER");
  const apiSecret = Deno.env.get("SIGHTENGINE_SECRET") ||
    Deno.env.get("SIGHTENGINE_API_SECRET");
  if (!apiUser || !apiSecret) return passThrough("not_configured");

  const check = new URL("https://api.sightengine.com/1.0/check.json");
  check.searchParams.set("url", imageUrl);
  check.searchParams.set("models", "nudity-2.1");
  check.searchParams.set("api_user", apiUser);
  check.searchParams.set("api_secret", apiSecret);

  let data: Record<string, unknown>;
  try {
    const res = await fetch(check.toString());
    if (!res.ok) return passThrough("sightengine_http_" + res.status);
    data = await res.json();
  } catch {
    return passThrough("sightengine_network");
  }
  if (!data || data.status !== "success") {
    // status "fail" = error o cuota agotada: se publica (regla de Miguel).
    return passThrough("sightengine_fail");
  }

  const nudity = (data.nudity ?? {}) as Record<string, unknown>;
  let score = 0;
  let topClass = "";
  for (const cls of BLOCK_CLASSES) {
    const v = typeof nudity[cls] === "number" ? (nudity[cls] as number) : 0;
    if (v > score) {
      score = v;
      topClass = cls;
    }
  }
  const adult = score >= BLOCK_AT;
  return json({
    adult,
    score,
    reason: adult ? "+18:" + topClass : "ok",
    checked: true,
  });
});
