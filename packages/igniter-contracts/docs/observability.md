# Inspect a contract and its execution

Choose the API by when you need the answer. `describe` inspects the graph;
`observer:` follows one invocation; `explain` reads the recorded result.
`execution_report` runs a **new invocation** and captures failures.

## Contract semantics

`describe` compiles the definition without supplying input values or running
node handlers. Declare purpose once, bind each rule to a local node, and
describe possible return codes on the output that carries them.

```ruby
require "igniter-contracts"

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
require "igniter-contracts"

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
