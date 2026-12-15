## Summary & linked issue

<!-- Explain what changed and why. Link related issues (e.g. Fixes #123) and call out any intentional behaviour changes. -->

## Affected surface

- [ ] `schemabridge` (`schemabridge.v`, `mapping.v`, `emit.v`, `openapi.v`)
- [ ] Tests & Oracle (`*_test.v`, `tools/test_schema_oracle.py`)
- [ ] Build, Tools & CI (`Makefile`, `tools/`, `.github/`)
- [ ] DRIFT Contracts (`.drift/`, `tools/drift/tests/`)
- [ ] Documentation (`*.md`, `docs/`)

## Engineering & Compatibility Checklist

- [ ] Acyclic import DAG and `base` + `codec` direct allow-list preserved (`make check-imports`).
- [ ] Fail-closed policies, 3-axis loss parity against `codec.json`, and buffer atomicity preserved.
- [ ] Manual-memory safety under `-gc none` verified (`make lsan` passes with 0 leaks on Linux).
- [ ] `v fmt -verify` and `v vet` produce no diagnostics.
- [ ] Docs and DRIFT contracts updated where behaviour changed (no weakened tests or unapproved contract edits).
- [ ] *(Recommended on green PRs)* Test-adequacy review considered with [Countergreen](https://github.com/rad-ox/countergreen) before merge.

## Local validation

```bash
make check-imports
make check-docs
make ext-probe
make fmt
make vet
make test
make lsan
make bridge-provenance
# When DRIFT and vlint are available:
make check
```

## License

- [ ] I confirm that this contribution is submitted under the MIT License as set out in [LICENSE](../LICENSE) and [CONTRIBUTING.md](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md).
