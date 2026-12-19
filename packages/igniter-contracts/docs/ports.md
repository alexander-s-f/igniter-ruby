# Typed ports

A positional type on an input or output, or `returns:` on a Ruby computation,
opts the graph into checked ports. Declare every input, compute result and
public output. Existing `type:` metadata alone does not opt in.

The examples that compose contracts also require `igniter-extensions`.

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
arguments, except for the [collection/dictionary-to-base rule](values.md#collection-refinements). Two different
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

The baseline compiler checks all declared dependencies, even on branches that
could be skipped. A `dependency_cycle` finding names the first cycle in dependency
order (e.g. `total -> tax -> total`), excluding callers outside the loop.
This check does not reorder operations or require `FlowControlPack`.

Unknown executor, effect and DSL keyword errors indicate missing registrations.
A `KeyError` raised inside a registered handler or compute block propagates unchanged.

## Typed references and projections

**Ruby callables.** Use `inputs:` instead of `depends_on:` when the arguments
need different names or only part of a record. The map is complete; omitted
keys are never inferred. An empty map passes no graph values.

```ruby
require "igniter-contracts"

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
