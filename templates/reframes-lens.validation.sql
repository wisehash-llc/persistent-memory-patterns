-- ============================================================
-- reframes-lens.validation.sql
--
-- Post-deploy behavioral test for reframes-lens.schema.sql
--
-- Apply AFTER the schema script:
--
--   psql -v ON_ERROR_STOP=1 \
--        -f templates/reframes-lens.schema.sql \
--        -f templates/reframes-lens.validation.sql
--
-- All eight DO $$ blocks must complete without EXCEPTION.
-- Any failure raises EXCEPTION with a descriptive message identifying
-- which check failed and why.
--
-- A ROLLBACK at the end removes all test data; schema objects
-- (tables, functions, triggers, view, indexes) are unaffected.
--
-- Attribution: the reframes-lens pattern builds on Nate B. Jones's
-- Open Brain 1 (OB1) second-brain thesis. Alan Shurafa's contributions
-- informed the typed-reasoning-edge vocabulary the patterns here depend on.
-- See README.md for full context.
-- ============================================================

BEGIN;

-- ============================================================
-- Seed: 13 fixed-UUID nodes used across the eight checks.
-- UUIDs are deterministic so failures are reproducible.
-- Content strings use neutral knowledge-graph examples.
-- ============================================================
INSERT INTO nodes (id, content) VALUES
  ('00000000-0000-0000-0001-000000000001',
   'Node A — original fact under lifecycle test'),
  ('00000000-0000-0000-0001-000000000002',
   'Lens for node A — corrective annotation'),
  ('00000000-0000-0000-0001-000000000003',
   'Node B — target of a supersedes edge'),
  ('00000000-0000-0000-0001-000000000004',
   'Node C — source of the supersedes edge'),
  ('00000000-0000-0000-0001-000000000005',
   'Canonical original — star-pattern enforcement test'),
  ('00000000-0000-0000-0001-000000000006',
   'First reframe source — points directly at the canonical original'),
  ('00000000-0000-0000-0001-000000000007',
   'Second reframe source — initial target is a reframe-source; trigger redirects to canonical original'),
  ('00000000-0000-0000-0001-000000000008',
   'Self-reframe rejection target — inserting an edge where source equals target must raise an exception'),
  ('00000000-0000-0000-0001-000000000009',
   'Node D — receives three inbound reframes lenses for cap-placement test'),
  ('00000000-0000-0000-0001-000000000010',
   'Lens X — this content string is intentionally extended beyond two hundred characters to exercise the content_snippet truncation inside reframed_by(); confirm the cap holds at exactly two hundred characters regardless of input length.'),
  ('00000000-0000-0000-0001-000000000011',
   'Lens Y — second reframes lens for node D'),
  ('00000000-0000-0000-0001-000000000012',
   'Lens Z — third reframes lens for node D (newest; used in cap-placement regression check)'),
  ('00000000-0000-0000-0001-000000000013',
   'Node E — idempotency target: receives two reframes edges from the same source');


-- ============================================================
-- Check 1: inserting a `reframes` edge flips the target node's
--          lifecycle to 'reframed' (as derived by node_lifecycle()).
-- ============================================================
DO $$
DECLARE
  v_lc text;
BEGIN
  -- Pre-condition: node A starts as live.
  v_lc := node_lifecycle('00000000-0000-0000-0001-000000000001'::uuid);
  IF v_lc <> 'live' THEN
    RAISE EXCEPTION 'Check 1 pre-condition FAIL: node A expected live, got %', v_lc;
  END IF;

  -- Insert a reframes edge: lens (node 2) reframes node A (node 1).
  INSERT INTO edges (source_id, target_id, relation) VALUES (
    '00000000-0000-0000-0001-000000000002',
    '00000000-0000-0000-0001-000000000001',
    'reframes'
  );

  -- Post-condition: node A must now derive as 'reframed'.
  v_lc := node_lifecycle('00000000-0000-0000-0001-000000000001'::uuid);
  IF v_lc <> 'reframed' THEN
    RAISE EXCEPTION 'Check 1 FAIL: expected lifecycle=reframed after reframes edge insert, got %', v_lc;
  END IF;

  RAISE NOTICE 'Check 1 PASS: reframes edge flips target lifecycle to reframed';
