# example: correcting a stale fact

a fully-sanitized worked walkthrough of the reframes pattern applied to a fictional
documentation knowledge base. the example shows the complete correction lifecycle:
an initial node, discovering the node is stale, the atomic reframe write with SQL,
reading the node back with its corrective lens attached, and a second independent
reframe forming a star rather than a chain.

> this example is authored from scratch as a teaching artifact. the domain, product
> name, and facts are entirely fictional. the SQL is runnable against the schema in
> [`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql) —
> apply that script first to create the `nodes`, `edges`, `node_lifecycle()`,
> `reframed_by()`, and `nodes_with_lifecycle` objects before running these statements.

## scenario

a team maintains a documentation knowledge base for a fictional open-source library
called **SpectraDB**. each documented fact is stored as a node. nodes are linked by
typed edges when one fact cites, depends on, or corrects another.

one node describes SpectraDB's default consistency model. it was written when
SpectraDB was at v1.x and was accurate at the time.

## step 1: the initial node

```sql
-- insert the original documented fact.
-- lifecycle defaults to 'live'; no explicit value needed.
INSERT INTO nodes (id, content)
VALUES (
  'a0000000-0000-0000-0000-000000000001',
  'SpectraDB uses eventual consistency for all read operations by default. '
  'Clients that need stronger guarantees must pass the consistency=strong '
  'flag on each query.'
);
```

at this point the graph has one node, lifecycle `live`, and no inbound `reframes`
edges.

```sql
-- confirm the initial lifecycle.
SELECT id, left(content, 60) AS preview, node_lifecycle(id) AS lifecycle
FROM   nodes
WHERE  id = 'a0000000-0000-0000-0000-000000000001';

-- id                                   | preview                              | lifecycle
-- a0000000-0000-0000-0000-000000000001 | SpectraDB uses eventual consistency … | live
```

## step 2: discovering the node is stale

a contributor updating the docs for SpectraDB v2.1 finds that the consistency model
changed. since v2.1, single-session reads use read-your-writes consistency by default;
eventual consistency now applies only to cross-session reads unless the client opts
out. the original node is not simply outdated — it is actively misleading: a reader
who follows the v1.x description and omits the `consistency=strong` flag on
single-session queries will get stronger-than-expected guarantees, not weaker, and
may write code that silently depends on behavior that could change across sessions.

the original node cannot be overwritten in place: the v1.x description is accurate
for the historical version and some deployment audits reference it. it also cannot
be hard-deleted: several `depends_on` edges from other nodes rely on it as a stated
premise. the right operation is reframes.

## step 3: the atomic reframe write

a reframe is three steps in a single transaction: create the corrective node, create
the `reframes` edge, update the original's lifecycle.

```sql
BEGIN;

-- 3a. create the corrective node.
INSERT INTO nodes (id, content)
VALUES (
  'b0000000-0000-0000-0000-000000000001',
  'Since SpectraDB v2.1, the default consistency for single-session reads is '
  'read-your-writes. Eventual consistency applies only to cross-session reads '
  'or when the client explicitly sets consistency=eventual. The consistency=strong '
  'flag from v1.x remains valid but is no longer required for single-session use.'
);

-- 3b. create the reframes edge pointing from the corrective node to the original.
--     the canonicalization trigger fires here. it walks outbound reframes edges
--     from the original (there are none) and confirms the original is canonical.
--     no redirect occurs.
INSERT INTO edges (source_id, target_id, relation, weight)
VALUES (
  'b0000000-0000-0000-0000-000000000001',  -- corrective node
  'a0000000-0000-0000-0000-000000000001',  -- original
  'reframes',
  0.9                                       -- weight: high confidence
);

-- 3c. flip the original's denormalized lifecycle column to 'reframed'.
--     this step is only needed if you are keeping the lifecycle column on nodes.
--     if you rely solely on node_lifecycle() derived from the edge table, skip this.
--     if the lifecycle sync trigger (Section 3b of the schema template) is enabled,
--     this UPDATE also happens automatically after the INSERT above.
UPDATE nodes
   SET lifecycle  = 'reframed',
       updated_at = now()
 WHERE id = 'a0000000-0000-0000-0000-000000000001'
   AND lifecycle <> 'reframed';  -- skip no-op on repeat runs

COMMIT;
```

the original is not touched in any other way. its content is unchanged. every
`depends_on` or `references` edge that pointed at it still resolves correctly.

## step 4: reading the node back with the corrective lens attached

a reader looks up the original node. because its lifecycle is now `reframed`, the
read surface attaches the `reframed_by` list inline. the reader does not need to
know a correction exists or follow any edge to find it.

```sql
-- single-node read with corrective lenses attached.
SELECT
  n.id,
  n.content,
  n.lifecycle,
  reframed_by(n.id) AS lenses
FROM nodes n
WHERE n.id = 'a0000000-0000-0000-0000-000000000001';
```

the `lenses` column returns a JSONB array ordered newest-first:

```json
[
  {
    "id": "b0000000-0000-0000-0000-000000000001",
    "content_snippet": "Since SpectraDB v2.1, the default consistency for single-session reads is read-your-writes. Eventual consistency applies only to cross-session reads or when the client explicitly sets consistency=even",
    "created_at": "2024-11-15T10:22:03Z"
  }
]
```

`content_snippet` is the first 200 characters of the corrective node's content. a
reader who needs the full corrective text follows up with a direct node query by id.
the `reframed_by` list is the discovery surface, not the full payload.

for a result set of many nodes, use the lateral join form to avoid N+1 reads:

```sql
SELECT n.id, n.content, n.lifecycle, rb.lenses
FROM   nodes n
CROSS  JOIN LATERAL (
  SELECT reframed_by(n.id) AS lenses
) rb
WHERE  n.lifecycle = 'reframed';
```

## step 5: a second independent reframe — the star forms

a second contributor independently reviews the same original node from a different
angle. they find that even "read-your-writes by default" is an oversimplification:
since v2.3 the consistency model is query-configurable, driven by the session
isolation level setting. the v2.1 description is now also partially stale.

the second contributor does not know about the first corrective lens. they write their
own correction against the canonical original.

```sql
BEGIN;

-- 5a. create a second corrective node.
INSERT INTO nodes (id, content)
VALUES (
  'c0000000-0000-0000-0000-000000000001',
  'Since SpectraDB v2.3, consistency is query-configurable and driven by '
  'the session isolation level setting. The instance default is a starting '
  'point, not a fixed behavior. Neither "eventual" nor "read-your-writes" '
  'is universally the default across all deployments.'
);

-- 5b. attempt to reframe the original node directly.
--     the canonicalization trigger checks: does the original have any outbound
--     reframes edges? no — the original is the center of the star, not a spoke.
--     the trigger confirms it is already the canonical original and stores the
--     edge without redirecting. result: two independent lenses point directly at
--     the original; neither points at the other.
INSERT INTO edges (source_id, target_id, relation, weight)
VALUES (
  'c0000000-0000-0000-0000-000000000001',  -- second corrective node
  'a0000000-0000-0000-0000-000000000001',  -- same canonical original
  'reframes',
  0.85
);

-- 5c. lifecycle is already 'reframed'; no update needed.
--     if keeping the denormalized column: the skip guard in 3c applies here too.

COMMIT;
```

the original now has two inbound `reframes` edges. the graph is a star:

```
b0000000 (v2.1 correction) ──reframes──▶  a0000000 (original)
c0000000 (v2.3 correction) ──reframes──▶  a0000000 (original)
```

b and c have no edge between them. they are independent. neither observer needed to
know about the other, and neither correction overwrites or invalidates the other —
they are additive lenses on the same original.

reading the original now surfaces both lenses, newest-first:

```sql
SELECT n.id, n.lifecycle, reframed_by(n.id) AS lenses
FROM   nodes n
WHERE  n.id = 'a0000000-0000-0000-0000-000000000001';
```

```json
[
  {
    "id": "c0000000-0000-0000-0000-000000000001",
    "content_snippet": "Since SpectraDB v2.3, consistency is query-configurable and driven by the session isolation level setting. The instance default is a starting point, not a fixed behavior. Neither \"eventual\" nor \"read-y",
    "created_at": "2024-12-01T14:05:17Z"
  },
  {
    "id": "b0000000-0000-0000-0000-000000000001",
    "content_snippet": "Since SpectraDB v2.1, the default consistency for single-session reads is read-your-writes. Eventual consistency applies only to cross-session reads or when the client explicitly sets consistency=even",
    "created_at": "2024-11-15T10:22:03Z"
  }
]
```

## what happens if a contributor accidentally targets a corrective node

suppose a third contributor wants to correct the v2.1 lens (b0000000) — maybe they
found a nuance in b's description. they write:

```sql
-- third contributor creates their corrective node, then mistakenly targets
-- the corrective node rather than the original.
INSERT INTO nodes (id, content)
VALUES (
  'd0000000-0000-0000-0000-000000000001',
  'Since SpectraDB v2.3, the session isolation level determines read consistency. '
  'Query-level overrides are available; the instance default is not a fixed guarantee.'
);

INSERT INTO edges (source_id, target_id, relation, weight)
VALUES (
  'd0000000-0000-0000-0000-000000000001',   -- new corrective node
  'b0000000-0000-0000-0000-000000000001',   -- WRONG target: a corrective node, not the original
  'reframes',
  0.95
);
```

the canonicalization trigger fires `BEFORE INSERT`. it walks outbound `reframes` edges
from b0000000 and finds that b0000000 has one outbound `reframes` edge pointing at
a0000000. a0000000 has no outbound `reframes` edges — it is the canonical original.
the trigger rewrites `NEW.target_id` to `a0000000` before the row is stored.

```
trigger notice:
  reframes target b0000000 redirected to canonical original a0000000
  (star-pattern enforcement)
```

the stored edge points at the original, not at the intermediate corrective node. the
contributor's correction reaches the right place without requiring them to know the
graph's internal topology. the star grows; no chain forms.

the algorithm is covered in detail in
[`star-pattern-canonicalization.md`](../patterns/star-pattern-canonicalization.md).

## what this example does not show

- **supersede writes**: the mechanics of a `supersedes` edge and how it differs from
  `reframes` in read-side behavior. see [`reframes-lens.md`](../patterns/reframes-lens.md)
  for the comparison table.
- **soft-archive of a lens**: retiring one of the corrective nodes (b or c) while
  preserving the other. the decision criteria and operational sequence are in
  [`soft-archive-vs-reframe.md`](../patterns/soft-archive-vs-reframe.md).
- **depends-on lineage**: how nodes that cite the original as a premise can surface
  a warning when the original becomes `reframed`. see
  [`lineage-on-read.md`](../patterns/lineage-on-read.md).
- **row-cap behavior**: calling `reframed_by(id, 1)` on a node with multiple lenses
  to verify the cap applies before aggregation. the validation script in
  [`templates/reframes-lens.validation.sql`](../templates/reframes-lens.validation.sql)
  covers this as Check 8.

the example is intentionally narrow — one original node, two independent lenses, one
redirect scenario. the patterns compose without losing the invariants.
