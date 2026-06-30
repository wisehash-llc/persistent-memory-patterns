BEGIN;

-- ============================================================
-- reframes-lens.schema.sql — Postgres + PostgREST reference template
--
-- Pattern: Non-destructive knowledge correction via typed graph edges.
-- A `reframes` edge creates a corrective lens over an original node
-- without deleting or hiding it. The original stays visible with its
-- audit trail intact; read-time enrichment surfaces the lens alongside it.
--
-- Attribution: the reframes-lens pattern builds on Nate B. Jones's
-- Open Brain 1 (OB1) second-brain thesis. Alan Shurafa's contributions
-- informed the typed-reasoning-edge vocabulary the patterns here depend on.
-- See README.md for full context.
--
-- This is a copy-and-adapt template. Rename tables, columns, and roles to
-- match your stack. All DDL is idempotent — safe to apply more than once.
--
-- Prerequisites: Postgres 14+, pgcrypto or pg_crypto for gen_random_uuid().
-- PostgREST: optional — see Section 7 (RLS posture).
-- ============================================================

-- ============================================================
-- 1. NODES TABLE
--    One self-contained thought, fact, or claim per row.
--
--    `lifecycle` is a denormalized cache: 'live' (no inbound reframes)
--    or 'reframed' (at least one inbound reframes edge exists).
--    Authoritative derivation: node_lifecycle() function (Section 4).
--    Denormalizing enables fast lifecycle-filtered index scans and
--    straightforward RLS policy predicates. It is an optional
--    optimization — see the commented sync trigger in Section 3b.
--    To skip denormalization, drop the lifecycle column and rely solely
--    on node_lifecycle() and the nodes_with_lifecycle view.
--
--    `updated_at`: add a BEFORE UPDATE trigger to stamp this
--    automatically (e.g., SET updated_at = now()) if your application
--    layer does not handle it.
-- ============================================================

CREATE TABLE IF NOT EXISTS nodes (
  id         uuid         PRIMARY KEY DEFAULT gen_random_uuid(),
  content    text         NOT NULL,
  lifecycle  text         NOT NULL DEFAULT 'live'
               CHECK (lifecycle IN ('live', 'reframed')),
  created_at timestamptz  NOT NULL DEFAULT now(),
  updated_at timestamptz  NOT NULL DEFAULT now()
);

COMMENT ON TABLE  nodes IS
  'Self-contained knowledge nodes (thoughts, facts, claims). '
  'One self-contained statement per row.';

COMMENT ON COLUMN nodes.lifecycle IS
  'Denormalized lifecycle status: live | reframed. '
  'A node is reframed iff it has at least one inbound reframes edge. '
  'Authoritative source: node_lifecycle(id). '
  'Keep in sync via the Section 3b trigger, or drop this column and '
  'derive lifecycle exclusively from node_lifecycle() / nodes_with_lifecycle.';

-- ============================================================
-- 2. EDGES TABLE
--    Typed, weighted directed connections between nodes.
--
--    Six relation types:
--      supersedes  — A replaces B (B is no longer canonical)
--      references  — A cites B
--      relates_to  — A is thematically near B
--      depends_on  — A requires B to be true
--      implements  — A is a concrete instance of B
--      reframes    — A is a corrective lens for B (B stays visible;
--                    A annotates B without replacing or hiding it)
--
--    The relation CHECK constraint is applied idempotently via the DO
--    block below to support both fresh installs and upgrades where an
--    older constraint is already in place.
-- ============================================================

CREATE TABLE IF NOT EXISTS edges (
  id         uuid          PRIMARY KEY DEFAULT gen_random_uuid(),
  source_id  uuid          NOT NULL REFERENCES nodes(id),
  target_id  uuid          NOT NULL REFERENCES nodes(id),
  relation   text          NOT NULL,
  weight     numeric(3,2)  NOT NULL DEFAULT 1.0
               CHECK (weight BETWEEN 0.0 AND 1.0),
  created_at timestamptz   NOT NULL DEFAULT now()
);

COMMENT ON TABLE  edges IS
  'Typed, weighted directed edges between nodes. '
  'Six relation types — see CHECK constraint. '
  'reframes is the lineage-preserving correction primitive: A annotates B '
  'without deleting or hiding B.';

COMMENT ON COLUMN edges.weight IS
  'Confidence or strength, 0.0–1.0 (default 1.0). '
  'Useful for ordering multiple reframes lenses by confidence, not only recency.';

-- Idempotent relation constraint: add if missing, replace if outdated.
DO $$
DECLARE
  v_cname text;
  v_cdef  text;