END $$;


-- ============================================================
-- Check 2: a `supersedes` edge does NOT change the target's lifecycle.
-- ============================================================
DO $$
DECLARE
  v_lc text;
BEGIN
  -- Insert: node C supersedes node B.
  INSERT INTO edges (source_id, target_id, relation) VALUES (
    '00000000-0000-0000-0001-000000000004',
    '00000000-0000-0000-0001-000000000003',
    'supersedes'
  );

  -- Node B must remain 'live' — supersedes is not a reframes edge.
  v_lc := node_lifecycle('00000000-0000-0000-0001-000000000003'::uuid);
  IF v_lc <> 'live' THEN
    RAISE EXCEPTION 'Check 2 FAIL: supersedes must not change lifecycle; expected live, got %', v_lc;
  END IF;

  RAISE NOTICE 'Check 2 PASS: supersedes edge does not affect target lifecycle';
END $$;


-- ============================================================
-- Check 3: re-reframing the same node is idempotent —
--          lifecycle stays 'reframed' AND the edge count stays 1.
--
-- Two assertions:
--   (a) node_lifecycle() remains 'reframed' — the existing test.
--   (b) exactly one reframes edge exists for the triple — new assertion.
--       Without a UNIQUE constraint on (source_id, target_id, relation)
--       the second insert silently creates a duplicate edge, contradicting
--       the idempotency invariant even while (a) still passes.
-- ============================================================
DO $$
DECLARE
  v_lc         text;
  v_edge_count int;
BEGIN
  -- First reframes edge: lens (node 2) reframes node E (node 13).
  INSERT INTO edges (source_id, target_id, relation) VALUES (
    '00000000-0000-0000-0001-000000000002',
    '00000000-0000-0000-0001-000000000013',
    'reframes'
  );

  -- Second reframes edge: same source, same target — must be a no-op.
  -- ON CONFLICT DO NOTHING keeps the block clean so we can proceed to
  -- the count assertion below. The schema UNIQUE constraint is what
  -- actually enforces idempotency; this clause just suppresses the error
  -- so we can assert the count rather than catching an exception.
  INSERT INTO edges (source_id, target_id, relation) VALUES (
    '00000000-0000-0000-0001-000000000002',
    '00000000-0000-0000-0001-000000000013',
    'reframes'
  ) ON CONFLICT (source_id, target_id, relation) DO NOTHING;

  -- (a) Lifecycle must remain 'reframed'.
  v_lc := node_lifecycle('00000000-0000-0000-0001-000000000013'::uuid);
  IF v_lc <> 'reframed' THEN
    RAISE EXCEPTION
      'Check 3 FAIL: lifecycle must remain reframed after second reframes edge, got %', v_lc;
  END IF;

  -- (b) Exactly one edge must exist — no duplicate.
  SELECT count(*) INTO v_edge_count
  FROM   edges
  WHERE  source_id = '00000000-0000-0000-0001-000000000002'
    AND  target_id = '00000000-0000-0000-0001-000000000013'
    AND  relation  = 'reframes';

  IF v_edge_count <> 1 THEN
    RAISE EXCEPTION
      'Check 3 FAIL (idempotency): expected 1 reframes edge, found %; '
      'schema must enforce UNIQUE (source_id, target_id, relation)',
      v_edge_count;
  END IF;

  RAISE NOTICE 'Check 3 PASS: re-reframing is idempotent — lifecycle stays reframed, edge count = 1';
END $$;


-- ============================================================
-- Check 4: deleting the only inbound `reframes` edge restores
--          the target's lifecycle to 'live'.
-- ============================================================
DO $$
DECLARE
  v_lc text;
