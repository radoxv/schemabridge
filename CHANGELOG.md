# Changelog

All notable changes to `radoxv/schemabridge` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

- Add a fail-closed Linux CI gate requiring 70% line coverage in each executable library source file.

## 0.1.2

- Use stack scratch for small atomic JSON exports, write schema versions directly, and update vlint, DRIFT, and shared CI pins.
- **CI & Oracle (`tools/test_schema_oracle.py`, `.github/workflows/ci.yml`):** enforce `SCHEMABRIDGE_REQUIRE_JSONSCHEMA=1` fail-closed validation against `jsonschema.Draft202012Validator` (`check_schema` + parity checks) in a dedicated `external-oracle` CI job pinned to `jsonschema==4.23.0`.
- **Tooling (`vlint.toml`):** enable `vlint 0.3.6` rules `mem-spawn-stack-addr-leak = "error"` (`vlang/v#35004`) and `mem-uninit-voidptr-hazard = "warn"` (76/76 rules).
- **CI & Concurrency (`schemabridge_test.v`, `Makefile`, `.github/workflows/ci.yml`, `docs/testing.md`, `README.md`):** add multi-threaded `spawn` ThreadSanitizer tests under `-gc none`, add `make tsan` and `make check-ci`, and enable `run_tsan: true` in CI.
- Bump `tools/drift/cli-version` to `0.16.2` and enable `vlint 0.3.5` (74 rules: `build-prod-lto-perf`, `mem-unsafe-mut-alias-hazard`).

## 0.1.1
- Hardened `max_possible_losses`, `checked_loss_alloc_cap`,
  `compute_default_max_losses`, and `new_loss_collector` against signed integer
  and byte-size allocation overflow on 32-bit and 64-bit targets.
- Rejected single dot-segment `.` in `validate_local_ref` and
  `emit_openapi_into`, and classified `urn:` URI scheme component names as
  `err_remote_ref_rejected` (`266011`).
- Added fail-closed state and depth underflow guards in `EmitSink` measurement
  and exhaustive enum validation in `analyze_field` / `write_property_schema`.
- Replaced quadratic sorting and OpenAPI duplicate-name checks with iterative
  $O(N \log N)$ heapsort, $O(M)$ adjacent duplicate detection, and canonical
  permutation-invariant validation precedence in `emit_openapi_into` (remote
  `$ref` → component-name syntax → initialized schema → duplicate key → sorted
  loss analysis).
- Staged Pass 2 encoding in `emit_with_options_into` and `emit_openapi_into`
  into a disjoint buffer before committing to `dst`, guaranteeing unconditional
  error atomicity even under late encoding errors or `dst`/input aliasing.
- Added `Countergreen` and `Assertide` review/handoff links to `AGENTS.md`,
  updated `README.md` approval status, and expanded boundary, UTF-8,
  scalar-extreme, sort-order, aliasing, and `-gc none` LSan regression tests.

## 0.1.0

- Added root module `schemabridge` with deterministic JSON Schema Draft 2020-12
  and OpenAPI 3.1.1 export over `codec.schema.Schema`.
- Added explicit 3-axis semantic loss classification (`LossAxis`:
  `lexical_parser`, `value_validation`, `metadata_roundtrip`; `LossSeverity`:
  `info`, `warning`, `blocking`) aligned with `codec.json.validate_against_schema`.
- Added fail-closed `BridgeOptions` (`Mode`, `IntPrecisionPolicy`,
  `json.UnknownFieldPolicy`, `allow_null`, `max_losses`), `strict_options`,
  `analyze`, `analyze_with_options`, and owned `MappingReport` with idempotent
  `destroy()` under `-gc none`.
- Added two-pass error-atomic `emit_into`, `emit_with_options_into`,
  `emit_openapi_into`, and `validate_local_ref` rejecting duplicate component
  schema names and remote `$ref` targets.
- Added independent Python Draft 2020-12 & OpenAPI 3.1.1 parity oracle
  (`tools/test_schema_oracle.py`), unit/law/LSan suites, runnable example, and
  DRIFT contract `schemabridge-core.toml` (14 cases).
