-- Smart Attendance System - Initial Schema, Triggers, RLS Policies, and RPCs

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 0. CLEANUP LEGACY TRIGGERS / TABLES IF PRESENT
DROP TRIGGER IF EXISTS assign_role_from_college_email ON auth.users;
DROP TRIGGER IF EXISTS sync_profile_from_auth_user ON auth.users;
DROP FUNCTION IF EXISTS public.assign_role_from_college_email() CASCADE;
DROP FUNCTION IF EXISTS public.sync_profile_from_auth_user() CASCADE;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'profiles' AND column_name = 'user_id'
  ) THEN
    CREATE SCHEMA IF NOT EXISTS legacy_20261023;
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'attendance_records') THEN
      ALTER TABLE public.attendance_records SET SCHEMA legacy_20261023;
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'attendance_sessions') THEN
      ALTER TABLE public.attendance_sessions SET SCHEMA legacy_20261023;
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'profiles') THEN
      ALTER TABLE public.profiles SET SCHEMA legacy_20261023;
    END IF;
  END IF;
END;
$$;

-- 1. TABLES
CREATE TABLE IF NOT EXISTS public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text NOT NULL,
  email text NOT NULL,
  role text NOT NULL CHECK (role IN ('teacher', 'student')),
  roll_number text,
  employee_id text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_profiles_role ON public.profiles(role);
CREATE INDEX IF NOT EXISTS idx_profiles_email ON public.profiles(email);

CREATE TABLE IF NOT EXISTS public.classes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  teacher_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  name text NOT NULL,
  subject text NOT NULL,
  class_code text NOT NULL UNIQUE CHECK (char_length(class_code) = 6),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_classes_teacher_id ON public.classes(teacher_id);
CREATE INDEX IF NOT EXISTS idx_classes_class_code ON public.classes(class_code);

CREATE TABLE IF NOT EXISTS public.enrollments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  class_id uuid NOT NULL REFERENCES public.classes(id) ON DELETE CASCADE,
  student_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  joined_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (class_id, student_id)
);

CREATE INDEX IF NOT EXISTS idx_enrollments_class_id ON public.enrollments(class_id);
CREATE INDEX IF NOT EXISTS idx_enrollments_student_id ON public.enrollments(student_id);

CREATE TABLE IF NOT EXISTS public.attendance_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  class_id uuid NOT NULL REFERENCES public.classes(id) ON DELETE CASCADE,
  teacher_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  session_code text NOT NULL CHECK (session_code ~ '^[0-9]{6}$'),
  starts_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_attendance_sessions_class_id ON public.attendance_sessions(class_id);
CREATE INDEX IF NOT EXISTS idx_attendance_sessions_teacher_id ON public.attendance_sessions(teacher_id);
CREATE INDEX IF NOT EXISTS idx_attendance_sessions_code_active ON public.attendance_sessions(session_code, is_active);

CREATE TABLE IF NOT EXISTS public.attendance_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id uuid NOT NULL REFERENCES public.attendance_sessions(id) ON DELETE CASCADE,
  class_id uuid NOT NULL REFERENCES public.classes(id) ON DELETE CASCADE,
  student_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  status text NOT NULL CHECK (status IN ('present', 'absent', 'late')),
  marked_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (session_id, student_id)
);

CREATE INDEX IF NOT EXISTS idx_attendance_records_session_id ON public.attendance_records(session_id);
CREATE INDEX IF NOT EXISTS idx_attendance_records_class_id ON public.attendance_records(class_id);
CREATE INDEX IF NOT EXISTS idx_attendance_records_student_id ON public.attendance_records(student_id);

-- 2. AUTH TRIGGER & PROFILE GUARD
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text;
  v_full_name text;
  v_roll_number text;
  v_employee_id text;
