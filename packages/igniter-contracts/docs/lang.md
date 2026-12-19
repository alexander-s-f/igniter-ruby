# Igniter Lang Foundation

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

See the [Ruby backend spec](../spec/igniter/lang_spec.rb) for a local check.

This is not a compatibility promise for the next Igniter-Lang compiler release.
Treat compiler fixtures as report-only evidence, not executable language semantics.
