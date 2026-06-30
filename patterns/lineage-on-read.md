# lineage on read

a reader who looks up a `reframed` node should never silently receive stale
information. the correction surfaces automatically — the reader does not need to
know to check a separate table, follow a version pointer, or query for corrections
explicitly. this is the *discovered automatically* property.

this doc covers the read-side mechanics: the `reframed_by` payload shape, how to
fetch it without N+1 queries, ordering multiple lenses, extending the view to
`depends_on` and `supersedes` edges, and a failure mode to watch for when
denormalizing the lifecycle field.

## the reframed_by payload

when a node's lifecycle is `reframed`, attach a corrections list to the response.
each entry carries:

```
{
  id              — the corrective node's identifier
  content_snippet — first ~200 characters of the corrective node's content
  created_at      — when the reframes edge was created
}
```

the list is ordered newest-first by default. `live` nodes return an empty list, not
an absent key — a consistent structure means readers never need to check for
presence before accessing the field.

**ordering by confidence.** the edge `weight` field (0–1, default 1.0) provides an
alternative ordering axis. sort by `weight DESC, created_at DESC` to surface the
highest-confidence lens first and break ties by recency. use confidence ordering
when corrective nodes carry explicit strength signals; use time ordering when
recency is the only available signal.

## batch enrichment

fetching `reframed_by` one node at a time is an N+1 pattern. the naive flow: fetch N
nodes, then for each `reframed` node make a separate query for its lenses. for a
result set of 50 nodes where 20 are reframed, that is 21 queries.

instead, fetch the full result set first, then enrich in a single batched join
keyed on node ids. in SQL, a lateral join works well:

```sql
SELECT n.*, rb.lenses
FROM   nodes n
CROSS  JOIN LATERAL (
  SELECT reframed_by(n.id) AS lenses
) rb
WHERE  n.lifecycle = 'reframed';
```

in application-layer clients, collect the ids of all reframed nodes from the initial
result, then issue a single edges query filtered to `relation = 'reframes'` and
`target_id IN (...)`. group the results by `target_id` to build the per-node lens
lists before returning.

the reference implementation in
[`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
defines the `reframed_by()` function used in the lateral join above.

## row cap placement

the `reframed_by` list must be capped to a maximum number of entries. **the cap
must be applied before aggregation, not after.**

the wrong placement:

```sql
SELECT jsonb_agg(x) FROM ( SELECT ... ORDER BY created_at DESC ) x
LIMIT 10;
-- LIMIT here acts on the outer result: jsonb_agg already reduced N rows to
-- one row, so LIMIT 10 on a single-row result is a no-op on the input size.
```

the correct placement caps the rows inside the subquery, before `jsonb_agg` sees
them:

```sql
SELECT jsonb_agg(x)
FROM (
  SELECT ...
  ORDER BY created_at DESC
  LIMIT 10           -- caps the input to the aggregate, not the aggregate output
) x;
```

the `reframed_by()` function in
[`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
applies the limit correctly. the default cap is 10 lenses per node; pass a different
value to the function to adjust.

## extending the view: depends-on and supersedes

`reframed_by` covers in-place corrections on a node. a full lineage view also
surfaces two other edge types.

**depends-on.** if node A depends on node B, and B is later reframed, A's reasoning
may have shifted without A itself being updated. a lineage view for A can traverse
its outbound `depends_on` edges and surface the lifecycle of each dependency inline
— flagging any dependency that is itself `reframed`. the reader gets a signal that
A's premises may need review without touching A's content.

**supersedes.** a node that was superseded recedes from normal view, but its history
is still traversable via the `supersedes` edge from the replacing node. a lineage
view can follow inbound `supersedes` edges to surface the prior version — useful for
audit trails and understanding how a claim evolved from its predecessor.

neither enrichment is required for the base `reframed_by` surface. they are optional
layers for use cases that need a complete provenance view rather than just the
corrections list.

## the lifecycle column and denormalization staleness

a node is `reframed` if and only if it has at least one inbound `reframes` edge.
this is the authoritative definition. lifecycle is always derivable by checking the
edge table.

**denormalizing lifecycle onto a column on the node is an optional performance
optimization, not a requirement.** a partial index on the edges table —
`(target_id) WHERE relation = 'reframes'` — makes the exists check efficient without
any extra column on the nodes table.

if you do add a denormalized `lifecycle` column, you must keep it in sync with the
edge table. **the failure mode is silent.** when the column reads `live` but an
inbound `reframes` edge exists, a query that filters on `lifecycle = 'live'` returns
the reframed node as if it were current information. no error is raised. the
`reframed_by` enrichment is skipped entirely. the reader receives stale content
without any signal that a correction exists.

**the safe default is derive-on-read.** compute lifecycle from the edge table at
query time, or use a view that wraps the derivation. only introduce a denormalized
column when query profiling justifies it, and only after the sync mechanism — a
trigger, a background reconciler — is verified in production.

the schema template in
[`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
ships with the lifecycle sync trigger commented out. this is intentional: it forces
an explicit choice rather than a silent assumption. if you enable the denormalized
column, uncomment the trigger, test it, and monitor it. a lifecycle column that
drifts from the edge table is worse than no column at all — it silently defeats the
read-time correction guarantee the reframes pattern exists to provide.

## see also

- [`reframes-lens.md`](reframes-lens.md) — the correction mechanism in full:
  three-step atomic write, read-time enrichment overview, and the complete
  invariant set.
- [`star-pattern-canonicalization.md`](star-pattern-canonicalization.md) — the
  canonical-walk algorithm that ensures every inbound lens points at the original,
  never at another lens.
- [`typed-reasoning-edges.md`](typed-reasoning-edges.md) — the full graph model:
  all six relation types, the data shape, and the invariants.
- [`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
  — the SQL implementation: `reframed_by()` with correct row-cap placement,
  canonicalization trigger, lifecycle derivation, and index placement.