BEGIN
  v_role := COALESCE(NEW.raw_user_meta_data->>'role', 'student');
  IF v_role NOT IN ('teacher', 'student') THEN
    v_role := 'student';
  END IF;

  v_full_name := COALESCE(
    NULLIF(trim(NEW.raw_user_meta_data->>'full_name'), ''),
    split_part(COALESCE(NEW.email, 'User'), '@', 1)
  );
  v_roll_number := NULLIF(trim(NEW.raw_user_meta_data->>'roll_number'), '');
  v_employee_id := NULLIF(trim(NEW.raw_user_meta_data->>'employee_id'), '');

  INSERT INTO public.profiles (id, full_name, email, role, roll_number, employee_id)
  VALUES (NEW.id, v_full_name, COALESCE(NEW.email, ''), v_role, v_roll_number, v_employee_id)
  ON CONFLICT (id) DO UPDATE SET
    full_name = EXCLUDED.full_name,
    email = EXCLUDED.email,
    role = EXCLUDED.role,
    roll_number = COALESCE(EXCLUDED.roll_number, public.profiles.roll_number),
    employee_id = COALESCE(EXCLUDED.employee_id, public.profiles.employee_id);

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

CREATE OR REPLACE FUNCTION public.prevent_profile_role_change()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NEW.role IS DISTINCT FROM OLD.role THEN
    RAISE EXCEPTION 'Profile role cannot be changed.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_profile_role_change ON public.profiles;
CREATE TRIGGER trg_prevent_profile_role_change
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.prevent_profile_role_change();

-- 3. RLS HELPER FUNCTIONS (SECURITY DEFINER to avoid recursive RLS)
CREATE OR REPLACE FUNCTION public.current_user_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT role FROM public.profiles WHERE id = auth.uid();
$$;

