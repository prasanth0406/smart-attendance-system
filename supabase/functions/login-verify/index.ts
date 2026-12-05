import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const MAX_ATTEMPTS = 5;

function jsonResponse(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

async function sha256Hex(input: string): Promise<string> {
  const bytes = new TextEncoder().encode(input);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function timingSafeEqualHex(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    const body = await req.json();
    const requestId = String(body?.request_id ?? "").trim();
    const otp = String(body?.otp ?? "").trim();

    if (!requestId || !/^\d{6}$/.test(otp)) {
      return jsonResponse(400, {
        error: "bad_request",
        message: "A valid request_id and 6-digit code are required.",
      });
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: otpRow, error: fetchErr } = await admin
      .from("login_otps")
      .select("id, user_id, otp_hash, salt, expires_at, attempts, used")
      .eq("id", requestId)
      .maybeSingle();

    if (fetchErr || !otpRow || otpRow.used === true) {
      return jsonResponse(400, {
        error: "invalid_or_used",
        message: "This login code is invalid or has already been used.",
      });
    }

    if (new Date(otpRow.expires_at as string).getTime() <= Date.now()) {
      await admin
        .from("login_otps")
        .update({ used: true })
        .eq("id", otpRow.id);
      return jsonResponse(400, {
        error: "otp_expired",
        message: "This login code has expired. Tap Resend code to receive a new one.",
      });
    }

    const currentAttempts = Number(otpRow.attempts ?? 0);
    if (currentAttempts >= MAX_ATTEMPTS) {
      await admin
        .from("login_otps")
        .update({ used: true })
        .eq("id", otpRow.id);
      return jsonResponse(429, {
        error: "too_many_attempts",
        attempts_remaining: 0,
        message: "Too many wrong attempts. Request a new code.",
      });
    }

    const candidateHash = await sha256Hex(otp + String(otpRow.salt));
    const matches = timingSafeEqualHex(candidateHash, String(otpRow.otp_hash));

    if (!matches) {
      const nextAttempts = currentAttempts + 1;
      const exhausted = nextAttempts >= MAX_ATTEMPTS;
      await admin
        .from("login_otps")
        .update({
          attempts: nextAttempts,
          used: exhausted,
        })
        .eq("id", otpRow.id);

      const remaining = Math.max(0, MAX_ATTEMPTS - nextAttempts);
      return jsonResponse(exhausted ? 429 : 401, {
        error: exhausted ? "too_many_attempts" : "invalid_otp",
        attempts_remaining: remaining,
        message: exhausted
          ? "Too many wrong attempts. This code has been invalidated; request a new code."
          : `Incorrect code. ${remaining} attempt${remaining === 1 ? "" : "s"} remaining.`,
      });
    }

    // Mark OTP as used atomically so concurrent reuse fails.
    const { data: consumed, error: consumeErr } = await admin
      .from("login_otps")
      .update({ used: true })
      .eq("id", otpRow.id)
      .eq("used", false)
      .select("id")
      .maybeSingle();

    if (consumeErr || !consumed) {
      return jsonResponse(400, {
        error: "invalid_or_used",
        message: "This login code has already been used.",
      });
    }

    const { data: userLookup, error: userErr } = await admin.auth.admin
      .getUserById(otpRow.user_id as string);
    if (userErr || !userLookup?.user?.email) {
      return jsonResponse(404, {
        error: "user_not_found",
        message: "Associated account could not be loaded.",
      });
    }

    const { data: linkData, error: linkErr } = await admin.auth.admin
      .generateLink({
        type: "magiclink",
        email: userLookup.user.email,
      });

    const tokenHash = linkData?.properties?.hashed_token;
    if (linkErr || !tokenHash) {
      return jsonResponse(500, {
        error: "session_error",
        message: linkErr?.message ?? "Could not issue verification token.",
      });
    }

    return jsonResponse(200, {
      token_hash: tokenHash,
      verification_type: "magiclink",
    });
  } catch (err) {
    return jsonResponse(500, {
      error: "server_error",
      message: err instanceof Error ? err.message : "Unexpected error",
    });
  }
});
