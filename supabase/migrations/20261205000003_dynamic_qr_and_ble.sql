-- Dynamic 10-second Rotating QR + BLE Proximity Verification

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. ADD BLE COLUMNS TO attendance_sessions
ALTER TABLE public.attendance_sessions
  ADD COLUMN IF NOT EXISTS require_ble boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS ble_uuid uuid NOT NULL DEFAULT gen_random_uuid();

CREATE INDEX IF NOT EXISTS idx_attendance_sessions_ble_uuid
  ON public.attendance_sessions(ble_uuid);

-- 2. CREATE session_secrets (locked down: zero direct RLS access)
CREATE TABLE IF NOT EXISTS public.session_secrets (
  session_id uuid PRIMARY KEY REFERENCES public.attendance_sessions(id) ON DELETE CASCADE,
  secret text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.session_secrets ENABLE ROW LEVEL SECURITY;

-- Backfill any existing sessions without a secret
INSERT INTO public.session_secrets (session_id, secret)
SELECT s.id, encode(extensions.gen_random_bytes(32), 'hex')
FROM public.attendance_sessions s
WHERE NOT EXISTS (
  SELECT 1 FROM public.session_secrets ss WHERE ss.session_id = s.id
);

CREATE OR REPLACE FUNCTION public.create_session_secret()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  INSERT INTO public.session_secrets (session_id, secret)
  VALUES (NEW.id, encode(extensions.gen_random_bytes(32), 'hex'))
  ON CONFLICT (session_id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_attendance_session_created ON public.attendance_sessions;
CREATE TRIGGER on_attendance_session_created
  AFTER INSERT ON public.attendance_sessions
  FOR EACH ROW EXECUTE FUNCTION public.create_session_secret();

-- 3. INTERNAL HMAC / DIGEST HELPERS (not directly callable by clients)
CREATE OR REPLACE FUNCTION public._compute_slot_token(p_secret text, p_slot bigint)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = public, extensions
AS $$
  SELECT substr(encode(extensions.hmac(p_slot::text, p_secret, 'sha256'), 'hex'), 1, 10);
$$;

CREATE OR REPLACE FUNCTION public._compute_slot_manual_code(p_secret text, p_slot bigint)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $$
DECLARE
  v_hex text;
  v_num bigint;
BEGIN
  v_hex := encode(extensions.hmac(p_slot::text, p_secret, 'sha256'), 'hex');
  v_num := (('x' || substr(v_hex, 1, 8))::bit(32)::bigint) & 2147483647;
  RETURN lpad((v_num % 1000000)::text, 6, '0');
END;
$$;

CREATE OR REPLACE FUNCTION public._compute_ble_digest(p_ble_uuid uuid, p_slot bigint)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = public, extensions
AS $$
  SELECT substr(
    encode(
      extensions.digest(lower(p_ble_uuid::text) || ':' || p_slot::text, 'sha256'),
      'hex'
    ),
    1,
    16
  );
$$;

REVOKE ALL ON FUNCTION public._compute_slot_token(text, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._compute_slot_manual_code(text, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._compute_ble_digest(uuid, bigint) FROM PUBLIC, anon, authenticated;

-- 4. UPDATE start_attendance_session TO SUPPORT require_ble & ble_uuid
DROP FUNCTION IF EXISTS public.start_attendance_session(uuid, text, integer);

CREATE OR REPLACE FUNCTION public.start_attendance_session(
  p_class_id uuid,
  p_session_code text DEFAULT '000000',
  p_duration_minutes integer DEFAULT 10,
  p_require_ble boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_class record;
  v_now timestamptz := now();
  v_expires timestamptz;
  v_session record;
  v_secret text;
  v_epoch double precision;
  v_slot bigint;
  v_elapsed double precision;
  v_token text;
  v_manual_code text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;

  SELECT id, name, subject, teacher_id INTO v_class
  FROM public.classes
  WHERE id = p_class_id AND teacher_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Class not found or permission denied.';
  END IF;

  IF p_duration_minutes < 1 OR p_duration_minutes > 180 THEN
    RAISE EXCEPTION 'Duration must be between 1 and 180 minutes.';
  END IF;

  UPDATE public.attendance_sessions
  SET is_active = false
  WHERE class_id = p_class_id
    AND teacher_id = v_user_id
    AND is_active = true;

  v_expires := v_now + make_interval(mins => p_duration_minutes);

  INSERT INTO public.attendance_sessions (
    class_id, teacher_id, session_code, starts_at, expires_at, is_active, require_ble, ble_uuid
  )
  VALUES (
    p_class_id,
    v_user_id,
    CASE WHEN trim(COALESCE(p_session_code, '')) ~ '^[0-9]{6}$' THEN trim(p_session_code) ELSE '000000' END,
    v_now,
    v_expires,
    true,
    COALESCE(p_require_ble, true),
    gen_random_uuid()
  )
  RETURNING * INTO v_session;

  SELECT secret INTO v_secret
  FROM public.session_secrets
  WHERE session_id = v_session.id;

  v_epoch := extract(epoch from v_now);
  v_slot := floor(v_epoch / 10.0)::bigint;
  v_elapsed := v_epoch - (v_slot * 10.0);
  v_token := public._compute_slot_token(v_secret, v_slot);
  v_manual_code := public._compute_slot_manual_code(v_secret, v_slot);

  RETURN jsonb_build_object(
    'id', v_session.id,
    'class_id', v_session.class_id,
    'teacher_id', v_session.teacher_id,
    'session_code', v_manual_code,
    'starts_at', v_session.starts_at,
    'expires_at', v_session.expires_at,
    'is_active', v_session.is_active,
    'created_at', v_session.created_at,
    'require_ble', v_session.require_ble,
    'ble_uuid', v_session.ble_uuid,
    'class_name', v_class.name,
    'subject', v_class.subject,
    'server_now', v_now,
    'token', v_token,
    'manual_code', v_manual_code,
    'slot', v_slot,
    'seconds_remaining', GREATEST(1, CEIL(10.0 - v_elapsed)::int),
    'ms_remaining', GREATEST(100, FLOOR((10.0 - v_elapsed) * 1000.0)::int)
  );
END;
$$;

-- 5. RPC get_current_qr_token(p_session_id uuid)
CREATE OR REPLACE FUNCTION public.get_current_qr_token(p_session_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_session record;
  v_secret text;
  v_now timestamptz := now();
  v_epoch double precision;
  v_slot bigint;
  v_elapsed double precision;
  v_token text;
  v_manual_code text;
  v_ble_digest text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;

  SELECT * INTO v_session
  FROM public.attendance_sessions
  WHERE id = p_session_id AND teacher_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session not found or permission denied.';
  END IF;

  IF NOT v_session.is_active OR v_now > v_session.expires_at THEN
    RAISE EXCEPTION 'expired: This attendance session has ended or expired.';
  END IF;

  SELECT secret INTO v_secret
  FROM public.session_secrets
  WHERE session_id = p_session_id;

  IF v_secret IS NULL THEN
    INSERT INTO public.session_secrets (session_id, secret)
    VALUES (p_session_id, encode(extensions.gen_random_bytes(32), 'hex'))
    ON CONFLICT (session_id) DO NOTHING
    RETURNING secret INTO v_secret;

    IF v_secret IS NULL THEN
      SELECT secret INTO v_secret
      FROM public.session_secrets
      WHERE session_id = p_session_id;
    END IF;
  END IF;

  v_epoch := extract(epoch from v_now);
  v_slot := floor(v_epoch / 10.0)::bigint;
  v_elapsed := v_epoch - (v_slot * 10.0);
  v_token := public._compute_slot_token(v_secret, v_slot);
  v_manual_code := public._compute_slot_manual_code(v_secret, v_slot);
  v_ble_digest := public._compute_ble_digest(v_session.ble_uuid, v_slot);

  RETURN jsonb_build_object(
    'session_id', v_session.id,
    'slot', v_slot,
    'token', v_token,
    'manual_code', v_manual_code,
    'seconds_remaining', GREATEST(1, CEIL(10.0 - v_elapsed)::int),
    'ms_remaining', GREATEST(100, FLOOR((10.0 - v_elapsed) * 1000.0)::int),
    'ble_uuid', v_session.ble_uuid,
    'ble_digest', v_ble_digest,
    'require_ble', v_session.require_ble,
    'server_now', v_now
  );
END;
$$;

-- 6. UPDATE mark_attendance(p_session_id uuid, p_token text, p_ble_proof text)
DROP FUNCTION IF EXISTS public.mark_attendance(text);

CREATE OR REPLACE FUNCTION public.mark_attendance(
  p_session_id uuid,
  p_token text,
  p_ble_proof text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_role text;
  v_session record;
  v_class record;
  v_secret text;
  v_enrolled boolean;
  v_existing_id uuid;
  v_now timestamptz := now();
  v_slot bigint;
  v_clean_token text := lower(trim(COALESCE(p_token, '')));
  v_token_valid boolean := false;
  v_proof_parts text[];
  v_proof_uuid text;
  v_proof_slot bigint;
  v_proof_digest text;
  v_status text;
  v_record_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = v_user_id;
  IF v_role IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Only students can mark attendance.';
  END IF;

  IF p_session_id IS NULL THEN
    RAISE EXCEPTION 'invalid_token: Invalid attendance session.';
  END IF;

  SELECT * INTO v_session
  FROM public.attendance_sessions
  WHERE id = p_session_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'invalid_token: Attendance session not found.';
  END IF;

  IF NOT v_session.is_active OR v_now > v_session.expires_at THEN
    RAISE EXCEPTION 'expired: This attendance session has ended or expired.';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.enrollments e
    WHERE e.class_id = v_session.class_id AND e.student_id = v_user_id
  ) INTO v_enrolled;

  IF NOT v_enrolled THEN
    RAISE EXCEPTION 'not_enrolled: You are not enrolled in this class.';
  END IF;

  SELECT id INTO v_existing_id
  FROM public.attendance_records ar
  WHERE ar.session_id = v_session.id AND ar.student_id = v_user_id;

  IF FOUND THEN
    RAISE EXCEPTION 'already_marked: Attendance already marked for this session.';
  END IF;

  SELECT secret INTO v_secret
  FROM public.session_secrets
  WHERE session_id = v_session.id;

  IF v_secret IS NULL THEN
    RAISE EXCEPTION 'invalid_token: Session security key unavailable.';
  END IF;

  v_slot := floor(extract(epoch from v_now) / 10.0)::bigint;

  v_token_valid :=
    v_clean_token = public._compute_slot_token(v_secret, v_slot)
    OR v_clean_token = public._compute_slot_token(v_secret, v_slot - 1)
    OR v_clean_token = public._compute_slot_manual_code(v_secret, v_slot)
    OR v_clean_token = public._compute_slot_manual_code(v_secret, v_slot - 1);

  IF NOT v_token_valid THEN
    RAISE EXCEPTION 'invalid_token: Token expired or invalid. Please scan again.';
  END IF;

  IF v_session.require_ble THEN
    IF p_ble_proof IS NULL OR trim(p_ble_proof) = '' THEN
      RAISE EXCEPTION 'ble_required: Bluetooth proximity verification is required. Move closer to your teacher and try again.';
    END IF;

    v_proof_parts := string_to_array(trim(p_ble_proof), ':');
    IF array_length(v_proof_parts, 1) < 3 THEN
      RAISE EXCEPTION 'ble_required: Invalid Bluetooth proximity proof.';
    END IF;

    v_proof_uuid := lower(trim(v_proof_parts[1]));
    IF v_proof_uuid <> lower(v_session.ble_uuid::text) THEN
      RAISE EXCEPTION 'ble_required: Detected Bluetooth device does not match this session.';
    END IF;

    IF v_proof_parts[2] !~ '^[0-9]+$' THEN
      RAISE EXCEPTION 'ble_required: Invalid Bluetooth proximity slot.';
    END IF;
    v_proof_slot := v_proof_parts[2]::bigint;

    IF v_proof_slot NOT IN (v_slot, v_slot - 1) THEN
      RAISE EXCEPTION 'ble_required: Bluetooth proximity check expired. Please move closer and retry.';
    END IF;

    v_proof_digest := lower(trim(v_proof_parts[3]));
    IF v_proof_digest <> public._compute_ble_digest(v_session.ble_uuid, v_proof_slot) THEN
      RAISE EXCEPTION 'ble_required: Bluetooth proximity verification failed.';
    END IF;
  END IF;

  IF v_now > (v_session.starts_at + interval '10 minutes') THEN
    v_status := 'late';
  ELSE
    v_status := 'present';
  END IF;

  INSERT INTO public.attendance_records (session_id, class_id, student_id, status, marked_at)
  VALUES (v_session.id, v_session.class_id, v_user_id, v_status, v_now)
  RETURNING id INTO v_record_id;

  SELECT name, subject INTO v_class FROM public.classes WHERE id = v_session.class_id;

  RETURN jsonb_build_object(
    'record_id', v_record_id,
    'session_id', v_session.id,
    'class_id', v_session.class_id,
    'class_name', COALESCE(v_class.name, ''),
    'subject', COALESCE(v_class.subject, ''),
    'status', v_status,
    'marked_at', v_now
  );
END;
$$;
