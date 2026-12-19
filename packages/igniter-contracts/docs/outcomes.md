# Typed outcomes and variant narrowing

With `Igniter::Contracts::FlowControlPack`, one variant can describe the public result of every
exit. Here Coverage is an input; a child contract returning the same variant
works identically. This example uses `igniter-extensions` for composition.

```ruby
require "igniter/extensions/contracts"

class CoverageResult < Igniter::Variant
  case_of :outside_service_area, "No local provider."
  case_of :select_services, "Select a service."
  case_of :no_common_provider, "No single provider."
  case_of :covered, "Coverage found.", providers: Igniter::NonEmptyList[Symbol]

  group :not_covered, %i[outside_service_area select_services no_common_provider]
end

class AvailabilityResult < Igniter::Variant
  case_of :no_availability, "No available visits."
  case_of :available, "Free windows.", slots: Igniter::NonEmptyList[Integer]
end

class SearchResult < Igniter::Variant
  cases_from CoverageResult, only: :not_covered
  cases_from AvailabilityResult, only: :no_availability
  case_of :offers_ready, "Choose a visit.", starts: Igniter::NonEmptyList[Integer]
end

class Availability < Igniter::Contract
  self.profile = Igniter::Contracts.build_profile(Igniter::Contracts::FlowControlPack)

  define do
    input :providers, Igniter::NonEmptyList[Symbol]
    compute(:slots, returns: Igniter::List[Integer]) { |providers:| providers.include?(:busy) ? [] : [10, 12] }
    output :availability, AvailabilityResult do
      finish(:no_availability) { |slots:| slots.empty? }
      finish :available, inputs: [:slots]
    end
  end
end

env = Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack)
plan = env.compile do
  coverage = input :coverage, CoverageResult
  availability = compute(:availability, Availability, providers: coverage.providers)

  output :result, SearchResult do
    finish :not_covered, coverage.in.not_covered
    finish :no_slots, availability.is.no_availability
    finish :offers_ready, inputs: { starts: availability.slots }
  end
end

run = env.execute(plan, inputs: { coverage: { tag: :covered, providers: [:north] } })
run.output(:result).starts                        # => [10, 12]
run.explain.dig(:outcomes, :result, :via)          # => :offers_ready
plan.describe.dig(:outcomes, :result, :no_availability, :via) # => :no_slots
```

Use `output :name, Variant do ... end` to group the finishes for one result.
The first match wins. Inside the block, use the enclosing graph's references
or `port(:name)`. Do not mix scoped and flat finishes in the same contract.
An `outcome` description block is a separate form, not a routing table.

Declaring Availability does not read `coverage.providers`. The first finish
that needs it is `no_slots`, after `not_covered` has left just `:covered`.
Swap those exits and the compiler identifies the unsafe projection, the
demanding finish, phase and remaining cases. Only structural selectors on
the same producer narrow its type. This requires a plannable graph; keep
explicitly ordered exits around effects.

Inspect demand **before** a run via the compiled graph. `prepare` lists the
producers needed to check the exit; `materialize` lists additional producers
needed only for its answer. Inputs and already prepared work are omitted.

```ruby
plan.execution_plan.segments.map { |segment| segment.finish.name }
# => [:not_covered, :no_slots, :offers_ready]
plan.describe[:execution_plan][:segments][1]
# => { finish: :no_slots, prepare: [:availability], materialize: [] }
```

The inline runtime executes these segments in finish order. It checks each
guard once, reuses prepared values across misses and runs `materialize`
only for the winning answer. A failed payload fails the run, not the guard.
An unused compute may never run. Declare effects explicitly; direct outputs,
raw exits and graphs with effects keep linear execution.

The compiled plan describes possible work. `ExecutionReport#plan` records
what actually ran. See [Reactive Finish & Execution Segments](reactive-finish.md).