CREATE OR REPLACE FUNCTION public.is_teacher_of_class(p_class_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.classes c
    WHERE c.id = p_class_id AND c.teacher_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.is_enrolled_in_class(p_class_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.enrollments e
    WHERE e.class_id = p_class_id AND e.student_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.is_teacher_of_student(p_student_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.enrollments e
    JOIN public.classes c ON c.id = e.class_id
    WHERE e.student_id = p_student_id
      AND c.teacher_id = auth.uid()
  );
$$;

-- 4. ENABLE ROW LEVEL SECURITY & POLICIES
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.classes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.enrollments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_records ENABLE ROW LEVEL SECURITY;

-- Profiles policies
DROP POLICY IF EXISTS "profiles_select_own_or_teacher" ON public.profiles;
CREATE POLICY "profiles_select_own_or_teacher"
  ON public.profiles FOR SELECT
  TO authenticated
  USING (
    id = auth.uid() OR public.is_teacher_of_student(id)
  );

DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;
CREATE POLICY "profiles_update_own"
  ON public.profiles FOR UPDATE
  TO authenticated
  USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

-- Classes policies
DROP POLICY IF EXISTS "classes_select_teacher_or_enrolled" ON public.classes;
CREATE POLICY "classes_select_teacher_or_enrolled"
  ON public.classes FOR SELECT
  TO authenticated
  USING (
    teacher_id = auth.uid() OR public.is_enrolled_in_class(id)
  );

DROP POLICY IF EXISTS "classes_insert_teacher" ON public.classes;
CREATE POLICY "classes_insert_teacher"
  ON public.classes FOR INSERT
  TO authenticated
  WITH CHECK (
    teacher_id = auth.uid() AND public.current_user_role() = 'teacher'
  );

DROP POLICY IF EXISTS "classes_update_teacher" ON public.classes;
CREATE POLICY "classes_update_teacher"
  ON public.classes FOR UPDATE
  TO authenticated
  USING (teacher_id = auth.uid())
  WITH CHECK (teacher_id = auth.uid());

DROP POLICY IF EXISTS "classes_delete_teacher" ON public.classes;
CREATE POLICY "classes_delete_teacher"
  ON public.classes FOR DELETE
  TO authenticated
  USING (teacher_id = auth.uid());

-- Enrollments policies
DROP POLICY IF EXISTS "enrollments_select_own_or_teacher" ON public.enrollments;
CREATE POLICY "enrollments_select_own_or_teacher"
  ON public.enrollments FOR SELECT
  TO authenticated
  USING (
    student_id = auth.uid() OR public.is_teacher_of_class(class_id)
  );

DROP POLICY IF EXISTS "enrollments_insert_student" ON public.enrollments;
CREATE POLICY "enrollments_insert_student"
  ON public.enrollments FOR INSERT
  TO authenticated
  WITH CHECK (
    student_id = auth.uid() AND public.current_user_role() = 'student'
  );

DROP POLICY IF EXISTS "enrollments_delete_own_or_teacher" ON public.enrollments;
CREATE POLICY "enrollments_delete_own_or_teacher"
  ON public.enrollments FOR DELETE
  TO authenticated
  USING (
    student_id = auth.uid() OR public.is_teacher_of_class(class_id)
  );

-- Attendance sessions policies
DROP POLICY IF EXISTS "sessions_select_teacher_or_enrolled_active" ON public.attendance_sessions;
CREATE POLICY "sessions_select_teacher_or_enrolled_active"
  ON public.attendance_sessions FOR SELECT
  TO authenticated
  USING (
    teacher_id = auth.uid()
    OR (
      is_active = true
      AND expires_at > now()
      AND public.is_enrolled_in_class(class_id)
    )
  );

DROP POLICY IF EXISTS "sessions_insert_teacher" ON public.attendance_sessions;
CREATE POLICY "sessions_insert_teacher"
  ON public.attendance_sessions FOR INSERT
  TO authenticated
  WITH CHECK (
    teacher_id = auth.uid() AND public.is_teacher_of_class(class_id)
  );

DROP POLICY IF EXISTS "sessions_update_teacher" ON public.attendance_sessions;
CREATE POLICY "sessions_update_teacher"
  ON public.attendance_sessions FOR UPDATE
  TO authenticated
  USING (teacher_id = auth.uid() AND public.is_teacher_of_class(class_id))
  WITH CHECK (teacher_id = auth.uid() AND public.is_teacher_of_class(class_id));

DROP POLICY IF EXISTS "sessions_delete_teacher" ON public.attendance_sessions;
CREATE POLICY "sessions_delete_teacher"
  ON public.attendance_sessions FOR DELETE
  TO authenticated
  USING (teacher_id = auth.uid() AND public.is_teacher_of_class(class_id));

-- Attendance records policies
DROP POLICY IF EXISTS "records_select_own_or_teacher" ON public.attendance_records;
CREATE POLICY "records_select_own_or_teacher"
  ON public.attendance_records FOR SELECT
  TO authenticated
  USING (
    student_id = auth.uid() OR public.is_teacher_of_class(class_id)
  );

DROP POLICY IF EXISTS "records_insert_student_or_teacher" ON public.attendance_records;
CREATE POLICY "records_insert_student_or_teacher"
  ON public.attendance_records FOR INSERT
  TO authenticated
  WITH CHECK (
    public.is_teacher_of_class(class_id)
    OR (
      student_id = auth.uid()
      AND public.is_enrolled_in_class(class_id)
      AND EXISTS (
        SELECT 1 FROM public.attendance_sessions s
        WHERE s.id = session_id
          AND s.class_id = attendance_records.class_id
          AND s.is_active = true
          AND s.expires_at > now()
      )
    )
  );

DROP POLICY IF EXISTS "records_update_teacher" ON public.attendance_records;
CREATE POLICY "records_update_teacher"
  ON public.attendance_records FOR UPDATE
  TO authenticated
  USING (public.is_teacher_of_class(class_id))
  WITH CHECK (public.is_teacher_of_class(class_id));

DROP POLICY IF EXISTS "records_delete_teacher" ON public.attendance_records;
CREATE POLICY "records_delete_teacher"
  ON public.attendance_records FOR DELETE
  TO authenticated
  USING (public.is_teacher_of_class(class_id));

-- 5. RPC FUNCTIONS
CREATE OR REPLACE FUNCTION public.lookup_class_by_code(p_class_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_code text := upper(trim(COALESCE(p_class_code, '')));
  v_class record;
  v_enrolled boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;

  IF char_length(v_code) <> 6 THEN
    RAISE EXCEPTION 'Class code must be 6 characters.';
  END IF;

  SELECT c.id, c.name, c.subject, c.class_code, p.full_name AS teacher_name
  INTO v_class
  FROM public.classes c
  JOIN public.profiles p ON p.id = c.teacher_id
  WHERE upper(c.class_code) = v_code
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No class found with code "%".', v_code;
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.enrollments e
    WHERE e.class_id = v_class.id AND e.student_id = v_user_id
  ) INTO v_enrolled;

  RETURN jsonb_build_object(
    'id', v_class.id,
    'name', v_class.name,
    'subject', v_class.subject,
    'class_code', v_class.class_code,
    'teacher_name', v_class.teacher_name,
    'already_enrolled', v_enrolled
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_attendance(session_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_role text;
  v_code text := trim(COALESCE(mark_attendance.session_code, ''));
  v_session record;
  v_class record;
  v_enrolled boolean;
  v_existing_id uuid;
  v_status text;
  v_now timestamptz := now();
  v_record_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = v_user_id;
  IF v_role IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Only students can mark attendance.';
  END IF;

  IF v_code !~ '^[0-9]{6}$' THEN
    RAISE EXCEPTION 'Please enter a valid 6-digit session code.';
  END IF;

  -- Prefer an active session matching the code; fall back to latest matching session for clear error reporting
  SELECT *
  INTO v_session
  FROM public.attendance_sessions s
  WHERE s.session_code = v_code
  ORDER BY s.is_active DESC, s.created_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid session code. Please check and try again.';
  END IF;

  IF NOT v_session.is_active THEN
    RAISE EXCEPTION 'This attendance session has already ended.';
  END IF;

  IF v_now > v_session.expires_at THEN
    RAISE EXCEPTION 'This attendance session has expired.';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.enrollments e
    WHERE e.class_id = v_session.class_id AND e.student_id = v_user_id
  ) INTO v_enrolled;

  IF NOT v_enrolled THEN
    RAISE EXCEPTION 'You are not enrolled in this class.';
  END IF;

  SELECT id INTO v_existing_id
  FROM public.attendance_records ar
  WHERE ar.session_id = v_session.id AND ar.student_id = v_user_id;

  IF FOUND THEN
    RAISE EXCEPTION 'Attendance already marked for this session.';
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

CREATE OR REPLACE FUNCTION public.end_attendance_session(p_session_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_session record;
  v_absent_count integer := 0;
  v_now timestamptz := now();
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

  UPDATE public.attendance_sessions
  SET is_active = false,
      expires_at = LEAST(expires_at, v_now)
  WHERE id = p_session_id;

  INSERT INTO public.attendance_records (session_id, class_id, student_id, status, marked_at)
  SELECT p_session_id, v_session.class_id, e.student_id, 'absent', v_now
  FROM public.enrollments e
  WHERE e.class_id = v_session.class_id
    AND NOT EXISTS (
      SELECT 1 FROM public.attendance_records ar
      WHERE ar.session_id = p_session_id AND ar.student_id = e.student_id
    )
  ON CONFLICT (session_id, student_id) DO NOTHING;

  GET DIAGNOSTICS v_absent_count = ROW_COUNT;

  RETURN jsonb_build_object(
    'session_id', p_session_id,
    'is_active', false,
    'marked_absent', v_absent_count
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.teacher_upsert_attendance(
  p_session_id uuid,
  p_student_id uuid,
  p_status text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_session record;
  v_record_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;

  IF p_status NOT IN ('present', 'absent', 'late') THEN
    RAISE EXCEPTION 'Invalid attendance status.';
  END IF;

  SELECT * INTO v_session
  FROM public.attendance_sessions
  WHERE id = p_session_id AND teacher_id = v_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session not found or permission denied.';
  END IF;

  INSERT INTO public.attendance_records (session_id, class_id, student_id, status, marked_at)
  VALUES (p_session_id, v_session.class_id, p_student_id, p_status, now())
  ON CONFLICT (session_id, student_id) DO UPDATE
    SET status = EXCLUDED.status,
        marked_at = now()
  RETURNING id INTO v_record_id;

  RETURN jsonb_build_object(
    'record_id', v_record_id,
    'session_id', p_session_id,
    'student_id', p_student_id,
    'status', p_status
  );
END;
$$;

-- 6. REALTIME PUBLICATION
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'attendance_records'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.attendance_records;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'attendance_sessions'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.attendance_sessions;
  END IF;
END;
$$;
