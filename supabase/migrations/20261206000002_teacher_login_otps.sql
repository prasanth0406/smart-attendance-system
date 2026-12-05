-- Teacher-only Login OTP challenges & password attempt lockout tracking
CREATE TABLE IF NOT EXISTS public.login_otps (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  otp_hash text NOT NULL,
  salt text NOT NULL,
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '5 minutes'),
  attempts int NOT NULL DEFAULT 0,
  used boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_login_otps_user_created
  ON public.login_otps(user_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_login_otps_active
  ON public.login_otps(user_id, used, expires_at DESC);

-- Strictly zero client policies: OTP hashes/salts are never readable or writable by clients
ALTER TABLE public.login_otps ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS public.login_password_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email_hash text NOT NULL,
  success boolean NOT NULL,
  ip text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_login_password_attempts_lookup
  ON public.login_password_attempts(email_hash, created_at DESC);

ALTER TABLE public.login_password_attempts ENABLE ROW LEVEL SECURITY;
