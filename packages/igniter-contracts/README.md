# igniter-contracts

Public embedded kernel package for Igniter:

- contracts and DSL
- graph model and compiler
- execution/runtime primitives
- diagnostics, events, and core extension seams

Primary entrypoints:

- `require "igniter-contracts"`
- `require "igniter/contracts"`
- `require "igniter/lang"` for the additive Lang foundation

Current proof path:

- [Contract Class DSL](../../docs/guide/contract-class-dsl.md)
- [Igniter Lang Foundation](../../docs/guide/igniter-lang-foundation.md)
- [Getting Started](../../docs/guide/getting-started.md)

Current implementation focus:

- `Kernel`
- `Profile`
- `Environment`
- `Registry` / `OrderedRegistry`
- `Pack` / `BaselinePack`

## Intended Use

Use `igniter-contracts` when Igniter is embedded inside another host such as:

- Rails applications
- scripts and jobs
- existing service runtimes

This package is the lower-layer dependency that other runtime shapes should
build on top of. It should not pull:

- application hosting
- server/runtime containers
- cluster coordination
- web rendering or schema-rendering packages

It also should not depend on the legacy core implementation. Legacy code remains
reference/parity material during the rewrite, not the public architecture.

## Current Shape

`igniter-contracts` starts from its own internal primitives:

- registries
- kernel/profile lifecycle
- environment sugar over a finalized profile
- packs
- a tiny baseline pack

## Value contracts

