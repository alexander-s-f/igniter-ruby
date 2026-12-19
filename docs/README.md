# Working on Igniter Ruby

For usage, start with the [runnable search](../README.md#try-a-decision)
and [contract guides](../packages/igniter-contracts/README.md). For other
subsystems see the [package map](../packages/README.md).

## Follow one contract through the code

Under [lib/igniter/contracts](../packages/igniter-contracts/lib/igniter/contracts/),
`contract.rb` is the class DSL, `environment.rb` the block API and
`assembly/` registers packs and hooks. Both APIs compile and run the
same graph. In [execution/](../packages/igniter-contracts/lib/igniter/contracts/execution/):

| Start at | Follow into | Look for |
| --- | --- | --- |
| `builder.rb` → `operation.rb` | `definition/` | Port references, callable signatures, output scopes and declared semantics |
| `compiler.rb` → `compiled_graph.rb` | `planning/` | Source projections, type checks, narrowing and execution segments |
| `runtime.rb` | `runtime/` | Input admission, scoped readers, per-run state and observers |
| Pack registrations in `assembly/` | `handlers/` | Normalizers, validators and handlers for baseline operations and optional packs |
| `describe`, `explain`, `execution_report` | `compiled_graph.rb`, `reports/` | Planned vs observed work, diagnostics and failures |

These directories group files, not Ruby namespaces. Keep the explicit
[loader](../packages/igniter-contracts/lib/igniter/contracts/execution.rb)
in sync with moves. The [boundary specs](../packages/igniter-contracts/spec/igniter/contracts/layer_boundaries_spec.rb)
check dependencies on Assembly, including nested execution files.

For a source, distinguish three lifetimes:

1. [Schema](../packages/igniter-contracts/lib/igniter/contracts/source.rb):
   declared fields and facts. [Types](../packages/igniter-contracts/lib/igniter/contracts/types/)
   validate values and build the shared description catalog.
2. [Binding](../packages/igniter-contracts/lib/igniter/contracts/source/binding.rb):
   captured fields and cached facts or failures across sequential runs.
3. [Reader](../packages/igniter-contracts/lib/igniter/contracts/execution/runtime/source_reads.rb):
   one Ruby guard or compute call. A child receives the binding, not the reader.

## Check a change

From the checkout root, after `bundle install`:

```sh
bundle exec rspec packages/igniter-contracts/spec
bundle exec rake architecture
bundle exec rake spec
```

The [Rakefile](../Rakefile) defines the active suite: [umbrella specs](../spec/current/)
and selected package suites, including Ledger Client but not Ledger or
Durable Model. Run `bundle exec rake examples` for the standalone
[business cases](../examples/README.md). The default suite checks the
catalog, CLI, unbundled scripts and contract behavior.
[Other focused specs](../spec/igniter/) and the [legacy archive](../spec/archive/legacy/)
are outside that default.

The [Ruby Lang bridge](../packages/igniter-contracts/docs/lang.md) describes
report metadata; it does not define the Igniter-Lang grammar or compiler.