BEGIN
  -- Node A (001) has exactly one inbound reframes edge from Check 1.
  -- Delete it and confirm lifecycle reverts to 'live'.
  DELETE FROM edges
  WHERE  target_id = '00000000-0000-0000-0001-000000000001'
    AND  relation  = 'reframes';

  v_lc := node_lifecycle('00000000-0000-0000-0001-000000000001'::uuid);
  IF v_lc <> 'live' THEN
    RAISE EXCEPTION
      'Check 4 FAIL: lifecycle must revert to live after inbound reframes edge removed, got %', v_lc;
  END IF;

  RAISE NOTICE 'Check 4 PASS: removing the only inbound reframes edge restores lifecycle to live';
END $$;


-- ============================================================
-- Check 5: reframing a node that is itself a reframe-source
--          redirects the new edge to the canonical original
--          (star topology, not a chain).
-- ============================================================
DO $$
DECLARE
  v_stored_target uuid;
BEGIN
  -- Node 6 reframes node 5 directly. Node 5 is now the canonical original.
  INSERT INTO edges (source_id, target_id, relation) VALUES (
    '00000000-0000-0000-0001-000000000006',
    '00000000-0000-0000-0001-000000000005',
    'reframes'
  );

  -- Node 7 attempts to reframe node 6, which is a reframe-source.
  -- The canonicalization trigger must walk the chain and redirect
  -- the stored target_id to node 5, not node 6.
  INSERT INTO edges (source_id, target_id, relation) VALUES (
    '00000000-0000-0000-0001-000000000007',
    '00000000-0000-0000-0001-000000000006',  -- initial target: reframe-source
    'reframes'
  );

  -- Verify the stored edge points to node 5 (canonical original), not node 6.
  SELECT target_id INTO v_stored_target
  FROM   edges
  WHERE  source_id = '00000000-0000-0000-0001-000000000007'
    AND  relation  = 'reframes'
  LIMIT  1;

  IF v_stored_target IS DISTINCT FROM '00000000-0000-0000-0001-000000000005'::uuid THEN
    RAISE EXCEPTION
      'Check 5 FAIL: edge must be redirected to canonical original (node 5), got %',
      v_stored_target;
  END IF;

  RAISE NOTICE 'Check 5 PASS: reframing a reframe-source redirects the edge to the canonical original';
END $$;


-- ============================================================
-- Check 6: self-reframe (source_id = target_id) is rejected.
-- ============================================================
DO $$
DECLARE
  v_raised boolean := false;
BEGIN
  -- Attempt to insert a self-reframe edge; the canonicalization trigger
  -- must raise an exception before the row is stored.
  BEGIN
    INSERT INTO edges (source_id, target_id, relation) VALUES (
      '00000000-0000-0000-0001-000000000008',
      '00000000-0000-0000-0001-000000000008',
      'reframes'
    );
  EXCEPTION WHEN OTHERS THEN
    v_raised := true;
  END;

  IF NOT v_raised THEN
    RAISE EXCEPTION
      'Check 6 FAIL: self-reframe insert must raise an exception, but none was raised';
  END IF;

  RAISE NOTICE 'Check 6 PASS: self-reframe insert is rejected with an exception';
END $$;


-- ============================================================
-- Check 7: reframed_by() returns lenses newest-first, and the
--          content_snippet field is capped at 200 characters.
-- ============================================================
DO $$
DECLARE
  v_lenses    jsonb;
  v_first_id  uuid;
  v_snippet   text;
  v_snip_len  int;
  v_full_len  int;
