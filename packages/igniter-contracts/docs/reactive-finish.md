# Reactive Finish & Execution Segments

The Ruby contracts package compiles typed finishes into demand segments
with path-sensitive typing. The inline runtime executes these segments
when available. Ordinary graphs without a plan run in order. Graphs that
need lazy facts or source readers require a plan: they fail compilation
rather than reading a provider eagerly.

## One owner for a typed result

A `finish` is a named terminal of the current contract. Its name identifies
the decision, not necessarily the public variant tag. An `output` owns the
ordered alternatives for one result. It is not another computation.

```ruby
output :availability, AvailabilityResult do
  finish(:no_availability) { |slots:| slots.empty? }
  finish :available, inputs: [:slots]
end
```

- Require the finish keyword from `FlowControlPack` and one typed variant
  output with no separate producer. The block declares finishes, not new
  graph nodes, other outputs or a second table of `outcome` descriptions.
  Use local references or `port(:name)` from the enclosing graph.
- Preserve the typed exit forms: a selector (`.is.tag`, `.in.group` or
  `.in(:a, :b)`), a boolean guard, or an unconditional terminal. A selector
  forwards the **matched tag** imported from that source, never the group
  name. Guards can bind payload fields with `inputs:` and name a distinct
  case with `outcome:`. The final exit must be unconditional.
- Each public case has **at least one** route. Finish names stay unique.
  A guard, selector or terminal may share a result tag with another finish.
  Check each route's bindings and types independently. Selectors on the
  **same source** must still be disjoint and respect import and narrowing rules.
- Derive one description per case from the variant. In `describe`, `via`
  is a symbol for one finish or a frozen array of finish names in priority
  order for multiple routes. This index never groups or reorders segments.
  In a completed run, `explain` records only the actual `finished_by` as
  `via`. Never run guards while compiling, describing or explaining.
- First match wins, not the first dependency to become ready. A false guard
  continues. An exception, non-boolean guard or rejected result fails the run;
  none authorizes a fallback. Publish a result only after admission.
- Direct outputs, descriptive `outcome` blocks and the existing flat form
  remain available. Do not mix flat and scoped exits in one graph, or use
  raw hash-returning exits in an output block.