BEGIN
  SELECT conname, pg_get_constraintdef(oid)
    INTO v_cname, v_cdef
  FROM   pg_constraint
  WHERE  conrelid = 'edges'::regclass
    AND  contype  = 'c'
    AND  conname  LIKE '%relation%'
  LIMIT 1;

  IF v_cname IS NULL THEN
    -- No relation constraint yet: add it.
    ALTER TABLE edges ADD CONSTRAINT edges_relation_check CHECK (
      relation IN (
        'supersedes', 'references', 'relates_to',
        'depends_on', 'implements', 'reframes'
      )
    );
  ELSIF v_cdef NOT LIKE '%reframes%' THEN
    -- Older constraint is missing reframes: replace it.
    EXECUTE format('ALTER TABLE edges DROP CONSTRAINT %I', v_cname);
    ALTER TABLE edges ADD CONSTRAINT edges_relation_check CHECK (
      relation IN (
        'supersedes', 'references', 'relates_to',
        'depends_on', 'implements', 'reframes'
      )
    );
    -- Else: all six types already present — leave constraint as-is.
  END IF;
END $$;

-- Idempotent unique constraint: one edge per (source_id, target_id, relation) triple.
--
-- This enforces the idempotency invariant for the reframes pattern: re-reframing
-- the same node must be a no-op — no duplicate edge may exist. Callers that want
-- a clean no-op on repeat insert should use ON CONFLICT (source_id, target_id,
-- relation) DO NOTHING.
--
-- Interaction with the BEFORE INSERT trigger (Section 3a): the canonicalization
-- trigger rewrites NEW.target_id to the canonical original BEFORE the row is
-- written. The unique check therefore runs against the final post-trigger values,
-- which is the correct enforcement point — duplicate detection happens on the
-- stored identity, not the caller-supplied identity.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE  conrelid = 'edges'::regclass
      AND  contype  = 'u'
      AND  conname  = 'edges_source_target_relation_uniq'
  ) THEN
    ALTER TABLE edges
      ADD CONSTRAINT edges_source_target_relation_uniq
      UNIQUE (source_id, target_id, relation);
  END IF;
END $$;

-- ============================================================
-- 3a. CANONICALIZATION TRIGGER — star-pattern enforcement
--     BEFORE INSERT on edges, reframes relation only.
--
-- Chains of reframes edges must not form. If a new reframes edge targets
-- a node that is itself a reframe-source, redirect the edge to the
-- canonical original: the node reachable by following outbound reframes
-- edges to the end of the chain (the node with no outbound reframes edge).
--
-- This enforces a star topology: one original node, zero or more
-- independent corrective nodes pointing directly at it — never a chain.
--
-- Cycle detection: defensively raise an exception if a cycle is found
-- in the existing edge data (possible via direct INSERT that bypasses
-- this trigger). The 1000-hop guard protects against pathological lineage.
--
-- Self-reframe: rejected before and after the canonicalization walk.
-- ============================================================

CREATE OR REPLACE FUNCTION edges_reframes_canonicalize()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
  v_current uuid;
  v_next    uuid;
  v_seen    uuid[];
  v_iter    int := 0;
BEGIN
  -- Pass all non-reframes edges through unchanged.
  IF NEW.relation <> 'reframes' THEN
    RETURN NEW;
  END IF;

  -- Reject self-reframe before the walk.
  IF NEW.source_id = NEW.target_id THEN
    RAISE EXCEPTION
      'reframes self-link: source_id equals target_id (%)', NEW.source_id;
  END IF;

  v_current := NEW.target_id;
  v_seen    := ARRAY[v_current];

  LOOP
    v_iter := v_iter + 1;
    IF v_iter > 1000 THEN
      RAISE EXCEPTION
        'reframes canonicalization exceeded 1000 hops from %; '
        'suspected cycle or unusually deep lineage', NEW.target_id;
    END IF;

    -- Follow the earliest outbound reframes edge from v_current.
    SELECT e.target_id INTO v_next
    FROM   edges e
    WHERE  e.source_id = v_current
      AND  e.relation  = 'reframes'
    ORDER  BY e.created_at ASC
    LIMIT  1;

    EXIT WHEN v_next IS NULL;  -- v_current has no outbound reframes: canonical original

    IF v_next = ANY(v_seen) THEN
      RAISE EXCEPTION
        'reframes cycle detected during canonicalization walk from %', NEW.target_id;
    END IF;

    v_seen    := array_append(v_seen, v_next);
    v_current := v_next;
  END LOOP;

  -- Redirect to canonical original if the original target was a chain node.
  IF v_current <> NEW.target_id THEN
    RAISE NOTICE
      'reframes target % redirected to canonical original % (star-pattern enforcement)',
      NEW.target_id, v_current;
    NEW.target_id := v_current;
  END IF;

  -- Post-redirect self-reframe guard.
  IF NEW.source_id = NEW.target_id THEN
    RAISE EXCEPTION
      'reframes self-link after canonicalization: source equals canonical target (%)',
      NEW.source_id;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_edges_reframes_canonicalize ON edges;
