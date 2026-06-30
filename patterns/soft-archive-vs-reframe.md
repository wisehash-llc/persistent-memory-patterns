# soft-archive vs reframe

when a stored node turns out to be stale, wrong, or misframed, four operations are
available: reframes, supersede, soft-archive, and hard-delete. they are not
interchangeable. the wrong choice either destroys information silently or leaves a
reader with uncorrected content and no signal that anything changed.

this doc is a decision artifact. it names what was considered and why certain
operations were rejected for each scenario, not just what to do. that framing matters
because the cost of choosing hard-delete when reframes was appropriate is not
recoverable once the node is gone.

## the four operations at a glance

| operation | original visible? | lineage edge persists? | correction surfaces on read? |
|-----------|------------------|------------------------|------------------------------|
| **reframes** | yes, as `reframed` | yes | yes — via `reframed_by` |
| **supersedes** | recedes from normal view | yes, via edge | no — reader must traverse |
| **soft-archive** | original unchanged | yes, unless edge is also removed | depends on remaining lenses |
| **hard-delete** | no | no | no |

## when to use reframes

reframes is the right operation when:

- the original observation was wrong, incomplete, or misframed — not merely
  outdated or replaced
- the original has historical or contextual value: understanding *why* the error
  occurred, or tracing how a belief evolved, matters to at least one future reader
- you want the correction to surface automatically wherever the original is read,
  without requiring the reader to know to look for it

the canonical write is three-step and atomic: create the corrective node (lifecycle
`live`), create a `reframes` edge from the corrective node to the original, update
the original's lifecycle to `reframed`. on every subsequent read of the original, the
`reframed_by` list surfaces the corrective node inline — the reader does not need to
follow an edge or query a separate table.

**what was evaluated and rejected:** overwriting the original in place erases the
audit trail. hard-deleting the original destroys lineage. appending a corrective node
without linking it leaves a reader who looks up the original with no signal that a
correction exists. all three naive approaches break something different; reframes is
the only operation that preserves the original, the correction, and the connection
between them simultaneously.

## when to use supersedes

supersedes is the right operation when:

- a clean newer version replaces the original and the old version should recede from
  normal view — a revised policy, an expired specification, a decision that was
  overturned
- historical context matters less than ensuring readers land on current content by
  default
- you do not need the correction to surface inline on every read of the old node

the original stays in the graph and is queryable via the `supersedes` edge from the
replacing node. it does not surface in standard result sets. a reader who explicitly
traverses the edge can still reach it.

**what was evaluated and rejected:** reframes was evaluated and rejected here because
it surfaces the original inline on every read. for a node that should recede — a
decision that has been overturned, a policy that no longer applies — surfacing the old
content next to the new creates confusion, not clarity. supersedes is the right signal
when "the old version should not be the first thing a reader sees." the tradeoff is
that a reader who encounters the old node via a reference or a link does not receive
an automatic correction — they must traverse the `supersedes` edge to find current
content.

## when to use soft-archive

soft-archive is operational cleanup of a *corrective node*, not of the original. the
scenario: a corrective lens that once reframed an original is itself later found to
be wrong, redundant, or withdrawn. a human operator wants to remove or retire that
lens from the active graph.

**the critical invariant: archiving a corrective node does not erase the lineage
edge.** if the `reframes` edge persists in the edges table, the original node remains
`reframed`. the edge is the lineage record; the corrective node's operational status
is a separate matter. this separation is intentional — the decision that a correction
was once made is itself historical information.

because lifecycle is authoritative from the edge table, not from any denormalized
column on the node, the original's lifecycle status after a soft-archive depends
entirely on how many inbound `reframes` edges remain. the safe operational sequence:

1. check whether other corrective lenses point at the same original. if the edge
   being removed is the only inbound `reframes` edge, removing both the node and
   the edge returns the original to `live` status. removing the node while leaving
   the edge creates a broken reference — a lineage record pointing at a missing node.
2. if multiple lenses exist, remove the corrective node and its `reframes` edge
   independently. the original stays `reframed` because at least one inbound edge
   remains. each remaining lens continues to surface on read.
