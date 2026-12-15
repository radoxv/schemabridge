# Changelog

All notable changes to `radoxv/schemabridge` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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