CREATE TRIGGER trg_edges_reframes_canonicalize
  BEFORE INSERT ON edges
  FOR EACH ROW EXECUTE FUNCTION edges_reframes_canonicalize();

COMMENT ON FUNCTION edges_reframes_canonicalize IS
  'BEFORE INSERT trigger for the edges table. '
  'For reframes edges: walks outbound reframes from NEW.target_id to the '
  'canonical original (star-pattern enforcement). Redirects NEW.target_id '
  'to the canonical node if the original target was a chain node. '
  'Rejects self-reframe and raises on detected cycles. '
  'No-op for all non-reframes relation types.';

-- ============================================================
-- 3b. LIFECYCLE SYNC TRIGGER (optional — enable if keeping lifecycle column)
--
-- After a `reframes` edge is inserted, flip the target node's lifecycle
-- to 'reframed'. This keeps the denormalized lifecycle column in sync
-- with the authoritative edge-derived state.
--
-- Uncomment this block if you are keeping the lifecycle column on nodes.
-- If you drop the lifecycle column, skip this trigger and derive lifecycle
-- exclusively from node_lifecycle() / nodes_with_lifecycle.
-- ============================================================

-- CREATE OR REPLACE FUNCTION edges_reframes_lifecycle_sync()
-- RETURNS TRIGGER LANGUAGE plpgsql AS $$
-- BEGIN
--   IF NEW.relation = 'reframes' THEN
--     UPDATE nodes
--        SET lifecycle  = 'reframed',
--            updated_at = now()
--     WHERE  id = NEW.target_id
--       AND  lifecycle <> 'reframed';  -- skip no-op updates
--   END IF;
--   RETURN NULL;
-- END;
-- $$;
--
-- DROP TRIGGER IF EXISTS trg_edges_reframes_lifecycle_sync ON edges;
-- CREATE TRIGGER trg_edges_reframes_lifecycle_sync
--   AFTER INSERT ON edges
--   FOR EACH ROW EXECUTE FUNCTION edges_reframes_lifecycle_sync();

-- ============================================================
-- 4. LIFECYCLE DERIVATION — authoritative read-time computation
--
-- node_lifecycle(uuid): scalar function. Returns 'live' or 'reframed'
-- derived fresh from the edge table. STABLE — safe to call inline in
-- SELECT queries.
--
-- nodes_with_lifecycle: convenience view that surfaces lifecycle as a
-- derived column. Use this for reads when you want authoritative status
-- regardless of whether the denormalized lifecycle column is in sync.
--
-- Invariant: a node is 'reframed' iff at least one inbound reframes edge
-- exists. Archiving a corrective node (removing it operationally) does NOT
-- change this: the original stays 'reframed' as long as any inbound
-- reframes edge exists in the table.
-- ============================================================

CREATE OR REPLACE FUNCTION node_lifecycle(p_node_id uuid)
RETURNS text LANGUAGE sql STABLE AS $$
  SELECT CASE
    WHEN EXISTS (
      SELECT 1 FROM edges
      WHERE  target_id = p_node_id
        AND  relation  = 'reframes'
    ) THEN 'reframed'
    ELSE 'live'
  END;
$$;

COMMENT ON FUNCTION node_lifecycle IS
  'Derives lifecycle (live | reframed) from inbound reframes edges. '
  'STABLE — safe to call inline in SELECT. '
  'Authoritative source; the nodes.lifecycle column is a denormalized '
  'cache that requires the Section 3b trigger to stay current.';

CREATE OR REPLACE VIEW nodes_with_lifecycle AS
SELECT
  n.id,
  n.content,
  node_lifecycle(n.id) AS lifecycle,
  n.created_at,
  n.updated_at
FROM nodes n;

COMMENT ON VIEW nodes_with_lifecycle IS
  'Nodes with lifecycle derived fresh from the edge table. '
  'Prefer this view for authoritative lifecycle reads over nodes.lifecycle.';

