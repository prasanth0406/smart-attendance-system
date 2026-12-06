-- Migration: Class Schedule, Auto-Finalized Absentee Data, Timezone-Aware Attendance Math & RPCs
-- Do not modify previous migrations.

-- 1. Extend classes with schedule & grading rules
ALTER TABLE public.classes
  ADD COLUMN IF NOT EXISTS days_of_week integer[],
  ADD COLUMN IF NOT EXISTS start_time time,
  ADD COLUMN IF NOT EXISTS end_time time,
  ADD COLUMN IF NOT EXISTS timezone text NOT NULL DEFAULT 'Asia/Kolkata',
  ADD COLUMN IF NOT EXISTS attendance_max_marks numeric(6,2),
  ADD COLUMN IF NOT EXISTS late_counts_as numeric(3,2) NOT NULL DEFAULT 1.00;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'classes_days_of_week_chk'
  ) THEN
    ALTER TABLE public.classes
      ADD CONSTRAINT classes_days_of_week_chk
      CHECK (days_of_week IS NULL OR days_of_week <@ ARRAY[1,2,3,4,5,6,7]::integer[]);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'classes_time_order_chk'
  ) THEN
    ALTER TABLE public.classes
      ADD CONSTRAINT classes_time_order_chk
      CHECK (start_time IS NULL OR end_time IS NULL OR end_time > start_time);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'classes_max_marks_chk'
  ) THEN
    ALTER TABLE public.classes
      ADD CONSTRAINT classes_max_marks_chk
      CHECK (attendance_max_marks IS NULL OR attendance_max_marks > 0);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'classes_late_counts_as_chk'
  ) THEN
    ALTER TABLE public.classes
      ADD CONSTRAINT classes_late_counts_as_chk
      CHECK (late_counts_as >= 0 AND late_counts_as <= 1);
  END IF;
END $$;

-- 2. Track session finalization timestamp
ALTER TABLE public.attendance_sessions
  ADD COLUMN IF NOT EXISTS finalized_at timestamptz;

-- 3. Ensure Realtime broadcasts changes on classes and enrollments (for student reminder resync)
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'classes'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.classes;
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'enrollments'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.enrollments;
    END IF;
  END IF;
END $$;

