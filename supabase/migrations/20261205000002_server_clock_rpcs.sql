-- Server-clock RPCs so session start/expiry and countdowns are immune to device clock skew.

CREATE OR REPLACE FUNCTION public.get_server_time()
RETURNS timestamptz
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT now();
$$;

CREATE OR REPLACE FUNCTION public.start_attendance_session(
  p_class_id uuid,
  p_session_code text,
  p_duration_minutes integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_class record;
  v_now timestamptz := now();
  v_expires timestamptz;
  v_session record;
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

  IF trim(COALESCE(p_session_code, '')) !~ '^[0-9]{6}$' THEN
    RAISE EXCEPTION 'Session code must be 6 digits.';
  END IF;

  UPDATE public.attendance_sessions
  SET is_active = false
  WHERE class_id = p_class_id
    AND teacher_id = v_user_id
    AND is_active = true;

  v_expires := v_now + make_interval(mins => p_duration_minutes);

  INSERT INTO public.attendance_sessions (
    class_id, teacher_id, session_code, starts_at, expires_at, is_active
  )
  VALUES (
    p_class_id, v_user_id, trim(p_session_code), v_now, v_expires, true
  )
  RETURNING * INTO v_session;

  RETURN jsonb_build_object(
    'id', v_session.id,
    'class_id', v_session.class_id,
    'teacher_id', v_session.teacher_id,
    'session_code', v_session.session_code,
    'starts_at', v_session.starts_at,
    'expires_at', v_session.expires_at,
    'is_active', v_session.is_active,
    'created_at', v_session.created_at,
    'class_name', v_class.name,
    'subject', v_class.subject,
    'server_now', v_now
  );
END;
$$;
