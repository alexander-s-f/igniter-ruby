# Ruby packages

Start with [Contracts](igniter-contracts/README.md) for standalone Ruby.
Use [Embed](igniter-embed/README.md) to introduce a contract alongside an
existing service. The host still owns transactions and production responses.

## What the umbrella includes

[The gemspec](../igniter.gemspec) lists the files shipped by `igniter`.
[The entrypoint](../lib/igniter.rb) is narrower: a bundled package need
not load on `require "igniter"`. For a single package use the entrypoint
in its README.

| Package | Responsibility |
| --- | --- |
| [Contracts](igniter-contracts/README.md) | Types, graph DSL, compiler, execution and explanations |
| [Extensions](igniter-extensions/README.md) | Optional packs, including child graph composition |
| [Embed](igniter-embed/README.md) | Host registration, observation and shadow comparisons |
| [Application](igniter-application/README.md) | Manifests, providers, services and lifecycle |
| [Web](igniter-web/README.md) | Operator views, streams, approvals and mounts |
| [AI](igniter-ai/README.md) | Provider registration and AI calls |
| [Agents](igniter-agents/README.md) | Turns, state, traces and approvals |
| [MCP adapter](igniter-mcp-adapter/README.md) | Tool and introspection transport |
| [Cluster](igniter-cluster/README.md) | Peer capabilities, routing and failover experiments |
| [Hub](igniter-hub/README.md) | Synchronization across peers |

## Separate from the umbrella

| Package | Responsibility |
| --- | --- |
| [Ledger](igniter-ledger/README.md) | Experimental storage, history, replay, changefeeds and protocol |
| [Ledger Client](igniter-ledger-client/README.md) | Requests, responses and transports without embedding the store |
| [Durable Model](igniter-durable-model/README.md) | Application-facing records and histories backed by Ledger |

These groups describe the current checkout, not which versions have been
released. See the [changelog](../CHANGELOG.md) for release history and
[contributor guide](../docs/README.md) for the default test scope.
