# persistent-memory-patterns

a pattern library for correcting memory without destroying its lineage.

> this repo documents correction patterns built alongside nate b. jones's second-brain
> thesis and the open brain 1 (ob1) architecture — the argument that sovereign agent
> memory must be a real, traversable graph, not a flat append log. alan shurafa's
> contributions to the openclaw / ob1 ecosystem informed the typed-reasoning-edge
> vocabulary the patterns here depend on. i am ashton papi; i operate wisehash, and i
> started codifying these patterns because the agents i run daily kept silently
> delivering stale content — the correction mechanism in this library is what
> stopped that.

when stored knowledge turns out to be wrong, incomplete, or misframed, the naive fixes
each break something different: overwriting in place loses the audit trail, hard-deleting
destroys lineage, and appending a correction without linking it leaves a reader who finds
the original node with no signal that a better version exists. the patterns here solve all
three. the original stays visible and intact; a corrective node is linked to it via a typed
edge; on every subsequent read of the original, the correction surfaces automatically.
the lineage — who knew what, when, and what changed — travels with the node.

what this repo is:
- a set of markdown documents
- a postgres reference schema template
- one sanitized worked example

what this repo is not:
- a runtime or installable package
- a framework or orchestration layer
- a sales methodology or business system
- anything to deploy or depend on

the patterns make their own case through receipts.

## adapt these, don't install them

this is a pattern library, not a framework. there is no runtime to deploy, no package
to depend on, and nothing here that should become one. the schema template is a
copy-and-adapt starting point — rename tables, columns, and roles to match your stack.
the patterns describe contracts (non-destructive writes, atomic transactions, star
topology enforced at write time) not code that enforces them. adopt the contracts;
bring your own implementation. building a new infrastructure layer around these
patterns would rebuild the coupling the patterns exist to avoid; the value is the
contract, not any code that enforces it.

## the five patterns

**[typed reasoning edges](patterns/typed-reasoning-edges.md)** — the graph model: six
typed, weighted directed edge relations that cover the full range of knowledge
connections, including the correction primitive that preserves lineage rather than
hiding it.

**[reframes lens](patterns/reframes-lens.md)** — the correction mechanism: a three-step
atomic write (corrective node + typed edge + lifecycle update) that surfaces corrections
automatically on every read of the original, without requiring the reader to know to
look for them.

**[star-pattern canonicalization](patterns/star-pattern-canonicalization.md)** — the
topology invariant: chains of corrective edges must not form; a write-time canonical
walk enforces a star (one original, any number of independent lenses pointing directly
at it) so readers never encounter a chain.

**[lineage on read](patterns/lineage-on-read.md)** — the read-side mechanics: batch
enrichment without N+1 queries, correct row-cap placement before aggregation, and the
silent failure mode of a denormalized lifecycle column that drifts from the edge table.

**[soft-archive vs reframe](patterns/soft-archive-vs-reframe.md)** — a decision artifact:
when to reframe, supersede, soft-archive, or hard-delete, with the rationale for each
rejected alternative written into the doc so every absence is a decision, not an
oversight.

## how the star forms

the central topology invariant: one canonical original, multiple independent corrective
lenses, each pointing directly at the original. no lens points at another lens. the
star is enforced at write time — callers do not need to know the graph's internal
topology.

```mermaid
flowchart LR
    A["corrective lens A<br/>lifecycle: live"]
    B["corrective lens B<br/>lifecycle: live"]
    C["corrective lens C<br/>lifecycle: live"]
    O["canonical original<br/>lifecycle: reframed"]
    A -->|reframes| O
    B -->|reframes| O
    C -->|reframes| O
```

when a new lens targets a node that is itself a corrective node, a write-time walk
follows outbound `reframes` edges to the node with none — the canonical original —
and redirects the new edge there before the row is stored. the result is always a
star. a second independent observer can add their own lens without knowing the first
exists; both lenses surface on read, ordered by recency and confidence. the
canonicalization algorithm, including cycle detection and offline repair for
pre-existing chains, is in
[`patterns/star-pattern-canonicalization.md`](patterns/star-pattern-canonicalization.md).

