# Four decisions from a field service business

Run from the framework checkout with Ruby 3.1+. All scripts use local
packages and synthetic inputs. No Spark, Rails, database, queue service or
installed Igniter gem. These are teaching examples, not production adapters.

```sh
ruby examples/run.rb list
ruby examples/run.rb run contracts/basic_pricing
ruby examples/run.rb smoke
```

Each file is also a standalone program. Read its `define` block for the
decision and the last few lines for example inputs. Requiring a file
defines its contract without executing the demo.

| Question | Contract | Change one fact |
| --- | --- | --- |
| Free, unspecified or invalid? | [BasicPricing](contracts/basic_pricing.rb) · ordered finishes | With explicit cents `"0"`, the decimal field is ignored. With `"01"`, the cents field is invalid even if the decimal field is valid. |
| Where is there no backup provider? | [ZipCoverage](contracts/zip_coverage.rb) · lists, map, nested records | Duplicate a company/ZIP pair: totals must not change. A measured company with no rows stays in the report. |
| Has the technician's day reopened? | [TechnicianDay](contracts/technician_day.rb) · typed child and parent | A free slot after saturation means `reopened`; after a closed day it means `state_changed`. |
| Should a failed Telegram attempt trigger an SMS fallback? | [SmsFallback](contracts/sms_fallback.rb) · decision and typed command | Build the command without queuing. Repeat the same command after losing its receipt. |

## Follow a refusal

In `irb` from the repository root:

```ruby
require "./examples/contracts/basic_pricing"

pricing = IgniterExamples::BasicPricing
pricing.describe.dig(:outcomes, :price, :invalid, :via) # => [:invalid_cents, :invalid_amount]
run = pricing.execute(cents: nil, major_units: "9.999")
run.output(:price).tag  # => :invalid
run.finished_by         # => :invalid_amount
run.explain[:skipped]   # => [:value, :priced]
```

An invalid form value is a business outcome. Passing a Float to a text
port instead fails input admission. The graph materializes integer cents
only for a valid price.

## What the graph does not guarantee

- Coverage concerns **one** campaign and trade. The member list adds
  measured zeros; it does not filter companies observed in the rows.
- Capacity assumes ordered observations of the same technician and day.
  `nil` slots signal incomplete evidence, `[]` a known empty day. The host
  validates identity and time before comparing observations.
- `SmsFallback` returns a refusal or a command. Only
  [`runtime.perform(command)`](../packages/igniter-contracts/docs/invocations.md)
  calls the adapter. The [lost-reply spec](../spec/current/contract_examples_spec.rb)
  shows why a missing receipt does not mean the job is absent. The queue
  deduplicates by notice, transport, target and sequence, not the graph.

The [catalog](catalog.rb) is the runner's allowlist. For a new example,
add a standalone script under `contracts/`, its expected console lines
and a behavioral spec. Run `bundle exec rake spec` from the root.
