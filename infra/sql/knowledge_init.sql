-- =============================================================================
-- Step C-2.5: Personal RAG Knowledge Base Schema (OCI Osaka coolify-db)
-- Target Engine: PostgreSQL 15 (postgres:15-alpine, no pgvector extension)
-- Strategy: Dedicated DB `knowledge` + dedicated role `knowledge_app` +
--           JSONB embedding vectors + hybrid cosine/keyword ranking in n8n.
--           Automatically included in existing nightly `pg_dumpall` restic backup.
-- =============================================================================
--
-- [One-time Bootstrap as `coolify` superuser — NEVER hardcode real password in Git]
--
--   sudo docker exec -i coolify-db psql -U coolify -d postgres <<'SQL'
--   DO $$
--   BEGIN
--     IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'knowledge_app') THEN
--       CREATE ROLE knowledge_app LOGIN PASSWORD '<STRONG_RANDOM_PASSWORD>';
--     END IF;
--   END $$;
--   SQL
--   sudo docker exec -i coolify-db psql -U coolify -d postgres -c \
--     "CREATE DATABASE knowledge OWNER knowledge_app ENCODING 'UTF8';"
--
-- [Apply This Idempotent Schema File into the `knowledge` Database]
--
--   sudo docker exec -i coolify-db psql -U coolify -d knowledge < infra/sql/knowledge_init.sql
--
-- =============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS knowledge_docs (
  id BIGSERIAL PRIMARY KEY,
  doc_key TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL,
  category TEXT NOT NULL DEFAULT 'general',
  tags JSONB NOT NULL DEFAULT '[]'::jsonb,
  source TEXT NOT NULL DEFAULT 'mcp',
  content_hash TEXT NOT NULL,
  chunk_count INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS knowledge_chunks (
  id BIGSERIAL PRIMARY KEY,
  doc_id BIGINT NOT NULL REFERENCES knowledge_docs(id) ON DELETE CASCADE,
  doc_key TEXT NOT NULL,
  chunk_index INTEGER NOT NULL,
  content TEXT NOT NULL,
  char_count INTEGER NOT NULL,
  embedding JSONB,
  embedding_provider TEXT,
  embedding_model TEXT,
  embedding_dim INTEGER NOT NULL DEFAULT 0,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CONSTRAINT uq_knowledge_chunks_doc_idx UNIQUE (doc_id, chunk_index)
);

CREATE INDEX IF NOT EXISTS idx_knowledge_docs_category
  ON knowledge_docs (category);

CREATE INDEX IF NOT EXISTS idx_knowledge_docs_updated_at
  ON knowledge_docs (updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_knowledge_docs_tags_gin
  ON knowledge_docs USING GIN (tags);

CREATE INDEX IF NOT EXISTS idx_knowledge_chunks_doc_key
  ON knowledge_chunks (doc_key);

CREATE INDEX IF NOT EXISTS idx_knowledge_chunks_doc_id_idx
  ON knowledge_chunks (doc_id, chunk_index);

CREATE INDEX IF NOT EXISTS idx_knowledge_chunks_model_dim
  ON knowledge_chunks (embedding_model, embedding_dim);

-- Ensure least-privilege ownership/grants for `knowledge_app` when role exists
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'knowledge_app') THEN
    EXECUTE 'ALTER TABLE knowledge_docs OWNER TO knowledge_app';
    EXECUTE 'ALTER TABLE knowledge_chunks OWNER TO knowledge_app';
    EXECUTE 'GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO knowledge_app';
    EXECUTE 'GRANT SELECT, INSERT, UPDATE, DELETE ON knowledge_docs, knowledge_chunks TO knowledge_app';
  END IF;
END $$;

COMMIT;
