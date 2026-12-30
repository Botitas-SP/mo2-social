// MO2 Social — cambiar el ID de jugador SIN romper el acceso
// (Supabase Edge Function).
//
// EL PROBLEMA: el inicio de sesión deriva el correo interno de
// Supabase Auth desde el player_id (ver emailForId en el frontend):
//   id-<hex de los bytes UTF-8 del ID>@mo2social.app
// Si solo se cambia profiles.player_id, el correo de Auth queda con
// el ID viejo y la persona ya NO puede entrar con su ID nuevo.
// Esta función cambia AMBOS a la vez, con la llave maestra
// (service_role) que solo vive en el servidor.
//
// QUIÉN PUEDE LLAMARLA: un usuario autenticado que sea
//   (a) el Super Admin (puede cambiar el ID de cualquiera, incluso
//       el suyo desde Ajustes), o
//   (b) el propio dueño de la cuenta (target_user_id = su id).
// La app solo ofrece la opción al Super Admin; la vía (b) existe
// porque el «Cambiar mi ID» de Ajustes la usa sobre su propia cuenta.
//
// Secrets: SUPABASE_URL, SUPABASE_ANON_KEY y
// SUPABASE_SERVICE_ROLE_KEY los inyecta Supabase solo (no hay que
// crear ninguno nuevo).
//
// Despliegue: supabase functions deploy change-player-id
// (JWT ACTIVADO: NO usar --no-verify-jwt; la función valida el JWT
// del llamante por su cuenta, como moderate-image).
//
// Entrada (POST JSON): { target_user_id: "<uuid>", new_player_id: "47594" }
// Salida:  { ok: true, player_id, email }  o  { error: "mensaje", code }
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

/* MISMA fórmula que emailForId() en el frontend: hex de los bytes
   UTF-8 del ID recortado. No cambiar sin cambiar también el frontend. */
function emailForId(playerId: string): string {
  const bytes = new TextEncoder().encode(String(playerId).trim());
  return "id-" +
    [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("") +
    "@mo2social.app";
}

/* Formato que acepta el registro: texto sin espacios (el registro
   solo exige que no esté vacío; aquí se acota a 30 caracteres). */
function validPlayerId(id: string): boolean {
  return /^\S{1,30}$/.test(id);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...cors, "Content-Type": "application/json" },
    });
  if (req.method !== "POST") return json({ error: "method" }, 405);

  // ===== 1) JWT del llamante =====
  const authHeader = req.headers.get("Authorization") || "";
  const token = authHeader.replace(/^Bearer\s+/i, "");
  if (!token) return json({ error: "unauthorized", code: "no_token" }, 401);
  const url = Deno.env.get("SUPABASE_URL")!;
  const anon = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!);
  const { data: callerData, error: callerErr } = await anon.auth.getUser(token);
  if (callerErr || !callerData?.user) {
    return json({ error: "unauthorized", code: "bad_token" }, 401);
  }
  const callerId = callerData.user.id;

  // ===== 2) Entrada =====
  let payload: Record<string, unknown>;
  try {
    payload = await req.json();
  } catch {
    return json({ error: "bad_json", code: "bad_json" }, 400);
  }
  const targetUserId = typeof payload.target_user_id === "string"
    ? payload.target_user_id
    : "";
  const newPlayerId = typeof payload.new_player_id === "string"
    ? payload.new_player_id.trim()
    : "";
  if (!targetUserId) {
    return json({ error: "Falta el usuario.", code: "missing_target" }, 400);
  }
  if (!validPlayerId(newPlayerId)) {
    return json({
      error: "El ID nuevo no es válido: escribe un ID sin espacios (máximo 30 caracteres).",
      code: "invalid_id",
    }, 400);
  }

  // Cliente con llave maestra (solo servidor) para Auth Admin y profiles.
  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  // ===== 3) Permiso: Super Admin o el propio dueño =====
  const { data: callerProfile } = await admin
    .from("profiles")
    .select("id, is_super_admin")
    .eq("id", callerId)
    .maybeSingle();
  const isAdmin = !!callerProfile?.is_super_admin;
  if (!isAdmin && callerId !== targetUserId) {
    return json({
      error: "Solo el administrador puede cambiar el ID de otra cuenta.",
      code: "forbidden",
    }, 403);
  }

  // ===== 4) La cuenta destino existe =====
  const { data: target } = await admin
    .from("profiles")
    .select("id, player_id")
    .eq("id", targetUserId)
    .maybeSingle();
  if (!target) {
    return json({ error: "Esa cuenta no existe.", code: "target_not_found" }, 404);
  }
  if (String(target.player_id).toLowerCase() === newPlayerId.toLowerCase()) {
    return json({ ok: true, unchanged: true, player_id: target.player_id });
  }

  // ===== 5) El ID nuevo no lo usa OTRA cuenta (sin importar mayúsculas) =====
  const { data: taken } = await admin
    .from("profiles")
    .select("id")
    .ilike("player_id", newPlayerId)
    .neq("id", targetUserId)
    .limit(1);
  if (taken && taken.length) {
    return json({ error: "Este ID ya está en uso.", code: "id_taken" }, 409);
  }

  // ===== 6) El correo derivado nuevo no lo tiene OTRA cuenta de Auth =====
  const newEmail = emailForId(newPlayerId);
  const { data: targetAuth } = await admin.auth.admin.getUserById(targetUserId);
  const oldEmail = targetAuth?.user?.email || emailForId(String(target.player_id));
  // listUsers no filtra por correo: se revisa página por página.
  for (let page = 1; page <= 20; page++) {
    const { data: list, error: listErr } = await admin.auth.admin.listUsers({
      page,
      perPage: 1000,
    });
    if (listErr || !list?.users?.length) break;
    const clash = list.users.find((u) =>
      u.id !== targetUserId && (u.email || "").toLowerCase() === newEmail
    );
    if (clash) {
      return json({
        error: "Este ID ya está en uso.",
        code: "auth_email_taken",
      }, 409);
    }
    if (list.users.length < 1000) break;
  }

  // ===== 7) Primero Auth (correo nuevo, ya confirmado) y luego profiles;
  //           si profiles falla, se regresa el correo al anterior. =====
  const { error: authErr } = await admin.auth.admin.updateUserById(
    targetUserId,
    { email: newEmail, email_confirm: true },
  );
  if (authErr) {
    const taken = /already|exists|registered/i.test(authErr.message || "");
    return json({
      error: taken
        ? "Este ID ya está en uso."
        : "No se pudo actualizar el acceso de la cuenta.",
      code: taken ? "auth_email_taken" : "auth_update_failed",
    }, taken ? 409 : 500);
  }
  const { error: profErr } = await admin
    .from("profiles")
    .update({ player_id: newPlayerId })
    .eq("id", targetUserId);
  if (profErr) {
    // Revertir el correo para que el acceso quede como estaba.
    try {
      await admin.auth.admin.updateUserById(targetUserId, {
        email: oldEmail,
        email_confirm: true,
      });
    } catch { /* queda el aviso en el error devuelto */ }
    return json({
      error: "No se pudo guardar el ID nuevo; el acceso quedó como estaba.",
      code: "profile_update_failed",
    }, 500);
  }

  return json({ ok: true, player_id: newPlayerId, email: newEmail });
});