-- 4. Internal finalization helper (system / lazy-finalization only; not callable by clients)
CREATE OR REPLACE FUNCTION public._finalize_single_session(p_session_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_session public.attendance_sessions%ROWTYPE;
  v_inserted integer := 0;
BEGIN
  SELECT * INTO v_session
  FROM public.attendance_sessions
  WHERE id = p_session_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session not found';
  END IF;

  UPDATE public.attendance_sessions
  SET
    is_active = false,
    finalized_at = COALESCE(finalized_at, now()),
    expires_at = LEAST(expires_at, now())
  WHERE id = p_session_id;

  INSERT INTO public.attendance_records (session_id, class_id, student_id, status, marked_at)
  SELECT
    v_session.id,
    v_session.class_id,
    e.student_id,
    'absent',
    COALESCE(v_session.expires_at, now())
  FROM public.enrollments e
  WHERE e.class_id = v_session.class_id
    AND NOT EXISTS (
      SELECT 1
      FROM public.attendance_records ar
      WHERE ar.session_id = v_session.id
        AND ar.student_id = e.student_id
    )
  ON CONFLICT (session_id, student_id) DO NOTHING;

  GET DIAGNOSTICS v_inserted = ROW_COUNT;
  RETURN v_inserted;
END;
$$;

REVOKE ALL ON FUNCTION public._finalize_single_session(uuid) FROM PUBLIC, anon, authenticated;

-- 5. Internal batch finalizer for expired or closed sessions
CREATE OR REPLACE FUNCTION public._finalize_expired_sessions(p_class_id uuid DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
  v_total integer := 0;
BEGIN
  FOR v_id IN
    SELECT s.id
    FROM public.attendance_sessions s
    WHERE s.finalized_at IS NULL
      AND (s.expires_at <= now() OR s.is_active = false)
      AND (p_class_id IS NULL OR s.class_id = p_class_id)
  LOOP
    v_total := v_total + public._finalize_single_session(v_id);
  END LOOP;

  RETURN v_total;
END;
$$;

REVOKE ALL ON FUNCTION public._finalize_expired_sessions(uuid) FROM PUBLIC, anon, authenticated;

-- 6. Public RPC: finalize_session(p_session_id) (owning teacher or system)
CREATE OR REPLACE FUNCTION public.finalize_session(p_session_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_teacher_id uuid;
BEGIN
  SELECT teacher_id INTO v_teacher_id
  FROM public.attendance_sessions
  WHERE id = p_session_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session not found';
  END IF;

  IF auth.uid() IS NOT NULL AND auth.uid() <> v_teacher_id THEN
    RAISE EXCEPTION 'unauthorized: only the owning teacher can finalize this session';
  END IF;

  RETURN public._finalize_single_session(p_session_id);
END;
$$;

GRANT EXECUTE ON FUNCTION public.finalize_session(uuid) TO authenticated, service_role;

-- Backwards-compatible wrapper for existing end_attendance_session callers
CREATE OR REPLACE FUNCTION public.end_attendance_session(p_session_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_absent integer := 0;
BEGIN
  v_absent := public.finalize_session(p_session_id);
  RETURN jsonb_build_object(
    'session_id', p_session_id,
    'absent_inserted', v_absent
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.end_attendance_session(uuid) TO authenticated, service_role;

-- 7. Schedule pg_cron auto-finalization every minute if extension is permitted
DO $$
BEGIN
  CREATE EXTENSION IF NOT EXISTS pg_cron;
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'finalize-expired-attendance-sessions') THEN
      PERFORM cron.unschedule('finalize-expired-attendance-sessions');
    END IF;
    PERFORM cron.schedule(
      'finalize-expired-attendance-sessions',
      '* * * * *',
      'SELECT public._finalize_expired_sessions(NULL);'
    );
  END IF;
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE 'pg_cron unavailable or restricted (%); lazy finalization will handle expired sessions.', SQLERRM;
END $$;

-- 8. Teacher RPC: get_class_attendance_sheet(p_class_id)
CREATE OR REPLACE FUNCTION public.get_class_attendance_sheet(p_class_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_class public.classes%ROWTYPE;
  v_teacher_name text;
  v_tz text;
  v_sessions jsonb;
  v_students jsonb;
BEGIN
  SELECT * INTO v_class
  FROM public.classes
  WHERE id = p_class_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Class not found';
  END IF;

  IF auth.uid() IS NOT NULL AND auth.uid() <> v_class.teacher_id THEN
    RAISE EXCEPTION 'unauthorized: only the class teacher can access this attendance sheet';
  END IF;

  PERFORM public._finalize_expired_sessions(p_class_id);

  v_tz := COALESCE(NULLIF(v_class.timezone, ''), 'Asia/Kolkata');

  SELECT full_name INTO v_teacher_name
  FROM public.profiles
  WHERE id = v_class.teacher_id;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', s.id,
        'starts_at', s.starts_at,
        'expires_at', s.expires_at,
        'is_active', s.is_active,
        'finalized_at', s.finalized_at,
        'local_date', to_char(s.starts_at AT TIME ZONE v_tz, 'YYYY-MM-DD'),
        'present_count', COALESCE(sc.present_count, 0),
        'late_count', COALESCE(sc.late_count, 0),
        'absent_count', COALESCE(sc.absent_count, 0)
      )
      ORDER BY s.starts_at ASC
    ),
    '[]'::jsonb
  ) INTO v_sessions
  FROM public.attendance_sessions s
  LEFT JOIN LATERAL (
    SELECT
      COUNT(*) FILTER (WHERE ar.status = 'present') AS present_count,
      COUNT(*) FILTER (WHERE ar.status = 'late') AS late_count,
      COUNT(*) FILTER (WHERE ar.status = 'absent') AS absent_count
    FROM public.attendance_records ar
    JOIN public.enrollments e
      ON e.class_id = s.class_id
     AND e.student_id = ar.student_id
    WHERE ar.session_id = s.id
      AND s.starts_at >= e.joined_at
  ) sc ON true
  WHERE s.class_id = p_class_id;

  WITH enrolled AS (
    SELECT
      e.student_id,
      e.joined_at,
      p.full_name AS student_name,
      p.email AS student_email,
      p.roll_number
    FROM public.enrollments e
    JOIN public.profiles p ON p.id = e.student_id
    WHERE e.class_id = p_class_id
  ),
  per_student_calc AS (
    SELECT
      en.student_id,
      en.student_name,
      en.student_email,
      en.roll_number,
      en.joined_at,
      COUNT(s.id) FILTER (
        WHERE s.id IS NOT NULL
          AND s.starts_at >= en.joined_at
          AND (s.finalized_at IS NOT NULL OR NOT s.is_active OR ar.id IS NOT NULL)
      ) AS total_sessions,
      COUNT(*) FILTER (
        WHERE s.starts_at >= en.joined_at
          AND ar.status = 'present'
      ) AS present_count,
      COUNT(*) FILTER (
        WHERE s.starts_at >= en.joined_at
          AND ar.status = 'late'
      ) AS late_count,
      COUNT(*) FILTER (
        WHERE s.starts_at >= en.joined_at
          AND ar.status = 'absent'
      ) AS absent_count,
      COALESCE(
        jsonb_object_agg(s.id::text, ar.status)
          FILTER (WHERE s.id IS NOT NULL AND ar.status IS NOT NULL AND s.starts_at >= en.joined_at),
        '{}'::jsonb
      ) AS session_statuses
    FROM enrolled en
    LEFT JOIN public.attendance_sessions s
      ON s.class_id = p_class_id
    LEFT JOIN public.attendance_records ar
      ON ar.session_id = s.id
     AND ar.student_id = en.student_id
    GROUP BY en.student_id, en.student_name, en.student_email, en.roll_number, en.joined_at
  ),
  with_math AS (
    SELECT
      *,
      CASE
        WHEN total_sessions > 0 THEN
          ROUND(((present_count + late_count * v_class.late_counts_as)::numeric / total_sessions::numeric) * 100.0, 2)
        ELSE 0.00
      END AS percentage
    FROM per_student_calc
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'student_id', m.student_id,
        'roll_number', m.roll_number,
        'name', m.student_name,
        'email', m.student_email,
        'joined_at', m.joined_at,
        'present_count', m.present_count,
        'late_count', m.late_count,
        'absent_count', m.absent_count,
        'total_sessions', m.total_sessions,
        'percentage', m.percentage,
        'marks', CASE
          WHEN v_class.attendance_max_marks IS NOT NULL THEN
            ROUND((m.percentage / 100.0) * v_class.attendance_max_marks, 2)
          ELSE NULL
        END,
        'session_statuses', m.session_statuses
      )
      ORDER BY m.roll_number ASC NULLS LAST, m.student_name ASC
    ),
    '[]'::jsonb
  ) INTO v_students
  FROM with_math m;

  RETURN jsonb_build_object(
    'class', jsonb_build_object(
      'id', v_class.id,
      'name', v_class.name,
      'subject', v_class.subject,
      'class_code', v_class.class_code,
      'teacher_id', v_class.teacher_id,
      'teacher_name', COALESCE(v_teacher_name, ''),
      'days_of_week', COALESCE(to_jsonb(v_class.days_of_week), '[]'::jsonb),
      'start_time', to_char(v_class.start_time, 'HH24:MI:SS'),
      'end_time', to_char(v_class.end_time, 'HH24:MI:SS'),
      'timezone', v_tz,
      'attendance_max_marks', v_class.attendance_max_marks,
      'late_counts_as', v_class.late_counts_as
    ),
    'sessions', v_sessions,
    'students', v_students
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_class_attendance_sheet(uuid) TO authenticated, service_role;

-- 9. Student RPC: get_my_class_attendance(p_class_id)
CREATE OR REPLACE FUNCTION public.get_my_class_attendance(p_class_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_student_id uuid := auth.uid();
  v_class public.classes%ROWTYPE;
  v_enrollment public.enrollments%ROWTYPE;
  v_teacher_name text;
  v_tz text;
  v_present integer := 0;
  v_late integer := 0;
  v_absent integer := 0;
  v_total integer := 0;
  v_percentage numeric(6,2) := 0.00;
  v_marks numeric(8,2) := NULL;
  v_sessions jsonb;
BEGIN
  IF v_student_id IS NULL THEN
    RAISE EXCEPTION 'unauthorized: authentication required';
  END IF;

  SELECT * INTO v_class
  FROM public.classes
  WHERE id = p_class_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Class not found';
  END IF;

  SELECT * INTO v_enrollment
  FROM public.enrollments
  WHERE class_id = p_class_id
    AND student_id = v_student_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'unauthorized: you are not enrolled in this class';
  END IF;

  PERFORM public._finalize_expired_sessions(p_class_id);

  v_tz := COALESCE(NULLIF(v_class.timezone, ''), 'Asia/Kolkata');

  SELECT full_name INTO v_teacher_name
  FROM public.profiles
  WHERE id = v_class.teacher_id;

  SELECT
    COUNT(s.id) FILTER (
      WHERE s.starts_at >= v_enrollment.joined_at
        AND (s.finalized_at IS NOT NULL OR NOT s.is_active OR ar.id IS NOT NULL)
    ),
    COUNT(*) FILTER (WHERE s.starts_at >= v_enrollment.joined_at AND ar.status = 'present'),
    COUNT(*) FILTER (WHERE s.starts_at >= v_enrollment.joined_at AND ar.status = 'late'),
    COUNT(*) FILTER (WHERE s.starts_at >= v_enrollment.joined_at AND ar.status = 'absent')
  INTO v_total, v_present, v_late, v_absent
  FROM public.attendance_sessions s
  LEFT JOIN public.attendance_records ar
    ON ar.session_id = s.id
   AND ar.student_id = v_student_id
  WHERE s.class_id = p_class_id;

  IF v_total > 0 THEN
    v_percentage := ROUND(((v_present + v_late * v_class.late_counts_as)::numeric / v_total::numeric) * 100.0, 2);
  ELSE
    v_percentage := 0.00;
  END IF;

  IF v_class.attendance_max_marks IS NOT NULL THEN
    v_marks := ROUND((v_percentage / 100.0) * v_class.attendance_max_marks, 2);
  END IF;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'session_id', s.id,
        'starts_at', s.starts_at,
        'expires_at', s.expires_at,
        'local_date', to_char(s.starts_at AT TIME ZONE v_tz, 'YYYY-MM-DD'),
        'is_active', s.is_active,
        'finalized_at', s.finalized_at,
        'status', ar.status,
        'marked_at', ar.marked_at
      )
      ORDER BY s.starts_at DESC
    ),
    '[]'::jsonb
  ) INTO v_sessions
  FROM public.attendance_sessions s
  LEFT JOIN public.attendance_records ar
    ON ar.session_id = s.id
   AND ar.student_id = v_student_id
  WHERE s.class_id = p_class_id
    AND s.starts_at >= v_enrollment.joined_at
    AND (s.finalized_at IS NOT NULL OR NOT s.is_active OR ar.id IS NOT NULL);

  RETURN jsonb_build_object(
    'class', jsonb_build_object(
      'id', v_class.id,
      'name', v_class.name,
      'subject', v_class.subject,
      'class_code', v_class.class_code,
      'teacher_id', v_class.teacher_id,
      'teacher_name', COALESCE(v_teacher_name, ''),
      'days_of_week', COALESCE(to_jsonb(v_class.days_of_week), '[]'::jsonb),
      'start_time', to_char(v_class.start_time, 'HH24:MI:SS'),
      'end_time', to_char(v_class.end_time, 'HH24:MI:SS'),
      'timezone', v_tz,
      'attendance_max_marks', v_class.attendance_max_marks,
      'late_counts_as', v_class.late_counts_as
    ),
    'joined_at', v_enrollment.joined_at,
    'present_count', v_present,
    'late_count', v_late,
    'absent_count', v_absent,
    'total_sessions', v_total,
    'percentage', v_percentage,
    'marks', v_marks,
    'attendance_max_marks', v_class.attendance_max_marks,
    'late_counts_as', v_class.late_counts_as,
    'sessions', v_sessions
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_my_class_attendance(uuid) TO authenticated, service_role;

-- 10. Student RPC: get_my_classes_attendance() (bulk summary for Home & My Classes)
CREATE OR REPLACE FUNCTION public.get_my_classes_attendance()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_student_id uuid := auth.uid();
  v_class_id uuid;
  v_result jsonb;
BEGIN
  IF v_student_id IS NULL THEN
    RAISE EXCEPTION 'unauthorized: authentication required';
  END IF;

  FOR v_class_id IN
    SELECT class_id FROM public.enrollments WHERE student_id = v_student_id
  LOOP
    PERFORM public._finalize_expired_sessions(v_class_id);
  END LOOP;

  WITH per_class AS (
    SELECT
      c.id,
      c.teacher_id,
      c.name,
      c.subject,
      c.class_code,
      c.created_at,
      c.days_of_week,
      c.start_time,
      c.end_time,
      COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata') AS tz,
      c.attendance_max_marks,
      c.late_counts_as,
      COALESCE(tp.full_name, '') AS teacher_name,
      e.joined_at,
      COUNT(s.id) FILTER (
        WHERE s.id IS NOT NULL
          AND s.starts_at >= e.joined_at
          AND (s.finalized_at IS NOT NULL OR NOT s.is_active OR ar.id IS NOT NULL)
      ) AS total_sessions,
      COUNT(*) FILTER (WHERE s.starts_at >= e.joined_at AND ar.status = 'present') AS present_count,
      COUNT(*) FILTER (WHERE s.starts_at >= e.joined_at AND ar.status = 'late') AS late_count,
      COUNT(*) FILTER (WHERE s.starts_at >= e.joined_at AND ar.status = 'absent') AS absent_count
    FROM public.enrollments e
    JOIN public.classes c ON c.id = e.class_id
    LEFT JOIN public.profiles tp ON tp.id = c.teacher_id
    LEFT JOIN public.attendance_sessions s ON s.class_id = c.id
    LEFT JOIN public.attendance_records ar
      ON ar.session_id = s.id
     AND ar.student_id = v_student_id
    WHERE e.student_id = v_student_id
    GROUP BY
      c.id, c.teacher_id, c.name, c.subject, c.class_code, c.created_at,
      c.days_of_week, c.start_time, c.end_time, c.timezone,
      c.attendance_max_marks, c.late_counts_as, tp.full_name, e.joined_at
  ),
  with_math AS (
    SELECT
      *,
      CASE
        WHEN total_sessions > 0 THEN
          ROUND(((present_count + late_count * late_counts_as)::numeric / total_sessions::numeric) * 100.0, 2)
        ELSE 0.00
      END AS percentage
    FROM per_class
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', m.id,
        'teacher_id', m.teacher_id,
        'teacher_name', m.teacher_name,
        'name', m.name,
        'subject', m.subject,
        'class_code', m.class_code,
        'created_at', m.created_at,
        'days_of_week', COALESCE(to_jsonb(m.days_of_week), '[]'::jsonb),
        'start_time', to_char(m.start_time, 'HH24:MI:SS'),
        'end_time', to_char(m.end_time, 'HH24:MI:SS'),
        'timezone', m.tz,
        'attendance_max_marks', m.attendance_max_marks,
        'late_counts_as', m.late_counts_as,
        'joined_at', m.joined_at,
        'present_count', m.present_count,
        'late_count', m.late_count,
        'absent_count', m.absent_count,
        'total_sessions', m.total_sessions,
        'percentage', m.percentage,
        'marks', CASE
          WHEN m.attendance_max_marks IS NOT NULL THEN
            ROUND((m.percentage / 100.0) * m.attendance_max_marks, 2)
          ELSE NULL
        END
      )
      ORDER BY m.joined_at DESC
    ),
    '[]'::jsonb
  ) INTO v_result
  FROM with_math m;

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_my_classes_attendance() TO authenticated, service_role;

