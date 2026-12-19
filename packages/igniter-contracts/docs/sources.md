# Source snapshots

Enable `Igniter::Contracts::SourcePack` alongside `FlowControlPack` in a
typed graph with planned finishes. A source can combine ordinary `field`
values with lazy `fact` reads. Its provider implements a zero-argument
method per fact; fields are never fetched from that provider.

```ruby
require "igniter-contracts"

class Inventory < Igniter::Source
  field :requested, Integer
  fact :remaining, Integer
end

class AvailabilityResult < Igniter::Variant
  case_of :idle, "Nothing requested."
  case_of :checked, "Inventory checked.", count: Integer
end

class Availability < Igniter::Contract
  self.profile = Igniter::Contracts.build_profile(
    Igniter::Contracts::SourcePack, Igniter::Contracts::FlowControlPack
  )

  define do
    stock = input :stock, Inventory
    output :result, AvailabilityResult do
      finish(:idle) { |stock:| stock.requested.zero? }
      finish :checked, inputs: { count: stock.remaining }
    end
  end
end

snapshot = Struct.new(:remaining).new(7).freeze
Inventory.bind(snapshot, requested: 2) do |stock|
  first = Availability.execute(stock:)
  first.output(:result).count # => 7
  first.explain.dig(:ports, :nodes, :"stock.remaining") # => :read

  second = Availability.execute(stock:)
  second.explain.dig(:ports, :nodes, :"stock.remaining") # => :reused
end
```

## Fields and projections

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

## Conditional reads

Inside a typed finish guard or compute, a source argument is a reader
for the duration of that call. Ruby short-circuiting controls demand.
For example, replace the two finishes above with:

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

## Evidence and lifetime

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
See [source snapshots](../spec/igniter/contracts/source_snapshot_spec.rb),
[reader specs](../spec/igniter/contracts/source_reader_spec.rb),
[source ports](../spec/igniter/contracts/unified_source_ports_spec.rb)
and [binding lifecycle](../spec/igniter/contracts/typed_source_spec.rb).