Use a scalar to constrain a native value, a [collection](#collection-refinements)
for a list with its own rules, a [map](#typed-maps-and-dictionaries) for a
keyed lookup, a record for related fields, and a variant for alternatives.
Admit a value directly or at a [typed port](#typed-ports).

```ruby
require "igniter-contracts"

class UsdCents < Igniter::Scalar
  base Integer
  must(:nonnegative) { |amount| amount >= 0 }
end

class Offer < Igniter::Record
  field :start_at, Time
  field :end_at, Time
  field :price_cents, Igniter::Option[UsdCents]
  must(:positive_window) { |start_at:, end_at:| end_at > start_at }
end

class SearchResult < Igniter::Variant
  case_of :no_availability, "No suitable visit window."
  case_of :offers_ready, "Available visits.", offers: Igniter::NonEmptyList[Offer]
end

start = Time.utc(2026, 12, 17, 12)
visit = { start_at: start, end_at: start + 3600, price_cents: 0 }
result = SearchResult.build(tag: SearchResult.offers_ready, offers: [visit])
result.value!.offers.first.price_cents # => 0

invalid = SearchResult.build(tag: :offers_ready, offers: [visit.merge(end_at: start)])
invalid.violation.path # => [:offers_ready, :offers, 0]
invalid.violation.rule # => :positive_window
```

- `.check(candidate)` returns an admission with `success?`, `value` or
  `violation`. Records and variants also accept keyword fields via `.build`.
  `.build!` and `value!` raise `Igniter::Types::AdmissionError` on rejection.
  A valid `no_availability` is a success. Exceptions in predicates propagate.
- Native fields and scalar bases support String, Symbol, Integer, Float, Time,
  TrueClass and FalseClass. No parsing, coercion or defaults. Use
  `Igniter::List[T]` for ordered arrays, `Igniter::NonEmptyList[T]` to require
  an item, and `Igniter::Option[T]` to allow nil on a **required** key.
  Nested options are rejected.
- Exact symbol-keyed hashes become immutable instances with named readers and
  Ruby pattern matching. The same admitted record or variant can be reused
  without replaying predicates. Detached scalars, arrays and maps are checked again.
- `.variants` lists case descriptors. `.groups` maps group names to frozen lists
  of declared tags. A group is not a new tag. Import payload-free cases with
  `cases_from CoverageResult, only: :not_covered` (a group), a single tag or an
  explicit tag list. Imports retain their descriptors, not the source's groups.
  Tag readers are shortcuts for symbols, never constructors.
- A type is sealed on first use, including nesting and `.describe`. Use
  `.describe` for the schema and `admission.explain` for the recorded decision;
  neither runs predicates or includes candidate data. Keep `must` blocks pure:
  Ruby does not sandbox them.

### Collection refinements

Declare a subclass of `Igniter::Collection` with a single `base` of
`Igniter::List[T]` or `Igniter::NonEmptyList[T]`. The base checks the
container and elements before each `must` predicate sees the same frozen
Ruby array. An invalid element keeps its index; a failed collection rule
points at the list itself. Rules test an invariant, never sort, deduplicate
or otherwise repair a candidate.

The type name is a promise on a graph edge. Only that exact declaration
can satisfy a named collection input. A consumer of its declared base can
also use the checked list, but not vice versa. Matching predicates do not
make two named collections interchangeable. There is no implicit conversion
inside a nested list or option. See the [pricing example](#typed-references-and-projections).

### Typed maps and dictionaries

`Igniter::Map[K, V]` admits an ordinary Ruby Hash and returns a fresh frozen
Hash. `Igniter::Dictionary` adds a name and rules over the whole checked map.

```ruby
require "igniter-contracts"

class Company < Igniter::Record
  field :name, String
end

class UsdCents < Igniter::Scalar
  base Integer
  must(:nonnegative) { |amount| amount >= 0 }
end

Prices = Igniter::Map[Company, Igniter::Option[UsdCents]]

class PublishedPrices < Igniter::Dictionary
  base Prices
  must(:known_prices) { |prices| prices.values.none?(&:nil?) }
end

north = Company.build!(name: "North")
west = Company.build!(name: "West")
prices = Prices.check({ north => 0, west => nil }).value!
prices.fetch(north) # => 0 (free)
prices.fetch(west)  # => nil (unknown)
prices.key?(Company.build!(name: "North")) # => false (a different record)
PublishedPrices.check(prices).violation.rule # => :known_prices
```

- Native and scalar keys use Ruby Hash value semantics. Record keys must
  already be admitted and use **object identity** within the run. Pass the
  same instance to a lookup, not a reconstructed record or display name.
  Use stable scalar IDs instead when crossing a process boundary.
- Neither optional nor container keys are supported. Values may be any
  declared type. An optional value does not make a missing key present:
  use `fetch` to catch missing entries. Default values and procs are not copied.
- Key and value violations use zero-based entry positions, e.g.
  `[:prices, 1, :value]`, never the key itself. Two distinct input entries
  that collide on admission fail with `:duplicate_key`. A Hash cannot
  recover duplicates already overwritten by its producer.
- Map bindings require **both** arguments to match exactly. A dictionary
  may feed its declared base, not vice versa. Project a field containing
  a map as a whole; lookup by key belongs in a named computation.

## Typed ports

A positional type on an input or output, or `returns:` on a Ruby computation,
opts the graph into checked ports. Declare every input, compute result and
public output. Existing `type:` metadata alone does not opt in.

```ruby
require "igniter/extensions/contracts"

class Cents < Igniter::Scalar
  base Integer
  must(:nonnegative) { |amount| amount >= 0 }
end

class Pricing < Igniter::Contract
  define do
    input :fee, Cents
    compute(:price, returns: Cents) { |fee:| fee * 2 }
    output :price, Cents
  end
end

env = Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack)
plan = env.compile do
  input :base, Cents
  compute :quote, Pricing, fee: :base
  output :quote, Cents
end

plan.describe[:bindings] # => { quote: { output: :price, inputs: { fee: :base } } }
info = plan.describe
price = info.dig(:children, :quote, :ports, :outputs, :price)
info[:types].fetch(price) # => { name: "Cents", kind: :scalar, purpose: nil, rules: [:nonnegative], base: "Integer" }
run = env.execute(plan, inputs: { base: 500 })
run.output(:quote)       # => 1000
run.explain[:ports]      # => { inputs: { base: :admitted }, nodes: { quote: :reused }, outputs: { quote: :reused } }
```

**Inspect.** A typed graph and all its children share one immutable `:types`
index at the root of `describe`. Follow port references into it before a run,
even for branches that may never execute. Names normally serve as references;
anonymous or colliding definitions get local identifiers. Use the references
from the same description, not parsed type names or persisted IDs.

- Refinements point to a `:base`; records expose `:fields` and the declared
  keywords of each rule under `:rule_inputs`. Predicates stay private.
- A variant lists `:variants` with their descriptions, origin and payload fields.
  Each list or option links its `:element`; a map links its `:key` and `:value`.
- For a single declaration use `Cents.describe`, `Igniter::List[Cents].describe`
  or `Igniter::Types.describe(Integer)`. These show one level, not a graph.
  Untyped graphs have no type index. Runtime reports do not embed schemas.

**Compile.** Bind whole ports by symbol or use a [record field](#typed-references-and-projections).
Prefer explicit dependencies so a reader can follow the graph without
opening the service. Using `Cents` from the example above:

```ruby
module Quote
  def self.call(fee:, tax:) = fee + tax
end

plan = Igniter::Contracts.compile do
  input :fee, Cents
  input :tax, Cents
  compute :price, returns: Cents, depends_on: %i[fee tax], call: Quote
  output :price, Cents
end
```

The compiler checks the list as written; it never fills in missing names.
For this simple signature, `compute :price, returns: Cents, call: Quote`
would produce the same edges.

For a typed Ruby compute (`returns:`), use **one** implementation: a block
or `call:` (service, Method or Proc). Without `depends_on:` or `inputs:`, required keywords
define the edges in signature order. No service is called during compilation.
With `rejects:`, the runtime supplies `evidence:`; never list it as an input.

Optional keywords and variadic arguments require an explicit list or map. For
`Quote.call(fee:, tax: 0)`, choose `depends_on: :fee` to use the default
or `depends_on: %i[fee tax]` to pass both. Use `depends_on: []` to pass no
graph inputs. Positional parameters cannot bind a port. A
`port_argument_mismatch` finding names missing, unexpected or positional
arguments; `explicit_dependencies_required` marks ambiguous inference.

A direct edge must match the declared type, including list and option
arguments, except for the collection/dictionary-to-base rule above. Two different
Integer-based scalars are not interchangeable.
A child requires ComposePack. With one public output, `Pricing` and
`Pricing[:price]` select the same port; with several, select explicitly.
Child keywords are bindings, not compute options. `builder:` is reserved.

**Run.** Inline execution checks the input set before running nodes. A
fresh Ruby return or raw `finish` replacement is admitted before publication.
A rejection raises `Igniter::Types::AdmissionError` with a structured
`violation`; a bad price in this example has path `[:quote, :price]`.
Direct bindings reuse admitted values; a Ruby block returning a bare scalar
or container is a new boundary. `explain` reads recorded decisions, not input values.
Saga, Incremental and custom child invokers reject typed plans rather than
bypass admission.

### Unified source ports

Enable `Igniter::Contracts::SourcePack` alongside `FlowControlPack` in a
typed graph with planned finishes. A source can combine ordinary `field`
values with lazy `fact` reads. Its provider implements a zero-argument
method per fact; fields are never fetched from that provider.

```ruby
class Inventory < Igniter::Source
  field :requested, Integer
  fact :remaining, Integer
end

class AvailabilityResult < Igniter::Variant
  case_of :idle, "Nothing requested."
  case_of :checked, "Inventory checked.", count: Integer
end

# Inside Availability.define:
stock = input :stock, Inventory
output :result, AvailabilityResult do
  finish(:idle) { |stock:| stock.requested.zero? }
  finish :checked, inputs: { count: stock.remaining }
end

# At the call site, after building a stable snapshot:
Inventory.bind(snapshot, requested: 2) do |stock|
  Availability.execute(stock:) # reads remaining
  Summary.execute(stock:)      # reuses it if requested
end
```

**At bind time**, fields are captured once with the same admission rules as
record fields. A missing, extra or invalid field rejects the whole input
before any node runs, even on an idle path. A violation is reported relative
to the consuming port, e.g. `[:stock, :requested]`. Statically projecting
`stock.requested` passes an admitted value; it creates no fact node.

**At definition time** `stock.remaining` declares a dependency, not a read. Use it in `compute`
inputs, a child binding or a `finish` payload. The compiler checks the
path, including record fields, and plans one `:fact` producer per referenced
path (`:"stock.remaining"`). Bindings in describe and reports retain
`[:stock, :remaining]`. Passing the whole `stock` to a typed child shares
the binding without demanding any facts. The older
`source :stock, Inventory, only: [:remaining]` form still imports a bare
`:remaining` producer; it does not grant a reader to the declaring graph.

**Inside a typed finish guard or compute**, a source argument is a reader
for the duration of that call. Normal Ruby controls demand:

```ruby
finish :idle do |stock:|
  stock.requested.zero? || stock.remaining.zero?
end
finish :checked, inputs: { count: stock.remaining }
```

Here a zero request skips the provider. Otherwise the guard reads once;
if the result needs the count, its planned fact reuses the admitted value.
For names colliding with Ruby methods use `stock[:remaining]` syntax.
Readers expire before the payload runs, even on exceptions. Pass the source
port to a child, or a field to a result, never the reader itself.

`describe` lists fields, facts and `execution_plan[:readers]` by node. It
does not infer calls from block bodies. Explain and execution reports
show actual `reads` on the calling node, e.g.
`[{ path: [:stock, :remaining], origin: :read }]`. An empty list means
the callable ran without reading a fact. Accessing ordinary fields does
not add a read. A skipped node records no reads.

The adapter owns snapshot consistency. A binding is for sequential, inline
use. It shares admitted values (including nil and zero) or failures between
consumers until closed; a new bind starts empty. Block exit closes it.
Ordinary inputs and binding identity are checked before stepping. Reader
calls and planned facts use the same admission and cache. No eager fallback
for unplannable graphs. No provider values in reports.
See [source snapshots](spec/igniter/contracts/source_snapshot_spec.rb),
[reader specs](spec/igniter/contracts/source_reader_spec.rb),
[source ports](spec/igniter/contracts/unified_source_ports_spec.rb)
and [binding lifecycle](spec/igniter/contracts/typed_source_spec.rb).

### Typed references and projections

**Ruby callables.** Use `inputs:` instead of `depends_on:` when the arguments
need different names or only part of a record. The map is complete; omitted
keys are never inferred. An empty map passes no graph values.

```ruby
class Schedule < Igniter::Record
  field :start_at, Time
end

visit_end = ->(at:, minutes:) { at + minutes * 60 }
plan = Igniter::Contracts.compile do
  schedule = input :schedule, Schedule
  input :duration, Integer
  compute :ends, returns: Time, call: visit_end,
          inputs: { at: schedule.start_at, minutes: :duration }
  output :ends, Time
end

plan.describe.dig(:bindings, :ends, :inputs) # => { at: [:schedule, :start_at], minutes: :duration }
```

The compiler checks the source paths against the declared types and the map
keys against the Ruby signature. A plain Ruby keyword has no declared target
type. Use a typed child when both ends must promise a type. A block accepts
the same map. Only unique root ports become dependencies; `rejects:` still
injects `evidence:` separately. Reports retain paths even for skipped calls.

**Child contracts.**
Bind a child input directly to an admitted record field. The public selection
allows duplicates; Pricing requires sorted, distinct services. An empty list
is sorted and distinct.

```ruby
require "igniter/extensions/contracts"

class NormalizedServices < Igniter::Collection
  base Igniter::List[Symbol]
  must(:sorted_unique) { |ids| ids.each_cons(2).all? { |left, right| left < right } }
end

class SearchCriteria < Igniter::Record
  field :services, NormalizedServices
end

class VisitPricing < Igniter::Contract
  define do
    input :services, NormalizedServices

    compute :price, returns: Integer do |services:|
      5000 + services.sum { |id| { washer: 3000, dryer: 2000 }.fetch(id) }
    end

    output :price, Integer
  end
end

env = Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack)
plan = env.compile do
  input :services, Igniter::List[Symbol]

  criteria = compute :criteria, returns: SearchCriteria do |services:|
    { services: services.uniq.sort }
  end

  compute(:quote, VisitPricing, services: criteria.services)
  output :quote, Integer
end

plan.describe.dig(:bindings, :quote, :inputs) # => { services: [:criteria, :services] }
run = env.execute(plan, inputs: { services: %i[dryer washer dryer] })
run.output(:quote) # => 10000
NormalizedServices.check(%i[washer washer]).violation.rule # => :sorted_unique
```

Replacing `criteria.services` with `:services` fails compilation with
`:port_type_mismatch`, even if a particular input happens to be sorted.
Calling VisitPricing directly with an array checks the rule at entry.

Typed `input` and `compute` return immutable references local to one graph.
`criteria.services` and `port(:criteria)[:services]` compile to the same edge.
Use brackets for a name that collides with a reference method, e.g. `[:path]`.
Inside a Ruby computation, a `|criteria:|` parameter is the actual record;
capturing a definition-time reference is not a way to read a runtime value.

The dependency is the root producer. Following declared record fields adds
no execution step and reuses the admitted value without calling readers or
running rules again. Bind lists and options whole. Variant payloads require
a preceding structural exit on that producer.

### Typed outcomes and variant narrowing

With `FlowControlPack`, one variant can describe the public result of every
exit. Here Coverage is an input; a child contract returning the same variant
works identically.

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
what actually ran. See [Reactive Finish & Execution Segments](docs/reactive-finish.md).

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

### Multiple routes to one outcome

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

For this [call scope example](spec/igniter/contracts/multiple_routes_spec.rb),
`graph.describe.dig(:outcomes, :result, :outside_call_scope, :via)` lists
`[:marketing_refused, :no_call_center_candidates, :no_visible_locations]`.
A case with one route keeps its single symbol. For an accepted call with
two locations and none visible, `run.explain.dig(:outcomes, :result, :via)`
is just `:no_visible_locations`, the actual `run.finished_by`. Neither
inspection runs a guard.

## Ergonomics

You can still work directly with `Kernel` and `Profile`, but the public facade
now gives two equal authoring paths.

For the low-level embedded kernel API, compile or run a block directly:

```ruby
environment = Igniter::Contracts.with

result = environment.run(inputs: {}) do
  const :tax_rate, 0.2
  output :tax_rate
end
```

For app code and human-edited contract files, use the class DSL:

```ruby
class PriceContract < Igniter::Contract
  define do
    input :order_total, type: :numeric
    input :country, type: :string

    compute :gross_total, depends_on: %i[order_total country] do |order_total:, country:|
      order_total * (country == "UA" ? 1.2 : 1.0)
    end

    output :gross_total
  end
end

contract = PriceContract.new(order_total: 100, country: "UA")
contract.result.gross_total
contract.update_inputs(order_total: 150)
contract.output(:gross_total)
```

The baseline compiler checks all declared dependencies, even on branches that
could be skipped. A `dependency_cycle` finding names the first cycle in dependency
order (e.g. `total -> tax -> total`), excluding callers outside the loop.
This check does not reorder operations or require `FlowControlPack`.

Unknown executor, effect and DSL keyword errors indicate missing registrations.
A `KeyError` raised inside a registered handler or compute block propagates unchanged.

Compute nodes may also use `call:` for service objects or callable classes:

```ruby
compute :gross_total, depends_on: %i[order_total country], call: Pricing::GrossTotal
```

Contractable services expose a small service protocol to compute nodes:

```ruby
class BodyBatteryScorer
  include Igniter::Contracts::Contractable

  contractable :call do
    role :migration_candidate
    stage :shadowed
    meta :domain, :wellness
    input :sleep_hours
    input :training_minutes
    output :score
  end

  def call(sleep_hours:, training_minutes:)
    sleep_score = observe(:sleep_score) { [[sleep_hours / 8.0, 1.0].min * 40, 0].max }
    training_score = observe(:training_score) { training_minutes <= 45 ? 10 : 2 }

    success(score: [[45 + sleep_score + training_score, 100].min, 0].max.round)
  end
end

compute :body_battery,
        depends_on: %i[sleep_hours training_minutes],
        using: BodyBatteryScorer
```

`using:` returns a normalized payload with `outputs`, `observations`, `error`,
and `success`. The service owns its internal implementation; Igniter owns the
graph boundary and result protocol.

Declared `input` and `output` names are validated at the protocol boundary.
Missing inputs or missing declared outputs return a failure payload instead of
raising through the caller. Extra outputs are allowed for now, which keeps
contractable services useful during migration and discovery.

`role`, `stage`, and `meta` travel in result metadata. Host layers such as
`igniter-embed` can use those fields as defaults for observation and migration
wrappers.

Use `output:` when the graph should expose one named service output as the
compute value:

```ruby
compute :score,
        depends_on: %i[sleep_hours training_minutes],
        using: BodyBatteryScorer,
        output: :score
```

Additional helpers:

- `Igniter::Contracts.build_kernel(*packs)`
- `Igniter::Contracts.build_profile(*packs)`
- `Igniter::Contracts.with(*packs)`

## Contract semantics

`describe` compiles the definition without supplying input values or running
node handlers. Declare purpose once, bind each rule to a local node, and
describe possible return codes on the output that carries them.

```ruby
class VisitSearch < Igniter::Contract
  self.profile = Igniter::Contracts.build_profile(Igniter::Contracts::FlowControlPack)

  define do
    purpose "Check whether a visit can be offered without reserving it."
    rule :future, "Only starts strictly after the requested time count.", observe: :count

    input :starts
    input :at
    compute(:future, depends_on: %i[starts at]) { |starts:, at:| starts.select { |time| time > at } }
    finish(:empty, depends_on: :future) { |future:| { state: :unavailable } if future.empty? }
    const :state, :ready

    output :state do
      outcome :unavailable, "No future start remains.", via: :empty
      outcome :ready, "A future start exists."
    end
  end
end

VisitSearch.describe.dig(:outcomes, :state, :unavailable, :via) # => :empty
```

Use `ContractClass.describe` or `compiled_graph.describe` for a JSON-ready
projection: declared text, input/output names, and child graphs keyed by
composition node. Only the class entrypoint adds the contract name. Unlike
a raw graph dump, this omits implementation objects and input values.

Compilation checks rule targets and optional `via:` references to local
`finish` nodes. Descriptions are not validators: test actual return codes
and paths against them. The DSL is ordinary Ruby evaluated at compile time;
keep the definition itself free of side effects.

## Explain a completed run

```ruby
run = VisitSearch.execute(starts: [9, 10], at: 10)
info = run.explain
info[:outcomes][:state] # => { code: :unavailable, status: :matched, description: "No future start remains." }
info[:finished_by]      # => :empty
info[:steps].first      # => { node: :future, kind: :compute, status: :done, rule: "...", count: 0 }
info[:skipped]          # => [:state] (the const node; the exit supplied the output)
```

The inline executor captures a frozen explanation for each completed run.
Reading it again does not compile, execute, query or call the definition.
An instance's `explain` refers to its latest run. Other executors without a
recorded explanation return nil; a failed invocation still raises.

- A rule on a completed node documents its intent, not proof that a predicate
  passed. The steps omit output declarations and unannotated inputs.
  `finish` records `:pass` (continue) or `:return` (taken).
- Only `observe: :count` opts into recording collection length. This reads
  built-in Array/Hash storage at the node boundary; there is no enumeration
  or application callback. An absent count is not zero.
- A declared code must match the actual exit to receive its description.
  `:undeclared` omits the raw value; `:exit_mismatch` reports the expected exit.
  Explanations contain public declarations and node names, not input or output
  payloads. Keep secrets out of names and descriptions.
- ComposePack forwards the nested explanation before selecting an output.
  A runtime handler decorator must forward the block to preserve this evidence.
  No child explanation is inferred from a static plan.

## Observe an inline run

Use `observer:` for live progress, including failed runs. Use `run.explain`
for the business decisions and skipped steps of a completed run. Neither
requires replaying a handler or changing the compiled graph.

```ruby
require "igniter-contracts"

events = []
run = Igniter::Contracts.with.run(inputs: { fee: 5 }, observer: events.method(:<<)) do
  input :fee, Integer
  compute(:price, returns: Integer) { |fee:| fee * 2 }
  output :price, Integer
end

run.output(:price) # => 10
events[3] # => { node: :price, kind: :compute, path: [:price], status: :completed }
```

- Each executed operation (including input and output) emits `:started`, then
  `:completed` **after** admission and storage, or `:failed` with
  `failure: :admission` or `:execution`. The original error still raises.
  Invalid typed inputs fail before the first event. Skipped nodes emit nothing.
- A completed `finish` adds `decision: :pass` or `:return`. Local ComposePack
  children extend the path, e.g. `[:pricing, :price]`. Custom invokers are
  opaque. Use both kind and path: a compute and its output can share a name.
- A planned finish starts before the match. Its selected payload runs between
  that start and completion, retaining each producer's own path. A failing
  producer and the enclosing finish both emit `:failed`, never `:return`.
- The callable receives a frozen hash with a frozen path, no values or
  exception text. Delivery is synchronous; listener `StandardError`s are
  ignored. Do not rely on a listener to authorize or persist business work.

Pass the listener per invocation, including on `MyContract.execute`, `.call`
or `instance.update_inputs`. It is not retained for later updates. Supply a
business input named `observer` in the positional hash, e.g.
`MyContract.execute({ observer: value }, observer: listener)`.

## Execution report

`execution_report` **runs the graph once**, including effects. Use it instead
of `execute` for diagnostics, not as a follow-up call. Reading a report or
serializing `report.to_h` never calls a handler. For a business result and
the original raising behavior, keep using `execute` with an optional observer.

```ruby
require "igniter-contracts"

class VisitQuote < Igniter::Contract
  define do
    input :fee, Integer
    compute(:price, returns: Integer) { |fee:| fee if fee.positive? }
    output :price, Integer
  end
end

report = VisitQuote.execution_report(fee: 0)
report.failure?                       # => true
report.failure[:path]                 # => [:price]
report.failure.dig(:violation, :code) # => :wrong_type
report.plan.map { |row| row[:status] } # => [:completed, :failed, :not_run]
```

For a compiled graph, use `env.execution_report(graph, inputs: ...)`. A
normal return (including a negative business outcome) is `:completed`.
Execution `StandardError`s become `:failed`; contract compilation still raises.

- `plan` lists operations in compiled graph order with their actual status.
  Match to `trace` by path **and** kind. A taken exit marks bypassed nodes
  `:skipped` even when declared before it and its output declarations
  `:via_finish`. Unreached work after failure is `:not_run`. Custom invoker
  internals are `:unobserved`.
- `trace` is the ordered observer stream. `explain` is the same explanation
  as on a successful run, or the completed prefix plus a failed step in
  each interrupted scope. It is nil if input admission prevented execution.
- `failure` identifies the first failure, not the last enclosing compose.
  A type violation has its own finer field/index path. No raw inputs, outputs,
  exception messages or backtraces are included. Names, descriptions and
  explanatory metadata supplied by extensions must be public.

This is separate from the optional `ExecutionReportPack` diagnostics section,
which reads a completed result and includes its output values. A failed
effect does **not** prove that a write was rolled back. Never infer a retry.

## Decision evidence

Declare a closed vocabulary on the compute that owns a filter. The block
or `call:` object receives a per-invocation `evidence:` keyword. A rejection
increments one counter and returns nil, suitable for `select` or `filter_map`.

```ruby
run = Igniter::Contracts.with.run(inputs: { starts: [8, 9, 11], at: 9 }) do
  input :starts
  input :at
  rule :future, "Use future starts only.", observe: :count
  compute :future, depends_on: %i[starts at],
          rejects: { not_future: "Start is not in the future." } do |starts:, at:, evidence:|
    starts.select { |start| start > at || evidence.reject(:not_future) }
  end
  output :future
end

run.output(:future) # => [11]
run.explain[:steps].first[:rejections]
# => { not_future: { count: 2, description: "Start is not in the future." } }
```

`describe[:rejections]` lists possible codes by node. Inline explanations
contain only observed codes, their declared labels and counts. An empty
map means no rejections were reported by that compute; a skipped node
has no step. There is no second pass over candidates. The algorithm owns
the unit and precedence: one call per rejected item if counting items.
Do not pass candidate values or generated labels. Undeclared codes raise,
and `evidence` cannot also be a dependency of an instrumented compute.

## Early completion (inline)

Install `FlowControlPack` to return a normal result without running the rest
of the current graph. For a single variant result, see
[typed outcomes](#typed-outcomes-and-variant-narrowing). The raw form below
returns a hash of replacement outputs or `nil`:

```ruby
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

## Verification

Use focused package specs and runnable examples as the current proof path:

```bash
bundle exec rspec packages/igniter-contracts/spec spec/current
ruby examples/run.rb smoke
```

Focused contracts/lang checks:

```bash
ruby examples/run.rb run contracts/class_pricing
ruby examples/run.rb run contracts/class_callable
ruby examples/run.rb run contracts/embed_class_registration
ruby examples/run.rb run contracts/contractable_shadow
ruby examples/run.rb run contracts/step_result
ruby examples/run.rb run contracts/lang_foundation
```

For narrow changes, run RuboCop on the changed files. Full-project RuboCop
currently includes pre-existing archived/research offenses, so changed-file
lint is the practical gate for focused package slices; this is a caveat, not a
quality target.

## Igniter Lang Foundation

`require "igniter/lang"` loads a small contracts-facing Lang namespace.
Currently this is an additive reference surface over the existing contracts
runtime:

- `Igniter::Lang.ruby_backend` wraps current compile, execute, diagnose, and
  verify APIs.
- `History`, `BiHistory`, `OLAPPoint`, and `Forecast` are immutable
  definition-time descriptors that can be attached as operation metadata.
- `VerificationReport` is read-only and follows current compilation findings.
  Its `metadata` hash can carry generic report-only sections such as
  `diagnostics`, `receipts`, `model_validity_reports`,
  `scenario_comparison_reports`, and `review_receipts`.
- `MetadataManifest` reports declared `type:`, `return_type:`, `deadline:`,
  and `wcet:` metadata.
- `DiagnosticPayload` is a generic report-only carrier for metadata-only
  diagnostic hashes from projection, pipeline, availability, or future
  operation profiles. It includes a redaction policy and rejects raw refs in v0.
- `ReceiptPayload` is a generic report-only carrier for metadata-only receipts
  such as request, execution, idempotency, or external bridge receipt shapes.
  It includes the same redaction defaults and does not authorize execution.
- `SchemaCompatibilityDiagnostic` is an immutable report-only compatibility
  value object with required evidence links and an optional single-hop
  `migration_profile`.

Metadata manifest fields are declared, not enforced. `return_type`, `deadline`,
and `wcet` appear in reports with `enforced: false`; they do not add runtime
checks, warnings, deadline monitoring, or `ExecutionResult` changes.
Verification metadata carrier sections are opaque serializable hashes. When
present, they require an explicit `redaction_policy`, force
`raw_ref_export: false`, reject raw refs, and produce a `carrier_manifest` with
section counts, profile names, and report-only enforcement flags. Future opaque
sections can be carried under `metadata[:custom_sections]`; OSINT-style
profiles and future compiler-pipeline proof profiles remain metadata-only
custom sections rather than public package API, including separated compiler
pass reports.
Generic diagnostic payloads are serialized through `VerificationReport` as
`diagnostic_payloads`; generic receipt payloads use `receipt_payloads`. Neither
surface authorizes package adapters, real data export, provider bridges,
operation execution, readiness checks, Ledger integration, or runtime
enforcement.
Schema compatibility diagnostics follow the same boundary:
`report_only: true`, `runtime_enforced: false`, and no migration execution.
The optional migration profile only serializes evidence, including blocked
OOF-MR3 wrong-fingerprint cases.

Try the compact proof:

```bash
ruby examples/contracts/lang_foundation.rb
```

See [Igniter Lang Foundation](../../docs/guide/igniter-lang-foundation.md) for
the short guide.

This is not a compatibility promise for the next Igniter-Lang compiler release.
Until Igniter-Lang provides a stable release-candidate export fixture, Ruby
should treat compiler POC material as redacted report-only evidence payloads,
not executable language semantics.
