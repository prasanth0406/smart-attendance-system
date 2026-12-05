-- Change 2: Remove any existing face embeddings belonging to teacher accounts
DELETE FROM public.face_embeddings fe
USING public.profiles p
WHERE fe.user_id = p.id
  AND p.role = 'teacher';

-- Change 3: Rename face_login_attempts -> face_verify_attempts (preserving RLS = no client access)
ALTER TABLE IF EXISTS public.face_login_attempts
  RENAME TO face_verify_attempts;

ALTER INDEX IF EXISTS idx_face_login_attempts_user_time
  RENAME TO idx_face_verify_attempts_user_time;

-- New short-lived verification table (5 minute TTL, single-use, zero client policies)
CREATE TABLE IF NOT EXISTS public.face_verifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  verified_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '5 minutes'),
  used boolean NOT NULL DEFAULT false
);

CREATE INDEX IF NOT EXISTS idx_face_verifications_lookup
  ON public.face_verifications(user_id, used, expires_at DESC);

ALTER TABLE public.face_verifications ENABLE ROW LEVEL SECURITY;

-- Update has_face_enrolled() so only student accounts ever report face enrollment
CREATE OR REPLACE FUNCTION public.has_face_enrolled()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.face_embeddings fe
    JOIN public.profiles p ON p.id = fe.user_id
    WHERE fe.user_id = auth.uid()
      AND p.role = 'student'
  );
$$;

-- Update mark_attendance RPC (exact same signature + existing checks, plus student face_verifications check)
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
  v_verification_id uuid;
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

  -- Require a valid, unused, unexpired face verification row for this student
  SELECT fv.id INTO v_verification_id
  FROM public.face_verifications fv
  WHERE fv.user_id = v_user_id
    AND fv.used = false
    AND fv.expires_at > v_now
  ORDER BY fv.verified_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'face_required: Face verification is required or expired. Please verify your face before marking attendance.';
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

  -- Consume this face verification row only after all attendance checks succeed
  UPDATE public.face_verifications
  SET used = true
  WHERE id = v_verification_id;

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
