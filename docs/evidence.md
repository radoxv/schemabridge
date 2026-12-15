# Verification Evidence

Local and release verification produces reproducible, non-fabricated evidence
artifacts without mutating repository trust roots:

- **DRIFT Bridge Provenance:** `make bridge-provenance` validates the SHA-256
  digests of every file in `tools/drift/bridges/drift_v/` against
  `PROVENANCE.sha256`.
- **DRIFT Contract & Mutation Receipts:** `make drift-gate` (and
  `tools/drift/run-drift.sh`) resolves `.drift/contracts/schemabridge-core.toml`,
  generates fresh contract mutants, executes `tools/drift/tests/` under
  `-W -gc none`, and verifies `14/14` cases with `0` survived mutants.
- **Sanitizer Evidence:** `make lsan` executes standalone `-gc none` GCC
  binaries with ASan, LSan (`exitcode=23`), and UBSan enabled across all test
  suites and `examples/basic/main.v`.
- **Independent Oracle Evidence:** `make oracle` runs
  `tools/test_schema_oracle.py`, independently proving Draft 2020-12 value
  parity, lexical-axis divergence, `max_bytes` non-coercion, and OpenAPI 3.1.1
  structure/fingerprint fidelity.
- **Release Archive Evidence:** `make package` produces deterministic
  `schemabridge-<version>.tar.gz` and `SHA256SUMS` in `.build/dist/` with zero
  `.drift/` entries and verified inner/outer SHA-256 manifests.
