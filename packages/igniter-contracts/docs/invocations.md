# Prepare a decision, perform a command

Use a contract to decide, a source to share a snapshot, and an effect to
describe one operation that an adapter can perform. They share typed ports;
they do not all need the same verbs.

| Verb | Example | What happens |
| --- | --- | --- |
| `build` / `build!` | `Quote.build!(fee: 500)` or `PlanSmsFallback.build!(...)` | Validate inputs. Return an admission / the admitted request or command. No graph steps or adapter calls. |
| `bind` | `Search.bind(snapshot, zip: "10001")` | Own a snapshot and a cache of lazy reads until close. |
| `bind` | `runtime.bind(PlanSmsFallback, queue)` | Register one adapter for this effect type in this environment. No dispatch. |
| `call` | `Quote.call(fee: 500).result.price` | Run now. The contract instance also supports `update_inputs`, which runs again. |
| `execute` | `Quote.execute(fee: 500)` or `runtime.execute(request)` | Run now. Inspect the resulting outputs and decision trail. |
| `perform` | `runtime.perform(command)` | Enter the bound adapter once and check its receipt. |

## Contract request

Using [Quote](../README.md#first-contract):

```ruby
runtime = Igniter::Contracts.with
request = Quote.build!(fee: 500)
request.describe[:ports]  # definition, not values
run = runtime.execute(request)
run.output(:price)        # => 1000
run.explain               # no replay
```

A request pins its compiled graph, profile and admitted values, not its result.
Executing it twice runs twice without repeating input refinements. A borrowed
[source binding](sources.md) is checked again for liveness. Build does not
read its facts or extend its lifetime. The request is for local use, not a
serialized job. The environment still supplies the profile for raw compiled
graphs. Use `build` to inspect a violation; `build!` raises on invalid input.

Prepared requests support typed value graphs, including nested contracts and
linear early returns. Legacy inline `effect` nodes and custom invokers are
excluded. Ordinary Ruby callables remain responsible for their own behavior:
Igniter does not sandbox them. The existing symbol-based `apply_effect`
registry does not bind typed commands.

## Effect command

Run this from a Framework checkout:

```ruby
require "./examples/contracts/sms_fallback"

runtime = Igniter::Contracts.with
queue = IgniterExamples::MemoryQueue.new
runtime.bind(IgniterExamples::PlanSmsFallback, queue)

notice = { notification_id: 7, employee_id: 4, recipient_type: :technician, contacts: [:phone] }
attempt = { id: 21, notification_id: 7, sequence: 1, transport: :telegram, target_slot: :employee, status: :failed }
request = IgniterExamples::SmsFallback.build!(notice:, attempt:)
decision = runtime.execute(request).output(:decision)
queue.jobs.size # => 0

if decision.tag == :request_sms
  result = runtime.perform(decision.command)
  result.status      # => :completed
  result.receipt.tag # => :created
  result.report      # no command fields, raw receipt or exception message
end
```

The [effect declaration](../../../examples/contracts/sms_fallback.rb) owns the
command record and its one record or variant receipt. Use `command_type` in a
graph just like a record type. A Ruby producer may return a hash; admission
constructs the command on the selected route. Its definition is discoverable
through `describe` before binding an adapter.

Only `perform` dispatches a typed command. Binding is **not** authorization.
The host must check permissions and current facts. An adapter implements
`call(command:)` and returns a receipt or its raw fields.

- Missing binding or wrong command: error before dispatch.
- Valid receipt, even `:rejected`: `:completed` means the answer is known,
  not that an SMS was sent.
- Adapter exception or invalid receipt: `:indeterminate`, no receipt.
  Inspect `report[:failure][:phase]` (`:adapter` or `:receipt`). There is no
  automatic retry or guarantee of rollback. A second `perform` is a new
  attempt; deduplication belongs to the adapter.
