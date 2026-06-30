# reframes lens

when a stored node turns out to be wrong, incomplete, or misframed, the instinct is
to fix it. three naive fixes each break something different.

**overwrite-in-place** erases the audit trail. a reader can see the current belief
but not how or why understanding changed. the original wording — often important for
understanding the correction — is gone.

**hard-delete** destroys lineage. any node that cited or depended on the original
now points at nothing. the reason for the correction is also gone.

**append-without-linking** leaves a corrected node somewhere in the graph, but a
reader who looks up the original still gets stale information with no signal that a
better version exists. the correction is invisible unless the reader already knows
to look for it.

the reframes pattern solves all three. the original stays in place, visible, with
its audit trail intact. a new corrective node points at it. on every read of the
original, the correction surfaces automatically.

this doc is the deep reference for the reframes mechanism. the graph model and all
six relation types live in [`typed-reasoning-edges.md`](typed-reasoning-edges.md).

## the mechanism

reframing is a three-step atomic write:

1. **create** a new corrective node with lifecycle `live` and the updated or
   clarified content.
2. **create** a `reframes` edge from the corrective node to the original.
3. **update** the original node's lifecycle to `reframed`.

the original is never deleted, moved, or hidden. its content does not change. any
node that referenced or depended on it still resolves correctly. what changes is
its lifecycle field and the set of inbound edges.

on read, a `reframed` node surfaces a list of its corrective lenses inline — the
`reframed_by` list (see next section). a reader does not need to know to check a
separate table, follow a version pointer, or query for tombstones. the correction
is *discovered automatically* at read time.

## reframes vs supersedes vs delete

these three operations look similar but are semantically different.

| operation | original visible? | lineage preserved? | correction surfaces on read? |
|-----------|------------------|--------------------|------------------------------|
| **reframes** | yes, as `reframed` | yes | yes — via `reframed_by` |
| **supersedes** | recedes from normal view | yes, via edge | no — reader must traverse |
| **delete** | no | no | no |

use **reframes** when the original observation still has historical or contextual
value, the correction is a nuance or update rather than a full replacement, and you
want the correction to appear automatically wherever the original is read.

use **supersedes** when the old version should recede from normal view: a policy
that changed, a fact that expired, a decision that was overturned. the original
stays queryable via the edge but does not surface inline on a normal read.

use **delete** sparingly and only for nodes created in error — duplicates, test
data, accidental entries. not for corrections where understanding evolved.

## the reframed_by read surface

when a node's lifecycle is `reframed`, attach a corrections list on every read. each
entry in the list carries:

```
{
  id              — the corrective node's identifier
  content_snippet — first ~200 characters of the corrective node's content
  created_at      — when the reframes edge was created
}
```

the list is ordered newest-first by default. the edge `weight` field (0–1, default
1.0) lets you sort by confidence instead of time — a high-confidence lens should
surface above a low-confidence one even if the latter was written more recently.

implement `reframed_by` as a join on the edges table, not as N+1 queries per node.
when enriching a result set of reframed nodes, use a lateral join or a single
batched query keyed by node id. the row cap that limits the lens list must be
applied **before** aggregation — apply `LIMIT` inside a subquery so it caps the
input rows, not the result of the aggregation. the reference implementation in
[`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
shows the correct form.

## star-pattern canonicalization

chains of reframes edges must not form. if node A reframes node B, and then node C
tries to reframe node A, the new edge should point at the *canonical original* —
node B, not node A.

the rule: when creating a `reframes` edge, walk outbound `reframes` edges from the
intended target to the node with none. that is the canonical original. redirect the
new edge there. detect cycles defensively and raise rather than looping.

the result is a star: one canonical original, any number of independent corrective
lenses pointing directly at it. each lens is independent — one observer's correction
does not build on another's. this property is enforced at write time so readers
never encounter a chain. the full canonicalization algorithm, including offline
repair for pre-existing chains, lives in
[`star-pattern-canonicalization.md`](star-pattern-canonicalization.md).

## multiple corrections on the same node

two independent observers can each create a corrective lens for the same original
without knowing about each other. each creates a new corrective node and a new
`reframes` edge pointing at the canonical original. the original accumulates
multiple inbound `reframes` edges; its `reframed_by` list grows to include both.
neither lens references the other.

this is the property a flat version column cannot provide: branching corrections on
the same node coexist without conflict, and each surfaces on read automatically.

## invariants

- **non-destructive.** the original node is never deleted, hidden, or modified. its
  content and all edges that cite it remain intact.

- **lifecycle is computable.** a node is `reframed` if and only if it has at least
  one inbound `reframes` edge with a live corrective source. denormalizing a
  `lifecycle` column on the node is an optional read-performance optimization, not a
  correctness requirement. if you keep the column, sync it from edge writes. if you
  drop it, derive lifecycle at query time; a partial index on `(target_id) WHERE
  relation = 'reframes'` makes this efficient.

- **atomic writes.** create the corrective node, create the `reframes` edge, and
  update the original's lifecycle in a single transaction. a partial write leaves the
  graph in an inconsistent state.

- **star-pattern enforced at write time.** the canonicalization walk happens on the
  write path. readers see only stars, never chains.

- **archiving a corrective node is operational cleanup, not lineage erasure.** the
  lineage edge persists. the original remains `reframed` as long as any inbound
  `reframes` edge exists. if you archive a corrective node, verify whether other
  lenses remain before relying on a cached lifecycle field.

- **weights order lenses by confidence, not just time.** the edge `weight` (0–1,
  default 1.0) provides an ordering signal independent of `created_at`.

- **index for performance.** index `(source_id, relation)` and
  `(target_id, relation)` for graph traversal and `reframed_by` lookups. if you
  keep the denormalized `lifecycle` column, index it on the nodes table as well.

## see also

- [`typed-reasoning-edges.md`](typed-reasoning-edges.md) — the full graph model:
  all six relation types, the data shape, and the complete invariant set.
- [`star-pattern-canonicalization.md`](star-pattern-canonicalization.md) — the
  canonical-walk algorithm in detail, including offline repair for pre-existing
  chains.
- [`lineage-on-read.md`](lineage-on-read.md) — combining `reframed_by`,
  `depends-on` traversal, and `supersedes` history into a full lineage view.
- [`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql) — a
  reference SQL implementation: node and edge tables, the canonicalization trigger,
  the `reframed_by()` function, and suggested indexes.