**Current lowering:** emit the same finish operations, in order, immediately
before their output. Existing validators, trace and explanation apply.
Declaration order is retained when already safe. See [path-sensitive typing](#path-sensitive-typing) for projections
that would otherwise read a variant field before the appropriate selector.

## Compiled segments

Read `graph.execution_plan` on a compiled graph, or
`graph.describe[:execution_plan]` for a frozen, names-only view. The plan
references the output operation and ordered segments. Each segment references
its original finish operation, plus `prepare` and `materialize` operation
arrays. The two lists are incremental work, **not** all input names.
Route metadata still describes direct bindings and conditions. The combined
`depends_on` list remains available to validators and existing consumers.

Both flat and scoped typed finishes feed the same compiler after validation.
It computes each dependency closure in the current validated producer order.
An input is already admitted. A projection needs its root producer. A local
child is one step with its own graph, not an inline expansion. No guard or
producer runs during planning.

A [source snapshot](sources.md) has two kinds of member. Projecting an
admitted field needs only the input. Projecting a fact creates a planned
producer. A guard that accepts the entire source instead receives a scoped
reader; the plan records the port under `:readers`, not a guess about which
facts the guard will need.

There is no segment plan for direct outputs, raw exits, explicit effects,
custom invokers or unknown operation kinds, including those inside children.
Absence means `graph.execution_plan` is `nil` and the description omits the
key. A Ruby callable remains opaque; a plan is not proof of purity.

## Path-sensitive typing

A reference declares a dependency, not a read. For a projection unresolved
in declaration order, locate its producer's first demand in the segments,
including transitive dependencies. Check preparation before materialization.
A direct payload binding belongs to its own finish's materialization.

Only a structural selector on that exact source subtracts tags on a miss.
The current finish cannot justify its own dependencies. A single remaining
case exposes its fields; field existence and destination types still apply.
Because a match returns and misses only subtract cases, a proof at first
demand holds for all later demands. A failed proof reports the finish,
phase, projection and remaining tags. Ruby guards never establish facts.

For otherwise valid plannable graphs that need this proof, check bindings
in first-demand order. Keep producer order within a stage. Unused declarations
still constrain validation, even though the runtime need not execute them.
Never use scheduling to repair a cycle, forward reference, unknown field
or invalid route.

## Planned runtime

For a pure, acyclic graph with one variant result, compile one immutable
segment per finish. Keep the operations and their identities in the graph.
A segment refers to its finish and two ordered lists of producer references:

1. **Prepare** only the dependencies of the selector or guard.
2. **Match** once. On a miss, continue to the next segment.
3. **Materialize** only the remaining dependencies of the selected payload.
4. **Return** the admitted output. A failed materialization is a failure
   of that path, not a miss.

Prepare and materialize each include transitive dependencies in a stable
topological order, excluding values already available. The finish owns the
predicate and route; no copy of a callable or second case table is needed.
Inputs are admitted at the boundary. Do not speculate on, reorder or drop
effects. No arbitrary jumps, event loop or dynamic graph discovery is required.

An invocation first records its input operations, then runs the segments.
The compiled plan contains no mutable execution state. A producer appears
at most once on a taken path. Separately, the source binding shares a fact
between a reader and a planned producer, even across sequential invocations.
Only executed nodes enter state, port receipts and the trace.

The observer brackets materialization with the finish start and terminal
event. A miss completes with `:pass`. A match completes with `:return` only
after output admission. If a producer fails, it and the enclosing finish
fail; the report keeps the original producer failure and any child evidence.
Bypassed producers are `:skipped` anywhere in a successfully returned scope,
including before the winning finish. Work not reached in a failed scope is
`:not_run`, not a business decision.

### Booking::Search — planning fixture

Assume the existing booking graph plus a proposed `mode` input and a
`quote_ready(prices)` case. This is a design example, not a lab API.
The [composition spec](../../igniter-extensions/spec/igniter/extensions/contracts/typed_outcomes_spec.rb)
tests this grouped layout with both coverage and availability projections.

```ruby
output :result, SearchResult do
  finish :not_covered, coverage.in.not_covered
  finish(:quote_ready, inputs: [:prices]) { |mode:| mode == :quote }
  finish :no_slots, availability.is.no_availability
  finish :offers_ready, inputs: [:offers]
end
```

| Finish, in priority order | Prepare | Materialize on match | Fact on continuation |
| --- | --- | --- | --- |
| not_covered | criteria, coverage | — | coverage is covered |
| quote_ready | — | prices | No structural narrowing |
| no_slots | availability | — | availability is available |
| offers_ready | — | prices, offers | No continuation |

Only **prepare** values survive a miss. Materialized values exist solely on
a returning path. Both references to `prices` denote the same pricing node;
the paths are exclusive. No artificial dependency on availability is needed.
Quote mode skips availability, a full search without slots skips pricing,
and a full success runs pricing once. Coverage misses take priority in either
mode. Child contracts keep their own plans rather than expanding all paths.

### Static guarantees and acceptance

- Validate the whole graph, including cycles and invalid bindings. Check
  projections against facts on **every path demanding them**, not source
  position. Only structural selectors subtract known cases on a miss;
  never infer facts from arbitrary Ruby predicates.
- Reject `no_slots` before `not_covered`: preparing availability would read
  `coverage.providers` before proving coverage. Report the demanding finish,
  the unsafe projection and remaining cases. Likewise `availability.slots`
  is safe only on the available path.
- Moving independent compute declarations must not change the result or
  cause speculative work. Swapping overlapping guards can change the result:
  for an uncovered ZIP and empty services, the first applicable exit wins.
- Describe the plan before execution. Trace actual producers and selected
  exit without replay. Distinguish work skipped by a normal decision from
  work not reached after failure. Preserve one identity per node even when
  referenced from multiple segments.

Segments fit the single continuation of each miss. Linear jumps or general
basic blocks are unnecessary for this scope. Revisit that choice if paths
can rejoin or independently requested outputs share live execution state.
