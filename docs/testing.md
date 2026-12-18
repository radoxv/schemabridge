# Testing & Verification

Every change in `radoxv/schemabridge` is verified across seven independent
layers:

1. **Import DAG & Policy Audit (`make check-imports`):** verifies the acyclic
   module graph and strict `base.errors`, `codec.schema`, `codec.json`, `math`,
   and `strconv` runtime allow-list.
2. **Documentation & Snippet Integrity (`make check-docs`):** verifies version
   parity across `v.mod`, `schemabridge.v`, `.v-version`, `vlint.toml`, and
   `README.md`, checks internal links/anchors, checks DRIFT contract/case
   counts, and compile-checks the `README.md` Quick Start snippet under
   `-W -gc none -check`.
3. **Unit & Law Suites (`make test`, `make fmt`, `make vet`):** runs
   `schemabridge_test.v`, `schemabridge_laws_test.v`, and
   `examples/basic/main.v`, rejecting any `v fmt` diff or `v vet` diagnostic.
4. **Manual-Memory Sanitizers (`make lsan`):** compiles and runs every test
   suite and public example directly under `-gc none -cc gcc` with
   `-fsanitize=address,leak,undefined` (`0` leaks, including `MappingReport.loss_at`
   and error teardown paths).
5. **External Consumer & Static Analysis (`make ext-probe`, `make lint`):**
   verifies external `VMODULES` consumption alongside `x.json2` under both
   default GC and `-gc none`, and runs all 72 rules in `vlint.toml` with
   `--fail-on-warn`.
6. **Independent Python Parity Oracle (`make oracle`):** runs
   `python3 -m unittest tools/test_schema_oracle.py`, cross-checking exported
   Draft 2020-12 and OpenAPI 3.1.1 documents against an independent Python
   Decimal-backed validator and `codec.json.validate_against_schema`.
7. **DRIFT Mutation Gate (`make drift-check`, `make drift-gate`):** verifies
   all 14 cases and kills 100% of generated contract mutants (`0` survived).

## ThreadSanitizer (`make tsan` / `make check-ci`)

- `make tsan` compiles and executes `schemabridge_test.v schemabridge_laws_test.v` under `-gc none -cc gcc -fsanitize=thread` (with `setarch "$(uname -m)" -R` and `TSAN_OPTIONS=halt_on_error=1:second_deadlock_stack=1`) exercising concurrent `spawn` workers with `0` data races.
- `make check-ci` runs `make check` followed by `make tsan` (matching Linux CI `run_tsan: true`).
