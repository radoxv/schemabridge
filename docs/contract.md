# Behaviour Contracts (DRIFT)

`radoxv/schemabridge` uses DRIFT behaviour contracts under `.drift/` to pin
observable API semantics, error codes, frame purity (`dst` untouched on error),
and mutation-backed test adequacy.

## Files

- `.drift/config.toml`: area owner, `core@1` policy pack, `verified` proof lane,
  and ignore globs.
- `.drift/profiles/schemabridge-api@1.toml`: typed `when` inputs and `then`
  JSON Pointer projections.
- `.drift/contracts/schemabridge-core.toml`: 1 contract / 14 cases covering
  exact export determinism, UTF-8 `max_bytes` vs `maxLength`, `null` vs absent
  and `allow_null`, 53-bit vs 64-bit integer precision, `f32`/`bytes_t` losses,
  `f64_t` finite-bounds warning, `UnknownFieldPolicy`, `max_losses` overflow
  attribution, 1-byte-short buffer atomicity, and OpenAPI 3.1.1 determinism,
  fingerprint parity, duplicate-name rejection, and remote `$ref` rejection.
- `tools/drift/tests/schemabridge_core_drift_test.v`: V bridge suite executed
  under `-W -gc none` against both live contracts and DRIFT contract mutants.

## Commands

```sh
make bridge-provenance   # verify vendored tools/drift/bridges/drift_v SHA-256 hashes
make drift-check         # validate .drift/ config, profile, and contract syntax
make drift-gate          # run bridge suite + contract mutants + DRIFT gate
```

Contract approvals (`drift approve`) are strictly owner-executed after reviewing
`drift review .drift/contracts --detail guided`.
