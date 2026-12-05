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
const MAX_PASSWORD_FAILURES = 5;
const PASSWORD_LOCKOUT_MINUTES = 15;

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
  // Rejection sampling to avoid modulo bias
  const limit = Math.floor(0xffffffff / 1_000_000) * 1_000_000;
  let val = 0;
  do {
    crypto.getRandomValues(arr);
    val = arr[0];
  } while (val >= limit);
  return (val % 1_000_000).toString().padStart(6, "0");
}

function getClientIp(req: Request): string {
  const fwd = req.headers.get("x-forwarded-for");
  if (fwd) return fwd.split(",")[0].trim();
  return req.headers.get("cf-connecting-ip") ?? "unknown";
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
    const email = String(body?.email ?? "").trim().toLowerCase();
    const password = String(body?.password ?? "");
    const expectedRole = String(body?.expected_role ?? "").trim().toLowerCase();

    if (!email || !password) {
      return jsonResponse(400, {
        error: "bad_request",
        message: "Email and password are required.",
      });
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const ip = getClientIp(req);
    const emailHash = await sha256Hex(email);

    // Check 15-minute lockout after 5 wrong passwords.
    const lockoutStart = new Date(
      Date.now() - PASSWORD_LOCKOUT_MINUTES * 60 * 1000,
    ).toISOString();
    const { data: recentPwAttempts } = await admin
      .from("login_password_attempts")
      .select("success, created_at")
      .eq("email_hash", emailHash)
      .gte("created_at", lockoutStart)
      .order("created_at", { ascending: false })
      .limit(20);

    let consecutivePwFails = 0;
    for (const row of recentPwAttempts ?? []) {
      if (row.success === true) break;
      consecutivePwFails++;
    }
    if (consecutivePwFails >= MAX_PASSWORD_FAILURES) {
      return jsonResponse(429, {
        error: "rate_limited",
        message:
          "Too many wrong password attempts. Account login is temporarily locked for 15 minutes.",
      });
    }

    // Verify password with a throwaway anon client and discard its session.
    const throwaway = createClient(supabaseUrl, anonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const { data: pwData, error: pwErr } =
      await throwaway.auth.signInWithPassword({ email, password });

    if (pwErr || !pwData?.user) {
      await admin.from("login_password_attempts").insert({
        email_hash: emailHash,
        success: false,
        ip,
      });
      return jsonResponse(401, {
        error: "invalid_credentials",
        message: "Invalid email or password.",
      });
    }

    await admin.from("login_password_attempts").insert({
      email_hash: emailHash,
      success: true,
      ip,
    });

    const user = pwData.user;
    const { data: profile, error: profErr } = await admin
      .from("profiles")
      .select("role")
      .eq("id", user.id)
      .maybeSingle();

    if (profErr || !profile) {
      return jsonResponse(404, {
        error: "profile_not_found",
        message: "Account profile was not found. Please contact support.",
      });
    }

    if (
      (expectedRole === "teacher" || expectedRole === "student") &&
      profile.role !== expectedRole
    ) {
      const realLabel = profile.role === "teacher" ? "Teacher" : "Student";
      return jsonResponse(403, {
        error: "role_mismatch",
        message:
          `This account is registered as a ${realLabel}. Please switch to the ${realLabel} login tab.`,
      });
    }

    // Student accounts skip OTP and receive a single-use magiclink token immediately.
    if (profile.role !== "teacher") {
      const { data: linkData, error: linkErr } = await admin.auth.admin
        .generateLink({
          type: "magiclink",
          email: user.email ?? email,
        });
      const tokenHash = linkData?.properties?.hashed_token;
      if (linkErr || !tokenHash) {
        return jsonResponse(500, {
          error: "session_error",
          message: linkErr?.message ?? "Could not issue login verification token.",
        });
      }
      return jsonResponse(200, {
        requires_otp: false,
        token_hash: tokenHash,
      });
    }

    // Teacher account: enforce 60s cooldown and max 5 OTP emails per hour.
    const oneHourAgo = new Date(Date.now() - 60 * 60 * 1000).toISOString();
    const { data: recentOtps } = await admin
      .from("login_otps")
      .select("created_at")
      .eq("user_id", user.id)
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

    // Invalidate older unused OTPs for this teacher.
    await admin
      .from("login_otps")
      .update({ used: true })
      .eq("user_id", user.id)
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
        user_id: user.id,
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
        message: insertErr?.message ?? "Could not store login verification code.",
      });
    }

    try {
      await sendOtpEmailViaBrevo(user.email ?? email, otp);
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
            : "Could not send login verification email.",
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
