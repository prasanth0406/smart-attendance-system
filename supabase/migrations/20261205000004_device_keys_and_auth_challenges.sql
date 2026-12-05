-- Biometric & Cryptographic Device Key Authentication Tables and RLS

-- Move legacy 2026-10 auth_challenges table out of public if present
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'auth_challenges'
      AND column_name = 'challenge_nonce'
  ) THEN
    CREATE SCHEMA IF NOT EXISTS legacy_20261023;
    ALTER TABLE public.auth_challenges SET SCHEMA legacy_20261023;
  END IF;
END;
$$;

-- 1. user_device_keys
CREATE TABLE IF NOT EXISTS public.user_device_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_id text NOT NULL,
  device_name text NOT NULL,
  public_key text NOT NULL,
  algorithm text NOT NULL DEFAULT 'ECDSA_P256_SHA256',
  created_at timestamptz NOT NULL DEFAULT now(),
  last_used_at timestamptz,
  revoked boolean NOT NULL DEFAULT false,
  UNIQUE (user_id, device_id)
);

CREATE INDEX IF NOT EXISTS idx_user_device_keys_user_id
  ON public.user_device_keys(user_id);
CREATE INDEX IF NOT EXISTS idx_user_device_keys_device_active
  ON public.user_device_keys(device_id, revoked);

-- Prevent authenticated users from modifying key material or un-revoking via direct PostgREST update
CREATE OR REPLACE FUNCTION public.guard_user_device_key_update()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF auth.uid() IS NOT NULL THEN
    IF NEW.user_id IS DISTINCT FROM OLD.user_id
       OR NEW.device_id IS DISTINCT FROM OLD.device_id
       OR NEW.public_key IS DISTINCT FROM OLD.public_key
       OR NEW.algorithm IS DISTINCT FROM OLD.algorithm THEN
      RAISE EXCEPTION 'Device key metadata cannot be modified directly.';
    END IF;
    IF NEW.revoked IS NOT TRUE THEN
      RAISE EXCEPTION 'Users may only revoke a trusted device key.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_user_device_key_update ON public.user_device_keys;
CREATE TRIGGER trg_guard_user_device_key_update
  BEFORE UPDATE ON public.user_device_keys
  FOR EACH ROW EXECUTE FUNCTION public.guard_user_device_key_update();

ALTER TABLE public.user_device_keys ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "user_device_keys_select_own" ON public.user_device_keys;
CREATE POLICY "user_device_keys_select_own"
  ON public.user_device_keys FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

DROP POLICY IF EXISTS "user_device_keys_revoke_own" ON public.user_device_keys;
CREATE POLICY "user_device_keys_revoke_own"
  ON public.user_device_keys FOR UPDATE
  TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid() AND revoked = true);

-- 2. auth_challenges (zero direct client access; Edge Functions use service_role)
CREATE TABLE IF NOT EXISTS public.auth_challenges (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_id text NOT NULL,
  nonce text NOT NULL,
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '60 seconds'),
  used boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_auth_challenges_lookup
  ON public.auth_challenges(device_id, nonce, used, expires_at);

ALTER TABLE public.auth_challenges ENABLE ROW LEVEL SECURITY;
