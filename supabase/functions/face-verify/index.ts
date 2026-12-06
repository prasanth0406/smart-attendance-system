import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const EMBEDDING_DIM = 128;
const MATCH_THRESHOLD = Number(Deno.env.get("FACE_MATCH_THRESHOLD") ?? "0.60");
const MAX_FAILED_ATTEMPTS = 5;
const LOCKOUT_MINUTES = 15;
const VERIFICATION_TTL_MINUTES = 5;

function l2Normalize(vec: unknown): number[] | null {
  if (!Array.isArray(vec) || vec.length !== EMBEDDING_DIM) return null;
  const nums: number[] = [];
  let sumSq = 0;
  for (const v of vec) {
    if (typeof v !== "number" || !Number.isFinite(v)) return null;
    nums.push(v);
    sumSq += v * v;
  }
  const norm = Math.sqrt(sumSq);
  if (norm < 1e-6) return null;
  return nums.map((v) => v / norm);
}

function getClientIp(req: Request): string {
  const fwd = req.headers.get("x-forwarded-for");
  if (fwd) return fwd.split(",")[0].trim();
  return req.headers.get("cf-connecting-ip") ?? "unknown";
}

function jsonError(status: number, error: string, message: string): Response {
  return new Response(
    JSON.stringify({ error, message }),
    { status, headers: { ...corsHeaders, "Content-Type": "application/json" } },
  );
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    const authHeader = req.headers.get("Authorization") ?? "";
    const jwt = authHeader.startsWith("Bearer ")
      ? authHeader.slice(7).trim()
      : "";
    if (!jwt) {
      return jsonError(401, "unauthorized", "Authentication required.");
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: userData, error: userErr } = await admin.auth.getUser(jwt);
    if (userErr || !userData?.user) {
      return jsonError(401, "unauthorized", "Invalid or expired session.");
    }

    const userId = userData.user.id;
    const { data: profile, error: profErr } = await admin
      .from("profiles")
      .select("role")
      .eq("id", userId)
      .maybeSingle();

    if (profErr || !profile || profile.role !== "student") {
      return jsonError(
        403,
        "forbidden",
        "Face verification is only available for student accounts.",
      );
    }

    const body = await req.json();
    const normalizedQuery = l2Normalize(body?.embedding);
    if (!normalizedQuery) {
      return jsonError(
        400,
        "bad_request",
        `A valid ${EMBEDDING_DIM}-dim embedding vector is required.`,
      );
    }

    const ip = getClientIp(req);

    // Rate limit: 5 consecutive failed attempts lock face verification for 15 minutes.
    const windowStart = new Date(
      Date.now() - LOCKOUT_MINUTES * 60 * 1000,
    ).toISOString();
    const { data: recentAttempts } = await admin
      .from("face_verify_attempts")
      .select("success, created_at")
      .eq("user_id", userId)
      .gte("created_at", windowStart)
      .order("created_at", { ascending: false })
      .limit(20);

    let consecutiveFailures = 0;
    for (const attempt of recentAttempts ?? []) {
      if (attempt.success === true) break;
      consecutiveFailures++;
    }

    if (consecutiveFailures >= MAX_FAILED_ATTEMPTS) {
      return jsonError(
        429,
        "rate_limited",
        "Face verification is temporarily locked for 15 minutes after 5 failed attempts.",
      );
    }

    // Check student has enrolled face embeddings.
    const { count: enrolledCount } = await admin
      .from("face_embeddings")
      .select("id", { count: "exact", head: true })
      .eq("user_id", userId);

    if (!enrolledCount || enrolledCount === 0) {
      return jsonError(
        400,
        "face_not_registered",
        "Face registration is incomplete. Please complete your face registration first.",
      );
    }

    const vecLiteral = `[${normalizedQuery.join(",")}]`;
    const { data: score, error: rpcErr } = await admin.rpc(
      "match_face_embedding",
      {
        p_user_id: userId,
        p_query: vecLiteral,
      },
    );

    if (rpcErr) {
      return jsonError(500, "db_error", rpcErr.message);
    }

    const similarity = typeof score === "number" ? score : Number(score ?? -1);
    if (similarity < MATCH_THRESHOLD) {
      await admin.from("face_verify_attempts").insert({
        user_id: userId,
        ip,
        success: false,
      });
      return jsonError(
        401,
        "face_not_recognized",
        "Face not recognized. Improve lighting, blink naturally, and try again.",
      );
    }

    await admin.from("face_verify_attempts").insert({
      user_id: userId,
      ip,
      success: true,
    });

    const now = new Date();
    const expiresAt = new Date(
      now.getTime() + VERIFICATION_TTL_MINUTES * 60 * 1000,
    ).toISOString();

    const { error: verErr } = await admin.from("face_verifications").insert({
      user_id: userId,
      verified_at: now.toISOString(),
      expires_at: expiresAt,
      used: false,
    });

    if (verErr) {
      return jsonError(500, "db_error", verErr.message);
    }

    return new Response(
      JSON.stringify({
        verified: true,
        expires_at: expiresAt,
      }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } },
    );
  } catch (err) {
    return jsonError(
      500,
      "server_error",
      err instanceof Error ? err.message : "Unexpected error",
    );
  }
});
