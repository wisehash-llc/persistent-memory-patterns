# typed reasoning edges

when stored knowledge is later found wrong, incomplete, or misframed, the naive
fixes all fail. overwrite-in-place loses the audit trail. hard-delete destroys
lineage. appending a correction without linking it leaves a reader who finds the
original node getting stale information with no signal that a better version
exists.

the pattern: model knowledge as a directed graph. nodes are self-contained
thoughts. edges are typed and weighted — the type encodes the *meaning* of the
connection, not just the existence of one. six relation types cover most
reasoning relationships, including a correction mechanism that preserves lineage
rather than hiding it.

## why typed edges over a flat table

a flat "knowledge table" with a version column handles linear history, but breaks
for branching corrections: two readers who each find a problem with the same node
want to add corrections without knowing about each other. a graph lets both
coexist as independent inbound edges on the same target.

typed edges also make the graph traversable: "what depends on this node?", "what
corrects it?", "what does it cite?" are graph queries, not string searches. the
type vocabulary is small and stable — it does not grow as the knowledge base
grows. that stability is the point: adding a thought is a node operation; naming
the relationship is what the edge vocabulary is for.

## the six relations

| relation | meaning |
|----------|---------|
| **supersedes** | A replaces B — timeline moved; B is archived and recedes from normal view |
| **references** | A cites B as source or context; B's lifecycle is unchanged |
| **relates-to** | A and B are thematically near each other without a directional dependency |
| **depends-on** | A needs B to be true or live; records a logical precondition |
| **implements** | A is a concrete instantiation of B; B is the abstract principle |
| **reframes** | A is a corrective lens for B; B stays visible, marked reframed, and the correction surfaces on read |

## the data shape

these are the minimum fields. real implementations add indexes and denormalized
columns as needed.

```
node
  id          — unique identifier
  content     — the stored text or structured payload
  lifecycle   — live | reframed
  created_at  — immutable timestamp
  updated_at  — mutable (for in-place typo fixes only; use reframes for meaning corrections)

edge
  id          — unique identifier
  source_id   — the node making the assertion (A)
  target_id   — the node being pointed at (B)
  relation    — one of the six types above
  weight      — 0–1 (default 1.0); lets corrective lenses be ordered by confidence, not just time
  created_at  — immutable timestamp
```

on read of a node whose lifecycle is `reframed`, attach a corrections list: one
entry per inbound `reframes` edge, each carrying the corrective node's id, a
short content snippet (~200 chars), and its `created_at`, ordered newest-first.
this is the *discovered automatically* property: a reader does not need to know
to check a separate version table or follow a pointer — the correction surfaces
inline.

## which relation to use

**supersedes vs reframes** is the most common source of confusion.

use **supersedes** when the old version should recede from normal view: a policy
that changed, a fact that expired, a spec that was replaced. the old node stays
queryable via the edge but does not surface inline when looked up.

use **reframes** when the original observation is still partially valid and the
nuance matters: a belief that was right in one context but needs a corrective
lens, a finding that was incomplete rather than wrong, a prior decision whose
reasoning is worth preserving even as you correct the conclusion. the original
stays in the historical record; its lifecycle changes to `reframed`, and the
corrective node surfaces inline on every read of the original.

a quick guide for the remaining types:

- **references** — citing a source or dependency without changing either node's
  lifecycle. the link records "A rested on B," not "A fixed B."
- **relates-to** — loose thematic proximity. use when the connection is real but
  not directional or causal. the weight field lets you signal strength.
- **depends-on** — a logical precondition. if B is later reframed or superseded,
  a query on A's `depends-on` edges surfaces the change automatically.
- **implements** — A is the working instance of B's abstract principle or
  interface. useful for linking pattern definitions to their applied examples.

in short: a correction that should hide the original is a **supersedes**; a
correction that should sit beside the original and update the reader's view of it
is a **reframes**.

## star-pattern canonicalization (reframes only)

chains of reframes must not form. if you create a `reframes` edge pointing at a
node that is itself a reframes-source (it already has an outbound `reframes`
edge), redirect your new edge to the **canonical original** — walk outbound
`reframes` edges to the node with none, cycle-detect defensively, and land there.

the result: one canonical original, any number of independent corrective lenses —
a star, not a chain. this property is enforced at write time so readers never
encounter a chain.

## invariants

- **non-destructive** — the original node is never deleted or hidden; only its
  `lifecycle` field is updated when the `reframes` edge is created.
- **atomic writes** — create the corrective node + create the edge + update the
  original's lifecycle in one transaction.
- **lifecycle is computable** — a node is `reframed` if and only if it has at
  least one inbound `reframes` edge with a live source node. denormalizing the
  lifecycle field is an optional read-performance optimization, not a correctness
  requirement.
- **archiving a corrective node** does not erase the lineage edge — it is
  operational cleanup. the edge persists; the original's denormalized `reframed`
  status may become stale, so check live inbound edges before relying on the
  cached field.
- **index `(source_id, relation)`, `(target_id, relation)`, and `lifecycle`**
  for query performance. the read-side corrections list should be batched as a
  join, not resolved with N+1 queries per node.
- **weights order lenses by confidence, not just time** — a high-confidence
  corrective node should surface above a low-confidence one even if the latter
  was written later.

## further reading

- [`reframes-lens.md`](reframes-lens.md) — the correction mechanism in full:
  star-pattern rules, read-side enrichment, write-time atomicity, and operational
  cleanup.
- [`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
  — a reference implementation of the node and edge tables, the corrections
  read-side query, and the star-canonicalization index.