-- ============================================================
-- 5. REFRAMED-BY ENRICHMENT FUNCTION
--
-- reframed_by(p_node_id, p_max_results): returns a node's inbound
-- reframes lenses as a JSONB array of { id, content_snippet, created_at }
-- ordered newest-first, capped at p_max_results entries.
--
-- Row-cap placement: p_max_results caps the rows fed INTO jsonb_agg,
-- not the result set of the aggregation. The naive placement — LIMIT
-- after jsonb_agg — does not reduce aggregate input because aggregation
-- reduces N rows to exactly 1 row before an outer LIMIT can act on it.
-- The correct form applies LIMIT inside a subquery so the cap runs
-- before aggregation.
--
-- content_snippet: first 200 characters of the corrective node's content.
-- Adjust the left() argument to fit your display constraints.
--
-- Usage (single node):
--   SELECT n.*, reframed_by(n.id) AS lenses
--   FROM   nodes n
--   WHERE  n.id = $1;
--
-- Usage (batched result set — avoids N+1 reads):
--   SELECT n.*, rb.lenses
--   FROM   nodes n
--   CROSS  JOIN LATERAL (
--     SELECT reframed_by(n.id) AS lenses
--   ) rb
--   WHERE  n.lifecycle = 'reframed';
-- ============================================================

CREATE OR REPLACE FUNCTION reframed_by(p_node_id uuid, p_max_results int DEFAULT 10)
RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_agg(x ORDER BY x.created_at DESC), '[]'::jsonb)
  FROM (
    SELECT n.id,
           left(n.content, 200) AS content_snippet,
           e.created_at
    FROM   edges e
    JOIN   nodes n ON n.id = e.source_id
    WHERE  e.relation  = 'reframes'
      AND  e.target_id = p_node_id
    ORDER  BY e.created_at DESC
    LIMIT  p_max_results          -- cap applied to INPUT rows, before jsonb_agg
  ) x;
$$;

COMMENT ON FUNCTION reframed_by IS
  'Returns inbound reframes for a node as JSONB [{id, content_snippet, created_at}], '
  'newest-first. content_snippet is the first 200 chars of the corrective node''s content. '
  'p_max_results caps rows before aggregation (correct placement — not after).';

-- ============================================================
-- 6. INDEXES
-- ============================================================

-- Edge traversal: graph walks, reframed_by lookups, canonicalization trigger.
CREATE INDEX IF NOT EXISTS idx_edges_source_relation
  ON edges (source_id, relation);

CREATE INDEX IF NOT EXISTS idx_edges_target_relation
  ON edges (target_id, relation);

-- Lifecycle filtering on the nodes table (if keeping the lifecycle column).
CREATE INDEX IF NOT EXISTS idx_nodes_lifecycle
  ON nodes (lifecycle);
-- Alternative if you drop the lifecycle column and want indexed derivation:
--   CREATE INDEX IF NOT EXISTS idx_edges_reframes_target
--   ON edges (target_id) WHERE relation = 'reframes';
-- This partial index directly supports node_lifecycle() EXISTS checks.

-- ============================================================
-- 7. ROW LEVEL SECURITY (PostgREST copy-and-adapt reference)
--
-- Adapt this block to your authentication model. The default here is
-- conservative: RLS enabled on both tables, no policies defined.
-- With no policies, non-superuser roles (including authenticated and anon)
-- receive no rows — equivalent to deny-all. Add policies below that match
-- your data model before enabling for production traffic.
--
-- Common PostgREST roles:
--   service_role  — backend service; bypasses RLS (Supabase convention).
--   authenticated — JWT-authenticated user (sub claim available).
--   anon          — unauthenticated request; grant nothing unless public
--                   read access is intentional.
--
-- Reference: https://docs.postgrest.org/en/stable/references/auth.html
-- ============================================================

ALTER TABLE nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE edges ENABLE ROW LEVEL SECURITY;

-- Example policies — adapt to your auth model before uncommenting:
--
-- Allow authenticated users to read all nodes and edges:
-- CREATE POLICY nodes_select ON nodes
--   FOR SELECT TO authenticated USING (true);
--
-- CREATE POLICY edges_select ON edges
--   FOR SELECT TO authenticated USING (true);
--
-- Scope reads to a workspace (requires a workspace_id column on nodes/edges):
-- CREATE POLICY nodes_workspace ON nodes
--   FOR SELECT TO authenticated
--   USING (workspace_id = current_setting('app.workspace_id', true)::uuid);
--
-- Grant function and view access:
-- GRANT EXECUTE ON FUNCTION node_lifecycle(uuid) TO authenticated;
-- GRANT EXECUTE ON FUNCTION reframed_by(uuid, int) TO authenticated;
-- GRANT SELECT ON nodes_with_lifecycle TO authenticated;

-- ============================================================
-- 8. NOTIFY POSTGREST (reload schema cache)
--    Remove this line if you are not using PostgREST.
-- ============================================================

NOTIFY pgrst, 'reload schema';

COMMIT;
