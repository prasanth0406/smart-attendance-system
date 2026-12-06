import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const EMBEDDING_DIM = 128;
const REQUIRED_SAMPLES = 3;
const MIN_CONSISTENCY = Number(
  Deno.env.get("FACE_ENROLL_CONSISTENCY_THRESHOLD") ?? "0.65",
);
const VALID_POSES = new Set(["front", "left", "right"]);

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

function dot(a: number[], b: number[]): number {
  let s = 0;
  for (let i = 0; i < a.length; i++) s += a[i] * b[i];
  return s;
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
        "Face enrollment is only available for student accounts.",
      );
    }

    const body = await req.json();
    const rawSamples = body?.samples;
    const modelVersion =
      String(body?.model_version ?? "").trim() || "mobilefacenet_v1_112_128";

    if (!Array.isArray(rawSamples) || rawSamples.length !== REQUIRED_SAMPLES) {
      return jsonError(
        400,
        "bad_request",
        `Exactly ${REQUIRED_SAMPLES} face embedding samples (front, left, right) are required.`,
      );
    }

    const normalizedSamples: { pose: string; embedding: number[] }[] = [];
    const seenPoses = new Set<string>();
    for (const sample of rawSamples) {
      const pose = String(sample?.pose ?? "").trim().toLowerCase();
      if (!VALID_POSES.has(pose)) {
        return jsonError(400, "bad_request", "Invalid pose label.");
      }
      if (seenPoses.has(pose)) {
        return jsonError(
          400,
          "bad_request",
          "Duplicate pose label. Provide front, left, and right samples.",
        );
      }
      seenPoses.add(pose);
      const normalized = l2Normalize(sample?.embedding);
      if (!normalized) {
        return jsonError(
          400,
          "bad_request",
          `Each embedding must be a valid ${EMBEDDING_DIM}-dim numeric vector.`,
        );
      }
      normalizedSamples.push({ pose, embedding: normalized });
    }

    // Check mutual pairwise cosine consistency across the 3 samples.
    let simSum = 0;
    let pairs = 0;
    for (let i = 0; i < normalizedSamples.length; i++) {
      for (let j = i + 1; j < normalizedSamples.length; j++) {
        simSum += dot(
          normalizedSamples[i].embedding,
          normalizedSamples[j].embedding,
        );
        pairs++;
      }
    }
    const meanSim = pairs > 0 ? simSum / pairs : 0;
    if (meanSim < MIN_CONSISTENCY) {
      return jsonError(
        400,
        "poor_capture",
        "Captured face frames were not consistent enough. Ensure good lighting, look at the camera, and retry.",
      );
    }

    await admin.from("face_embeddings").delete().eq("user_id", userId);
    await admin.from("face_verifications").delete().eq("user_id", userId);

    const rows = normalizedSamples.map((s) => ({
      user_id: userId,
      pose: s.pose,
      model_version: modelVersion,
      embedding: `[${s.embedding.join(",")}]`,
    }));

    const { error: insertErr } = await admin.from("face_embeddings").insert(rows);
    if (insertErr) {
      return jsonError(500, "db_error", insertErr.message);
    }

    return new Response(
      JSON.stringify({
        success: true,
        count: rows.length,
        mean_consistency: meanSim,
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