## the templates

[`templates/reframes-lens.schema.sql`](templates/reframes-lens.schema.sql) is a
postgres reference schema with inline documentation throughout: the `nodes` and `edges`
tables, a `BEFORE INSERT` trigger that enforces the star invariant at write time,
`node_lifecycle()` for authoritative derive-on-read lifecycle status, `reframed_by()`
with correct row-cap placement before aggregation, a `nodes_with_lifecycle` convenience
view, index placement for graph traversal and lifecycle filtering, and a PostgREST / RLS
reference section with example policies. copy it into your own stack, rename to match
your conventions, and adapt the RLS policies before enabling for production traffic.

[`templates/reframes-lens.validation.sql`](templates/reframes-lens.validation.sql) is a
behavioral test suite: eight `DO $$` blocks that verify the schema objects behave as
documented — lifecycle derivation, star enforcement, self-reframe rejection, reframed-by
ordering, content-snippet truncation, and the cap-placement regression that catches the
common mistake of applying `LIMIT` after `jsonb_agg` rather than before. apply the schema
script first; the suite runs inside a transaction and rolls back all test data on exit.

[`examples/correcting-a-stale-fact.md`](examples/correcting-a-stale-fact.md) walks
through a complete correction lifecycle against a fictional documentation knowledge base:
the initial node, discovering the node is stale, the atomic three-step reframe write
with SQL, reading the node back with the corrective lens attached, and a second
independent observer adding a lens without knowing about the first — the star forms,
neither contributor needing to know the graph's internal topology.

## evaluated and rejected

**flat versioning (version column on the node)** — a `version` integer or timestamp
pair handles linear history but breaks for branching corrections: two independent
observers who each find a problem with the same node cannot both add corrections without
conflicting on the version counter. typed inbound edges on the graph let both corrections
coexist as independent lenses on the same original. rejected in favor of the typed-edge
model.

**tombstone columns (`deleted_at`, `is_deleted`)** — a soft-delete flag preserves the
row but provides no signal to a reader who encounters the node via a reference or link;
they see a deleted row, not a correction with its rationale attached. for operational
retirement of a corrective node, the right mechanism is removing or preserving the
`reframes` edge depending on whether other lenses remain — the decision criteria and
safe operational sequence are in
[`patterns/soft-archive-vs-reframe.md`](patterns/soft-archive-vs-reframe.md).

**correction logic in an application layer or edge function** — moving the
canonicalization walk and lifecycle sync out of the database and into a service layer
introduces a race window: a concurrent insert that bypasses the service reaches the
database without the star invariant enforced. the `BEFORE INSERT` trigger enforces the
invariant inside the transaction, eliminating the race. database-layer enforcement was
chosen over service-layer enforcement for correctness under concurrent writes.

## status

- **version:** v0.1.0
- **license:** [Apache 2.0](LICENSE)
- **provenance:** patterns extracted from production use across mixed-model agent
  deployments where correcting stored knowledge without destroying its audit trail
  was the primary constraint
- **maintainer:** [ashton-papi](https://github.com/ashton-papi)

paired with [`wisehash-llc/dispatch-protocol`](https://github.com/wisehash-llc/dispatch-protocol)
and [`wisehash-llc/mcp-patterns`](https://github.com/wisehash-llc/mcp-patterns), the
three repos compose: dispatch-protocol routes work between AI peers; mcp-patterns wires
the tools those peers reach for; persistent-memory-patterns keeps the knowledge those
peers accumulate correctable without destroying its lineage. each is useful on its own.

WiseHash operates [wisehash.io](https://wisehash.io). this repo is part of the
[`wisehash-llc`](https://github.com/wisehash-llc) federation of focused public repos
covering the operational shape of sovereign agent infrastructure.