3. if keeping the edge while retiring the corrective node is intentional — to record
   that a correction was once made but is no longer available — document this choice
   explicitly. a `relates_to` or `references` edge from a meta-note can carry that
   context in the graph itself.

if you keep a denormalized `lifecycle` column on the nodes table, re-derive it after
any soft-archive that removes a `reframes` edge. an out-of-sync column that reads
`reframed` when no inbound edge exists — or `live` when one does — produces silent
failures: the `reframed_by` enrichment is skipped for a node that should be
showing corrections, or applied to a node that needs none. the full failure mode is
documented in [`lineage-on-read.md`](lineage-on-read.md).

**what was evaluated and rejected:** deleting the corrective node without verifying
remaining lenses was evaluated and rejected because it silently returns the original
to `live` in any system that derives lifecycle from the edge table. a reader then
receives content the graph operator intended to keep marked as corrected, with no
indication that a correction was ever written. operational cleanup must account for
what is left behind.

## when to use hard-delete

hard-delete removes a node and its edges permanently. use it only when:

- the node contains personally identifiable information that must be removed under a
  legal retention policy or a regulatory data-subject request
- the node was created in error — a test entry, a duplicate, an accidental insert —
  and has no lineage that any other node depends on
- an authoritative external requirement mandates permanent removal and auditability
  of the removal itself is handled outside the graph

hard-delete destroys lineage. any node that cited or depended on the deleted node now
holds a dangling reference. any `reframes` edge that pointed at the deleted node is
also gone — the original's `reframed` status is silently reversed if lifecycle derives
from the edge table. this is the correct behavior in the error-entry case (the node
should not have existed), and an unrecoverable information loss in every other case.

**what was evaluated and rejected:** hard-delete was the default in early designs
because it is the simplest write. it was rejected as the general-case correction
mechanism because silence is the wrong failure mode for a knowledge graph. a reader
who inherits a reference to a deleted node cannot distinguish "this was intentionally
removed" from "this was lost." soft-archive, supersede, and reframes all preserve
that signal; hard-delete does not. reserve it for cases where legal or regulatory
requirements make preservation impossible — not for cases where it is merely
inconvenient.

## decisions as artifacts

these four operations exist because different kinds of change require different
preservation decisions. a knowledge graph that conflates them — using hard-delete for
corrections, or reframes for operational pruning — accumulates invisible damage: lost
lineage, readers receiving stale content with no signal, broken references.

each time an operator chooses one of these operations, the choice itself is
information: "we evaluated these options and selected this one for these reasons."
that evaluation belongs in the graph — at minimum as a note in the corrective or
replacing node's content. the `reframed_by` surface makes the correction discoverable
without extra lookup; the `supersedes` edge makes the history traversable. neither
requires a separate audit system. the correction and the reason for it travel together,
in the same structure, read by the same query.

## see also

- [`reframes-lens.md`](reframes-lens.md) — the reframes mechanism in full:
  three-step atomic write, `reframed_by` payload shape, and the complete invariant
  set.
- [`star-pattern-canonicalization.md`](star-pattern-canonicalization.md) — the
  canonical-walk algorithm: why chains must not form, how the write-time trigger
  enforces the star, and how to repair pre-existing chains.
- [`lineage-on-read.md`](lineage-on-read.md) — batch enrichment, row-cap placement,
  the lifecycle-column denormalization failure mode, and the full lineage view.
- [`typed-reasoning-edges.md`](typed-reasoning-edges.md) — all six relation types,
  the data shape, and the invariant set.
- [`templates/reframes-lens.schema.sql`](../templates/reframes-lens.schema.sql) — a
  reference SQL implementation: the canonicalization trigger, the `reframed_by()`
  function with correct row-cap placement, lifecycle derivation, and index guidance.
- [`examples/correcting-a-stale-fact.md`](../examples/correcting-a-stale-fact.md)
  — a worked walkthrough: initial node, reframe write, read-back with lenses, and a
  second independent reframe forming a star.
