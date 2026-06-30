# star-pattern canonicalization

the reframes mechanism lets multiple independent observers correct the same original
node. each creates a corrective lens; the original accumulates multiple inbound
`reframes` edges and surfaces all of them on read. this works because lenses are
independent — neither knows about the other.

chains break the model. if node A is already a corrective lens for node B, and a
later write creates node C to reframe A — because the observer noticed A was
incomplete — three things go wrong.

**ambiguous truth.** B's `reframed_by` list includes A but not C. a reader looking
up B gets A's correction but has no idea C exists, even though C may be the most
current view. to find C, a reader must first read A, notice A is itself `reframed`,
then read C. the reconciliation burden grows with each link in the chain.

**unreadable lineage.** B's lineage claims A is the correction, but A's lineage
claims C corrects A. neither node presents a complete picture. the reader has to
traverse the full chain — B → A → C — to assemble the current understanding. this
defeats the core promise of the reframes pattern: corrections surface automatically
on read.

**broken independence.** two observers who each have something to say about B should
each be able to create a lens without knowing about the other. in a chain, C's lens
is only reachable from B by traversing A. if A's lens is later archived, C becomes
invisible to a reader who starts at B. the corrections were never actually
independent.

## the star invariant

one canonical original, any number of independent lenses pointing directly at it.
each corrective node has exactly one outbound `reframes` edge and it targets the
original. the original has no outbound `reframes` edge. the original is the center;
the corrective nodes are spokes; no spoke points at another spoke.

this is the star pattern. it is enforced at write time, not at read time. readers
always see a star; they never encounter a chain.

## the algorithm

when a new `reframes` edge is created, walk outbound `reframes` edges from the
intended target to find the canonical original. redirect the new edge there.

```
function canonical_original(target_id):
  current = target_id
  seen = {current}

  loop:
    next = target node of the first outbound reframes edge from current  // the target_id, earliest by created_at
    if next is null:
      return current   // no outbound reframes: current is the canonical original
    if next in seen:
      raise CycleError
    seen.add(next)
    current = next
```

after the walk, compare the result to the caller-supplied target. if they differ,
redirect the new edge's `target_id` to the canonical id before the write completes.
the caller does not need to know the redirect happened.

in the common case the walk is one hop: the caller intended to target an existing
lens, and the canonical original is one step away. add a hop guard (1000 iterations)
as a defensive bound against corrupted lineage or data written outside this path.

## before and after

suppose the graph already contains one reframes relationship:

```
A  reframes  B           // A is a corrective lens; B is the canonical original
```

a new observer creates C and wants to reframe A.

**without canonicalization:**

```
A  reframes  B
C  reframes  A           // chain forms; B's reframed_by does not include C
```

**with canonicalization:**

1. the write-time walk starts at A.
2. A has an outbound `reframes` edge pointing to B.
3. B has no outbound `reframes` edge: B is the canonical original.
4. the new edge is redirected from A to B.

result:

```
A  reframes  B           // original lens, unchanged
C  reframes  B           // redirected from A to B at write time
```

B now has two independent inbound `reframes` edges. its `reframed_by` list includes
both A and C. a reader looking up B sees both lenses. neither lens knows about the
other. both lenses stand alone.

## cycle detection

a cycle exists when some node is reachable from itself via `reframes` edges. this
cannot arise through the normal write path but may exist in data written by direct
insert, migration script, or bulk load that bypassed the canonicalization step.

if the walk encounters a node already in the seen set, raise an error and reject the
write. do not attempt to repair or skip the cycle inline.

once a cycle is detected, find and remove the edge that closes it. cycles in the
edge table are a data integrity issue, not a condition the read path should silently
handle.

## offline repair

a graph with pre-existing chains can be repaired by rewriting intermediate edges to
point at their canonical originals.

for each `reframes` edge `e`:
1. compute `canonical_original(e.target_id)`.
2. if the result differs from `e.target_id`, update the edge.

run in a single transaction. after the pass, verify that no `reframes` edge targets
a node that itself has an outbound `reframes` edge.

## SQL implementation

[`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
installs the algorithm as a `BEFORE INSERT` trigger on the edges table. the trigger
walks, redirects if needed, raises on cycle detection, and rejects self-reframes.
callers insert normally; the trigger enforces the invariant transparently.

## see also

- [`reframes-lens.md`](reframes-lens.md) — the correction mechanism: three-step
  atomic write, reframes vs supersedes vs delete, and the full invariant set.
- [`lineage-on-read.md`](lineage-on-read.md) — surfacing the star at read time:
  `reframed_by` payload, batch enrichment, and ordering multiple lenses.
- [`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql)
  — the SQL trigger that runs this walk on every `reframes` insert, plus the
  `reframed_by()` function and index placement.
