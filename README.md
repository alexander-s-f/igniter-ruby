# Igniter for Ruby

Describe a business decision as a graph of typed inputs, Ruby computations
and named outcomes. Inspect the graph before execution, then explain a
specific result without running the code again.

This repository is the **pre-v1 Ruby framework**. Its API can change. The
examples target this checkout, not necessarily a published gem. Igniter-Lang
is a separate project.

## Try a decision

From the repository root, run `bundle install`, then paste this into
`bundle exec irb` or save it as a script and run it with `bundle exec ruby`.
Only [igniter-contracts](packages/igniter-contracts/README.md) is required
by the example. No application, database or network is needed at runtime.

```ruby
require "igniter-contracts"

class Search < Igniter::Source
  field :zip, String
  fact :starts, Igniter::List[Integer]
end

class Result < Igniter::Variant
  case_of :invalid_zip, "Enter a five-digit ZIP."
  case_of :no_slots, "No visits available."
  case_of :available, "Choose a visit.", starts: Igniter::NonEmptyList[Integer]
end

class Availability < Igniter::Contract
  self.profile = Igniter::Contracts.build_profile(
    Igniter::Contracts::SourcePack, Igniter::Contracts::FlowControlPack
  )

  define do
    search = input :search, Search

    output :result, Result do
      finish(:invalid_zip) { |search:| !search.zip.match?(/\A[0-9]{5}\z/) }
      finish(:no_slots) { |search:| search.starts.empty? }
      finish :available, inputs: { starts: search.starts }
    end
  end
end

schedule = Struct.new(:starts).new([10, 12].freeze).freeze
Search.bind(schedule, zip: "10001") do |search|
  run = Availability.execute(search:)
  p run.output(:result).to_h # => { tag: :available, starts: [10, 12] }
  p run.finished_by          # => :available
end
```

Try `zip: "100010"`: the first finish returns `:invalid_zip` without
reading the schedule. With a valid ZIP, the guard and the result share one
read of `starts`. The adapter supplies the stable schedule; the binding owns
the cache and closes at the end of the block.

- **Before a run:** `Availability.describe` lists types, routes and planned work.
- **After a run:** inspect `run.explain` inside the block. It contains the
  decision trail, not a copy of the inputs.
- **To diagnose a failure:** choose `Availability.execution_report(search:)`
  **instead of** `execute`. It runs the graph, including any effects.

## Business examples

From this checkout, run `ruby examples/run.rb list` or
`ruby examples/run.rb smoke`. The [four examples](examples/README.md)
cover exact prices, ZIP overlap, technician capacity and a retry with
an in-memory queue. They need neither a Spark checkout nor a running service.

## Where next?

- [Contracts](packages/igniter-contracts/README.md) — write a contract, compose
  graphs and inspect results.
- [Invocation](packages/igniter-contracts/docs/invocations.md) — prepare a
  typed request, decide without dispatch and perform a command explicitly.
- [Embed](packages/igniter-embed/README.md) — compare a candidate with an
  existing application while keeping the original response authoritative.
- [Package map](packages/README.md) — choose a package and check what the
  umbrella gem includes.
- [Contributor guide](docs/README.md) — navigate the implementation and run
  the checks. Package availability is not a production guarantee.
