import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const OTP_EXPIRY_SECONDS = 300; // 5 minutes
const RESEND_COOLDOWN_SECONDS = 60;
const MAX_OTP_PER_HOUR = 5;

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

function randomHex(byteLen: number): string {
  const bytes = new Uint8Array(byteLen);
  crypto.getRandomValues(bytes);
  return Array.from(bytes)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function generateNumericOtp6(): string {
  const arr = new Uint32Array(1);
  const limit = Math.floor(0xffffffff / 1_000_000) * 1_000_000;
  let val = 0;
  do {
    crypto.getRandomValues(arr);
    val = arr[0];
  } while (val >= limit);
  return (val % 1_000_000).toString().padStart(6, "0");
}

async function sendOtpEmailViaBrevo(toEmail: string, otp: string): Promise<void> {
  const apiKey = Deno.env.get("BREVO_API_KEY") ?? "";
  const senderEmail = Deno.env.get("OTP_SENDER_EMAIL") ?? "";
  if (!apiKey || !senderEmail) {
    throw new Error("Email delivery credentials are not configured on the server.");
  }

  const resp = await fetch("https://api.brevo.com/v3/smtp/email", {
    method: "POST",
    headers: {
      "api-key": apiKey,
      "Content-Type": "application/json",
      "Accept": "application/json",
    },
    body: JSON.stringify({
      sender: {
        name: "Smart Attendance System",
        email: senderEmail,
      },
      to: [{ email: toEmail }],
      subject: "Your Smart Attendance System login code",
      textContent:
        `Your Smart Attendance System login code is ${otp}. It expires in 5 minutes. If this wasn't you, change your password.`,
    }),
  });

  if (!resp.ok) {
    const errText = await resp.text();
    throw new Error(`Email delivery failed (${resp.status}): ${errText}`);
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    const body = await req.json();
    const requestId = String(body?.request_id ?? "").trim();
    if (!requestId) {
      return jsonResponse(400, {
        error: "bad_request",
        message: "request_id is required.",
      });
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: existingRow, error: fetchErr } = await admin
      .from("login_otps")
      .select("id, user_id")
      .eq("id", requestId)
      .maybeSingle();

    if (fetchErr || !existingRow) {
      return jsonResponse(404, {
        error: "not_found",
        message: "Login request not found. Please sign in again.",
      });
    }

    const userId = existingRow.user_id as string;

    const { data: profile } = await admin
      .from("profiles")
      .select("role, email")
      .eq("id", userId)
      .maybeSingle();

    if (!profile || profile.role !== "teacher") {
      return jsonResponse(403, {
        error: "forbidden",
        message: "Email OTP verification applies only to teacher accounts.",
      });
    }

    const oneHourAgo = new Date(Date.now() - 60 * 60 * 1000).toISOString();
    const { data: recentOtps } = await admin
      .from("login_otps")
      .select("created_at")
      .eq("user_id", userId)
      .gte("created_at", oneHourAgo)
      .order("created_at", { ascending: false });

    const otpList = recentOtps ?? [];
    if (otpList.length > 0) {
      const latestMs = new Date(otpList[0].created_at as string).getTime();
      const elapsedSec = Math.floor((Date.now() - latestMs) / 1000);
      if (elapsedSec < RESEND_COOLDOWN_SECONDS) {
        const waitSec = RESEND_COOLDOWN_SECONDS - elapsedSec;
        return jsonResponse(429, {
          error: "cooldown",
          retry_after: waitSec,
          message: `Please wait ${waitSec}s before requesting another login code.`,
        });
      }
    }

    if (otpList.length >= MAX_OTP_PER_HOUR) {
      return jsonResponse(429, {
        error: "hourly_limit",
        message:
          "Maximum OTP emails per hour reached (5). Please try again later.",
      });
    }

    // Invalidate older unused OTPs before creating the new code.
    await admin
      .from("login_otps")
      .update({ used: true })
      .eq("user_id", userId)
      .eq("used", false);

    const otp = generateNumericOtp6();
    const salt = randomHex(16);
    const otpHash = await sha256Hex(otp + salt);
    const expiresAt = new Date(
      Date.now() + OTP_EXPIRY_SECONDS * 1000,
    ).toISOString();

    const { data: insertedOtp, error: insertErr } = await admin
      .from("login_otps")
      .insert({
        user_id: userId,
        otp_hash: otpHash,
        salt,
        expires_at: expiresAt,
        attempts: 0,
        used: false,
      })
      .select("id")
      .single();

    if (insertErr || !insertedOtp) {
      return jsonResponse(500, {
        error: "db_error",
        message: insertErr?.message ?? "Could not create new login verification code.",
      });
    }

    try {
      await sendOtpEmailViaBrevo(profile.email as string, otp);
    } catch (mailErr) {
      await admin
        .from("login_otps")
        .update({ used: true })
        .eq("id", insertedOtp.id);
      return jsonResponse(502, {
        error: "email_failed",
        message:
          mailErr instanceof Error
            ? mailErr.message
            : "Could not resend login verification email.",
      });
    }

    return jsonResponse(200, {
      request_id: insertedOtp.id,
      requires_otp: true,
      expires_in: OTP_EXPIRY_SECONDS,
      resend_after: RESEND_COOLDOWN_SECONDS,
    });
  } catch (err) {
    return jsonResponse(500, {
      error: "server_error",
      message: err instanceof Error ? err.message : "Unexpected error",
    });
  }
});
