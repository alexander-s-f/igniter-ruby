# igniter-contracts

Define a graph once and run it with ordinary Ruby values. The kernel has no
dependency on Rails, a database or other Igniter packages. Load it with
`require "igniter-contracts"` or `require "igniter/contracts"`.

## First contract

```ruby
require "igniter-contracts"

class Quote < Igniter::Contract
  define do
    input :fee, Integer
    compute(:price, returns: Integer) { |fee:| fee * 2 }
    output :price, Integer
  end
end

Quote.describe.dig(:ports, :inputs) # => { fee: "Integer" }
run = Quote.execute(fee: 500)
run.output(:price) # => 1000
```

Use `Quote.new(fee: 500)` for an instance with `result.price` and
`update_inputs(fee: 700)`. Each update executes again. For a one-off graph,
`Igniter::Contracts.with.run(inputs: ...) { ... }` accepts the same DSL.
Use `build_profile(*packs)` on `Igniter::Contracts` for a class profile,
or `Igniter::Contracts.with(*packs)` for a block environment.

## Guides

| I want to… | Start with |
| --- | --- |
| Define a valid value | [Scalars, records, variants, lists and maps](docs/values.md) |
| Bind a Ruby method or another contract | [Typed ports and projections](docs/ports.md) |
| Reuse a snapshot without eager I/O | [Sources, fields and lazy facts](docs/sources.md) |
| Separate a decision from its effect | [Build, bind, call, execute and perform](docs/invocations.md) |
| Return a business outcome | [Ordered finishes and narrowing](docs/outcomes.md) |
| Understand which work runs | [Execution segments](docs/reactive-finish.md) |
| Explain a result or inspect a failure | [Semantics, observers and reports](docs/observability.md) |
| Inspect language metadata | [Ruby Lang bridge](docs/lang.md) |

## Existing Ruby services

Use `call:` for an ordinary callable. For a service that also declares
inputs, outputs and observations, use `Igniter::Contracts::Contractable`
with `using:`. For example:

```ruby
require "igniter-contracts"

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

run = Igniter::Contracts.with.run(inputs: { sleep_hours: 8, training_minutes: 30 }) do
  input :sleep_hours
  input :training_minutes
  compute :body_battery, depends_on: %i[sleep_hours training_minutes], using: BodyBatteryScorer
  output :body_battery
end

run.output(:body_battery).fetch(:outputs) # => { score: 95 }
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

## Verification

From the framework root, run `bundle exec rspec packages/igniter-contracts/spec`.
See the [class DSL](spec/igniter/contracts/contract_class_spec.rb),
[service protocol](spec/igniter/contracts/contractable_spec.rb) and
[snapshot specs](spec/igniter/contracts/source_snapshot_spec.rb) for
executable cases.