BEGIN
  -- Lens X (node 10): long content, inserted with an older timestamp.
  INSERT INTO edges (source_id, target_id, relation, created_at) VALUES (
    '00000000-0000-0000-0001-000000000010',
    '00000000-0000-0000-0001-000000000009',
    'reframes',
    now() - interval '10 minutes'
  );

  -- Lens Y (node 11): shorter content, inserted with a newer timestamp.
  INSERT INTO edges (source_id, target_id, relation, created_at) VALUES (
    '00000000-0000-0000-0001-000000000011',
    '00000000-0000-0000-0001-000000000009',
    'reframes',
    now()
  );

  v_lenses := reframed_by('00000000-0000-0000-0001-000000000009'::uuid, 10);

  -- Newest-first ordering: the first element in the array must be lens Y.
  v_first_id := (v_lenses->0->>'id')::uuid;
  IF v_first_id IS DISTINCT FROM '00000000-0000-0000-0001-000000000011'::uuid THEN
    RAISE EXCEPTION
      'Check 7 FAIL (ordering): expected lens Y (newest) as first element, got %', v_first_id;
  END IF;

  -- Content truncation: lens X is the second element and has >200 chars of content.
  -- Confirm that the stored content for lens X actually exceeds 200 chars (setup guard),
  -- then confirm the snippet is capped at <= 200 chars.
  v_full_len := (
    SELECT length(content)
    FROM   nodes
    WHERE  id = '00000000-0000-0000-0001-000000000010'
  );

  IF v_full_len <= 200 THEN
    RAISE EXCEPTION
      'Check 7 setup error: lens X content is only % chars — must exceed 200 to test truncation',
      v_full_len;
  END IF;

  v_snippet  := v_lenses->1->>'content_snippet';
  v_snip_len := length(v_snippet);

  IF v_snip_len <> 200 THEN
    RAISE EXCEPTION
      'Check 7 FAIL (truncation): content_snippet is % chars, must be exactly 200', v_snip_len;
  END IF;

  RAISE NOTICE
    'Check 7 PASS: reframed_by returns newest-first; snippet is % of % chars (capped at 200)',
    v_snip_len, v_full_len;
END $$;


-- ============================================================
-- Check 8 — cap-placement regression
--
-- Scenario: node D has three inbound reframes lenses (X, Y, Z).
-- Calling reframed_by(node_D, 1) must return a JSONB array of
-- EXACTLY ONE element.
--
-- Why this test matters:
--   A naive implementation places LIMIT after jsonb_agg.
--   Aggregation collapses N input rows into exactly one output row
--   before an outer LIMIT can act on it — the cap never reduces
--   the array. The function always returns all N lenses regardless
--   of p_max_results. This check catches that bug reliably:
--
--     Buggy (LIMIT after):   returns 3 elements  → EXCEPTION raised
--     Correct (LIMIT before): returns 1 element  → PASS
--
-- The schema applies the row cap inside a subquery so that LIMIT
-- runs before jsonb_agg ingests rows. This check verifies that.
-- ============================================================
DO $$
DECLARE
  v_count int;
BEGIN
  -- Insert lens Z (node 12) as the third and newest inbound lens for node D.
  INSERT INTO edges (source_id, target_id, relation, created_at) VALUES (
    '00000000-0000-0000-0001-000000000012',
    '00000000-0000-0000-0001-000000000009',
    'reframes',
    now() + interval '1 minute'
  );

  -- Node D now has three inbound reframes lenses: X (oldest), Y, Z (newest).
  -- With p_max_results = 1, reframed_by must return an array of exactly one element.
  v_count := jsonb_array_length(
    reframed_by('00000000-0000-0000-0001-000000000009'::uuid, 1)
  );

  IF v_count <> 1 THEN
    RAISE EXCEPTION
      'Check 8 FAIL (cap-placement regression): reframed_by(node_D, 1) returned % element(s) '
      'with 3 inbound lenses. '
      'Root cause: LIMIT is applied after jsonb_agg (naive placement) — aggregation has '
      'already collapsed all rows to one JSONB value before LIMIT can act on it. '
      'Fix: move LIMIT into the inner subquery so the cap runs before aggregation.',
      v_count;
  END IF;

  RAISE NOTICE
    'Check 8 PASS (cap-placement): reframed_by(node_D, 1) = 1 element with 3 inbound lenses — '
    'LIMIT is correctly applied before jsonb_agg';
END $$;


-- ============================================================
-- Cleanup: roll back all test data inserted above.
-- Schema objects (tables, functions, triggers, view, indexes)
-- are DDL and survive the ROLLBACK.
-- ============================================================
ROLLBACK;