- **Forward:** `.is.tag` selects one case, `.in.group` a named set, and
  `.in(:a, :b)` two or more distinct tags. A match returns the original
  tag, not the exit name. Every selected case must be payload-free and
  imported directly from that source type. Use brackets for collisions
  with Ruby methods, e.g. `source.is[:class]`.
- **Guard:** a block names earlier ports by required keyword. Exactly `true`
  selects the case, `false` continues; other values and exceptions fail the
  run. The case defaults to the exit name.
- **Terminal:** the last exit has no guard. Bind every field by name or use
  `inputs: [:offers]` for matching names. At a result boundary a `List[T]`
  can fill a `NonEmptyList[T]` field: only emptiness is checked at runtime,
  without rechecking elements. Failure is an admission error, not another case.

You can replace the single group exit above with two distinct decisions:

```ruby
finish :no_match, coverage.in(:outside_service_area, :no_common_provider)
# Both :select_services and :covered remain. No providers projection yet.
finish :needs_input, coverage.is.select_services
# Only :covered remains. coverage.providers is now safe.
```

Exits on a producer must be disjoint and together leave exactly one case.
A new source case cannot silently join a group. Each route records the
selected `cases` and the `remaining` tags on the path past that exit.
An opaque Ruby guard or an exit on another producer never narrows this one.

Every result case needs at least one route. Do not add a separate result
producer, an `outcome` table on the output, or raw hash-returning exits.

## Multiple routes to one outcome

The variant says **what** happened. The named finish says **why**. Several
finishes can return the same case without changing their priority:

```ruby
output :result, SearchResult do
  finish(:marketing_refused, outcome: :outside_call_scope) { |routing:| routing == :marketing_refused }
  finish(:no_call_center_candidates, outcome: :outside_call_scope) { |routing:| routing == :empty_call_center }
  finish(:outside_service_area) { |all_count:| all_count.zero? }
  finish(:no_visible_locations, outcome: :outside_call_scope) { |visible_count:| visible_count.zero? }
  finish :coverage_ready
end
```

For this [call scope example](../spec/igniter/contracts/multiple_routes_spec.rb),
`graph.describe.dig(:outcomes, :result, :outside_call_scope, :via)` lists
`[:marketing_refused, :no_call_center_candidates, :no_visible_locations]`.
A case with one route keeps its single symbol. For an accepted call with
two locations and none visible, `run.explain.dig(:outcomes, :result, :via)`
is just `:no_visible_locations`, the actual `run.finished_by`. Neither
inspection runs a guard.

## Early completion (inline)

Install `FlowControlPack` to return a normal result without running the rest
of the current graph. For a single variant result, see
[typed outcomes](#typed-outcomes-and-variant-narrowing). The raw form below
returns a hash of replacement outputs or `nil`:

```ruby
require "igniter-contracts"

environment = Igniter::Contracts.with(Igniter::Contracts::FlowControlPack)
run = environment.run(inputs: { slots: [] }) do
  input :slots
  finish :no_slots, depends_on: :slots do |slots:|
    { state: :unavailable, first: nil } if slots.empty?
  end

  const :state, :ready
  compute(:first, depends_on: :slots) { |slots:| slots.first }
  output :state
  output :first
end

run.output(:state) # => :unavailable
run.finished_by    # => :no_slots
Igniter::Contracts.diagnose(run, profile: environment.profile).section(:flow)
# => { finished_by: :no_slots, skipped: [:state, :first] }
```

- Place a named `finish` after all inputs and before outputs. The block or
  `call:` receives only earlier dependencies. The exit itself is not data.
- Return `nil` to continue. A hash must match all declared output names
  exactly (symbol keys); malformed decisions raise. Output values may be
  nil or false. Exceptions are not converted to successful returns.
- First exit wins. The state contains only executed data nodes. Diagnostics
  list skipped node names, excluding output declarations. No later effects
  run; earlier effects are not rolled back. A composed child's exit is local.
- Saga and Incremental reject graphs containing direct exits before work.
