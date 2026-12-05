-- Step 1: Drop old device-key / biometric challenge tables
DROP TRIGGER IF EXISTS trg_guard_user_device_key_update ON public.user_device_keys;
DROP TABLE IF EXISTS public.user_device_keys CASCADE;
DROP TABLE IF EXISTS public.auth_challenges CASCADE;
DROP FUNCTION IF EXISTS public.guard_user_device_key_update() CASCADE;

-- Step 2: Face Authentication (pgvector + face_embeddings + face_login_attempts)
CREATE EXTENSION IF NOT EXISTS vector;

CREATE TABLE IF NOT EXISTS public.face_embeddings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  embedding vector(128) NOT NULL,
  pose text NOT NULL CHECK (pose IN ('front', 'left', 'right')),
  model_version text NOT NULL DEFAULT 'mobilefacenet_v1_112_128',
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_face_embeddings_user_id
  ON public.face_embeddings(user_id);

-- Strictly zero client policies: embeddings may NEVER be downloaded or modified by clients.
ALTER TABLE public.face_embeddings ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS public.face_login_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  ip text,
  success boolean NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_face_login_attempts_user_time
  ON public.face_login_attempts(user_id, created_at DESC);

ALTER TABLE public.face_login_attempts ENABLE ROW LEVEL SECURITY;

-- Server-only pgvector cosine similarity helper (invoked by face-login Edge Function using service_role).
CREATE OR REPLACE FUNCTION public.match_face_embedding(
  p_user_id uuid,
  p_query vector(128)
)
RETURNS double precision
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  SELECT COALESCE(MAX(1.0 - (fe.embedding <=> p_query)), -1.0)::double precision
  FROM public.face_embeddings fe
  WHERE fe.user_id = p_user_id;
$$;

REVOKE ALL ON FUNCTION public.match_face_embedding(uuid, vector(128))
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.match_face_embedding(uuid, vector(128))
  TO service_role;

-- Safe boolean check so authenticated users can see if face login is enabled in Profile
-- without ever exposing embedding vectors.
CREATE OR REPLACE FUNCTION public.has_face_enrolled()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.face_embeddings
    WHERE user_id = auth.uid()
  );
$$;