-- 11. Teacher RPC: get_teacher_dashboard(p_date)
CREATE OR REPLACE FUNCTION public.get_teacher_dashboard(p_date date DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_teacher_id uuid := auth.uid();
  v_class_id uuid;
  v_target_date date := COALESCE(p_date, (now() AT TIME ZONE 'Asia/Kolkata')::date);
  v_dow integer := EXTRACT(ISODOW FROM v_target_date)::integer;
  v_total_classes integer := 0;
  v_total_students integer := 0;
  v_today_sessions integer := 0;
  v_today_present integer := 0;
  v_today_late integer := 0;
  v_today_absent integer := 0;
  v_today_scheduled jsonb;
  v_class_cards jsonb;
  v_active_sessions jsonb;
  v_recent_sessions jsonb;
  v_daily_trend jsonb;
BEGIN
  IF v_teacher_id IS NULL THEN
    RAISE EXCEPTION 'unauthorized: authentication required';
  END IF;

  -- Lazy finalization for this teacher's expired sessions
  FOR v_class_id IN
    SELECT id FROM public.classes WHERE teacher_id = v_teacher_id
  LOOP
    PERFORM public._finalize_expired_sessions(v_class_id);
  END LOOP;

  SELECT COUNT(*) INTO v_total_classes
  FROM public.classes
  WHERE teacher_id = v_teacher_id;

  SELECT COUNT(DISTINCT e.student_id) INTO v_total_students
  FROM public.enrollments e
  JOIN public.classes c ON c.id = e.class_id
  WHERE c.teacher_id = v_teacher_id;

  SELECT
    COUNT(DISTINCT s.id),
    COUNT(ar.id) FILTER (WHERE ar.status = 'present'),
    COUNT(ar.id) FILTER (WHERE ar.status = 'late'),
    COUNT(ar.id) FILTER (WHERE ar.status = 'absent')
  INTO v_today_sessions, v_today_present, v_today_late, v_today_absent
  FROM public.attendance_sessions s
  JOIN public.classes c ON c.id = s.class_id
  LEFT JOIN public.enrollments e ON e.class_id = c.id AND s.starts_at >= e.joined_at
  LEFT JOIN public.attendance_records ar ON ar.session_id = s.id AND ar.student_id = e.student_id
  WHERE c.teacher_id = v_teacher_id
    AND (s.starts_at AT TIME ZONE COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata'))::date = v_target_date;

  -- Scheduled classes for v_target_date
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', tc.id,
        'name', tc.name,
        'subject', tc.subject,
        'class_code', tc.class_code,
        'start_time', to_char(tc.start_time, 'HH24:MI:SS'),
        'end_time', to_char(tc.end_time, 'HH24:MI:SS'),
        'timezone', tc.tz,
        'enrolled_count', tc.enrolled_count,
        'active_session_id', tc.active_session_id,
        'status', tc.schedule_status
      )
      ORDER BY tc.start_time ASC NULLS LAST, tc.name ASC
    ),
    '[]'::jsonb
  ) INTO v_today_scheduled
  FROM (
    SELECT
      c.id,
      c.name,
      c.subject,
      c.class_code,
      c.start_time,
      c.end_time,
      COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata') AS tz,
      (SELECT COUNT(*) FROM public.enrollments e WHERE e.class_id = c.id) AS enrolled_count,
      (
        SELECT s.id
        FROM public.attendance_sessions s
        WHERE s.class_id = c.id AND s.is_active = true AND s.expires_at > now()
        ORDER BY s.starts_at DESC
        LIMIT 1
      ) AS active_session_id,
      CASE
        WHEN EXISTS (
          SELECT 1 FROM public.attendance_sessions s
          WHERE s.class_id = c.id AND s.is_active = true AND s.expires_at > now()
        ) THEN 'live'
        WHEN v_target_date < (now() AT TIME ZONE COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata'))::date THEN 'done'
        WHEN v_target_date > (now() AT TIME ZONE COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata'))::date THEN 'upcoming'
        WHEN c.start_time IS NOT NULL AND c.end_time IS NOT NULL THEN
          CASE
            WHEN now() < ((v_target_date::timestamp + c.start_time) AT TIME ZONE COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata')) THEN 'upcoming'
            WHEN now() <= ((v_target_date::timestamp + c.end_time) AT TIME ZONE COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata')) THEN 'live'
            ELSE 'done'
          END
        ELSE 'upcoming'
      END AS schedule_status
    FROM public.classes c
    WHERE c.teacher_id = v_teacher_id
      AND c.days_of_week IS NOT NULL
      AND v_dow = ANY(c.days_of_week)
  ) tc;

  -- Per-class cards with overall %, last session P/A/L, and low attendance (<75%) count
  WITH student_per_class AS (
    SELECT
      c.id AS class_id,
      c.late_counts_as,
      e.student_id,
      COUNT(s.id) FILTER (
        WHERE s.id IS NOT NULL
          AND s.starts_at >= e.joined_at
          AND (s.finalized_at IS NOT NULL OR NOT s.is_active OR ar.id IS NOT NULL)
      ) AS total_sessions,
      COUNT(*) FILTER (WHERE s.starts_at >= e.joined_at AND ar.status = 'present') AS present_count,
      COUNT(*) FILTER (WHERE s.starts_at >= e.joined_at AND ar.status = 'late') AS late_count
    FROM public.classes c
    JOIN public.enrollments e ON e.class_id = c.id
    LEFT JOIN public.attendance_sessions s ON s.class_id = c.id
    LEFT JOIN public.attendance_records ar ON ar.session_id = s.id AND ar.student_id = e.student_id
    WHERE c.teacher_id = v_teacher_id
    GROUP BY c.id, c.late_counts_as, e.student_id
  ),
  class_agg AS (
    SELECT
      class_id,
      COUNT(*) AS enrolled_count,
      SUM(total_sessions) AS total_student_sessions,
      SUM(present_count) AS sum_present,
      SUM(late_count) AS sum_late,
      MAX(late_counts_as) AS late_counts_as,
      COUNT(*) FILTER (
        WHERE total_sessions > 0
          AND ROUND(((present_count + late_count * late_counts_as)::numeric / total_sessions::numeric) * 100.0, 2) < 75.0
      ) AS low_attendance_count
    FROM student_per_class
    GROUP BY class_id
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', c.id,
        'teacher_id', c.teacher_id,
        'name', c.name,
        'subject', c.subject,
        'class_code', c.class_code,
        'created_at', c.created_at,
        'days_of_week', COALESCE(to_jsonb(c.days_of_week), '[]'::jsonb),
        'start_time', to_char(c.start_time, 'HH24:MI:SS'),
        'end_time', to_char(c.end_time, 'HH24:MI:SS'),
        'timezone', COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata'),
        'attendance_max_marks', c.attendance_max_marks,
        'late_counts_as', c.late_counts_as,
        'enrolled_count', COALESCE(ca.enrolled_count, 0),
        'low_attendance_count', COALESCE(ca.low_attendance_count, 0),
        'attendance_percentage', CASE
          WHEN COALESCE(ca.total_student_sessions, 0) > 0 THEN
            ROUND(((ca.sum_present + ca.sum_late * c.late_counts_as)::numeric / ca.total_student_sessions::numeric) * 100.0, 2)
          ELSE NULL
        END,
        'last_session', (
          SELECT jsonb_build_object(
            'id', ls.id,
            'starts_at', ls.starts_at,
            'is_active', ls.is_active,
            'present_count', COUNT(*) FILTER (WHERE ar.status = 'present'),
            'late_count', COUNT(*) FILTER (WHERE ar.status = 'late'),
            'absent_count', COUNT(*) FILTER (WHERE ar.status = 'absent')
          )
          FROM public.attendance_sessions ls
          LEFT JOIN public.enrollments e2 ON e2.class_id = ls.class_id AND ls.starts_at >= e2.joined_at
          LEFT JOIN public.attendance_records ar ON ar.session_id = ls.id AND ar.student_id = e2.student_id
          WHERE ls.class_id = c.id
          GROUP BY ls.id, ls.starts_at, ls.is_active
          ORDER BY ls.starts_at DESC
          LIMIT 1
        )
      )
      ORDER BY c.created_at DESC
    ),
    '[]'::jsonb
  ) INTO v_class_cards
  FROM public.classes c
  LEFT JOIN class_agg ca ON ca.class_id = c.id
  WHERE c.teacher_id = v_teacher_id;

  -- Active sessions
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', s.id,
        'class_id', s.class_id,
        'teacher_id', s.teacher_id,
        'session_code', s.session_code,
        'starts_at', s.starts_at,
        'expires_at', s.expires_at,
        'is_active', s.is_active,
        'created_at', s.created_at,
        'require_ble', s.require_ble,
        'ble_uuid', s.ble_uuid,
        'class_name', c.name,
        'subject', c.subject
      )
      ORDER BY s.starts_at DESC
    ),
    '[]'::jsonb
  ) INTO v_active_sessions
  FROM public.attendance_sessions s
  JOIN public.classes c ON c.id = s.class_id
  WHERE s.teacher_id = v_teacher_id
    AND s.is_active = true
    AND s.expires_at > now();

  -- Recent sessions
  SELECT COALESCE(
    jsonb_agg(rs.obj ORDER BY rs.starts_at DESC),
    '[]'::jsonb
  ) INTO v_recent_sessions
  FROM (
    SELECT
      s.starts_at,
      jsonb_build_object(
        'session_id', s.id,
        'class_id', s.class_id,
        'class_name', c.name,
        'subject', c.subject,
        'starts_at', s.starts_at,
        'expires_at', s.expires_at,
        'is_active', s.is_active,
        'finalized_at', s.finalized_at,
        'present_count', COUNT(*) FILTER (WHERE ar.status = 'present'),
        'late_count', COUNT(*) FILTER (WHERE ar.status = 'late'),
        'absent_count', COUNT(*) FILTER (WHERE ar.status = 'absent')
      ) AS obj
    FROM public.attendance_sessions s
    JOIN public.classes c ON c.id = s.class_id
    LEFT JOIN public.enrollments e ON e.class_id = s.class_id AND s.starts_at >= e.joined_at
    LEFT JOIN public.attendance_records ar ON ar.session_id = s.id AND ar.student_id = e.student_id
    WHERE s.teacher_id = v_teacher_id
    GROUP BY s.id, s.class_id, c.name, c.subject, s.starts_at, s.expires_at, s.is_active, s.finalized_at
    ORDER BY s.starts_at DESC
    LIMIT 10
  ) rs;

  -- Last 30 days daily attendance trend (Asia/Kolkata by default / class timezone)
  WITH days AS (
    SELECT gs::date AS d
    FROM generate_series(v_target_date - 29, v_target_date, interval '1 day') gs
  ),
  daily_counts AS (
    SELECT
      (s.starts_at AT TIME ZONE COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata'))::date AS local_date,
      c.late_counts_as,
      COUNT(s.id) FILTER (WHERE ar.status IN ('present', 'late', 'absent')) AS total_records,
      COUNT(*) FILTER (WHERE ar.status = 'present') AS present_count,
      COUNT(*) FILTER (WHERE ar.status = 'late') AS late_count,
      COUNT(*) FILTER (WHERE ar.status = 'absent') AS absent_count
    FROM public.attendance_sessions s
    JOIN public.classes c ON c.id = s.class_id
    JOIN public.enrollments e ON e.class_id = c.id AND s.starts_at >= e.joined_at
    JOIN public.attendance_records ar ON ar.session_id = s.id AND ar.student_id = e.student_id
    WHERE c.teacher_id = v_teacher_id
      AND (s.starts_at AT TIME ZONE COALESCE(NULLIF(c.timezone, ''), 'Asia/Kolkata'))::date
          BETWEEN (v_target_date - 29) AND v_target_date
    GROUP BY 1, c.late_counts_as
  ),
  daily_agg AS (
    SELECT
      local_date,
      SUM(total_records) AS total_records,
      SUM(present_count) AS present_count,
      SUM(late_count) AS late_count,
      SUM(absent_count) AS absent_count,
      SUM(present_count + late_count * late_counts_as) AS weighted_present
    FROM daily_counts
    GROUP BY local_date
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'date', to_char(days.d, 'YYYY-MM-DD'),
        'present_count', COALESCE(da.present_count, 0),
        'late_count', COALESCE(da.late_count, 0),
        'absent_count', COALESCE(da.absent_count, 0),
        'total_records', COALESCE(da.total_records, 0),
        'attendance_percentage', CASE
          WHEN COALESCE(da.total_records, 0) > 0 THEN
            ROUND((da.weighted_present / da.total_records::numeric) * 100.0, 2)
          ELSE NULL
        END
      )
      ORDER BY days.d ASC
    ),
    '[]'::jsonb
  ) INTO v_daily_trend
  FROM days
  LEFT JOIN daily_agg da ON da.local_date = days.d;

  RETURN jsonb_build_object(
    'date', to_char(v_target_date, 'YYYY-MM-DD'),
    'timezone', 'Asia/Kolkata',
    'total_classes', v_total_classes,
    'total_students', v_total_students,
    'today_sessions_count', v_today_sessions,
    'today_present', v_today_present,
    'today_late', v_today_late,
    'today_absent', v_today_absent,
    'today_scheduled_classes', v_today_scheduled,
    'class_cards', v_class_cards,
    'active_sessions', v_active_sessions,
    'recent_sessions', v_recent_sessions,
    'daily_trend', v_daily_trend
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_teacher_dashboard(date) TO authenticated, service_role;
