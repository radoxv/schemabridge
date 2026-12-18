# schemabridge

[![CI](https://img.shields.io/github/actions/workflow/status/radoxv/schemabridge/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/radoxv/schemabridge/actions/workflows/ci.yml)
![V 0.5.3](https://img.shields.io/badge/V-0.5.3-5D87BF?style=flat-square)
[![License: MIT](https://img.shields.io/badge/license-MIT-455A64?style=flat-square)](LICENSE)
[![Sponsor](https://img.shields.io/badge/sponsor-rad--ox-EA4AAA?style=flat-square&logo=githubsponsors)](https://github.com/sponsors/rad-ox)

Deterministic JSON Schema 2020-12 and OpenAPI 3.1.1 export bridge over
`codec.schema` with explicit 3-axis semantic loss reporting aligned with
`codec.json.validate_against_schema`.

- **Honest semantic parity:** reports divergences across `lexical_parser`,
  `value_validation`, and `metadata_roundtrip` axes instead of silently
  coercing UTF-8 `max_bytes` to character `maxLength`, forcing `base64` on
  `bytes_t`, or making optional fields nullable.
- **Fail-closed & error-atomic:** unset policies and blocking losses in
  `Mode.exact` fail closed; `emit_into`, `emit_with_options_into`, and
  `emit_openapi_into` validate and measure output completely before writing a
  single byte to `dst`.
- **Small acyclic dependency graph:** builds under default GC or `-gc none` on
  top of `base` and `codec` (with `memory` and `kernels` as transitive
  dependencies of `codec`); Linux CI verifies ASan/LSan/UBSan (`0` leaks).

## Installation

Add `schemabridge` and its dependencies to your `v.mod` (exact tested refs live
in [`.github/workflows/ci.yml`](.github/workflows/ci.yml)):

```v
Module {
	name: 'my_app'
	version: '0.1.0'
	dependencies: [
		'https://github.com/radoxv/schemabridge',
		'https://github.com/radoxv/codec',
		'https://github.com/radoxv/kernels',
		'https://github.com/radoxv/memory',
		'https://github.com/radoxv/base',
	]
}
```

Or install into `VMODULES`:

```sh
v install https://github.com/radoxv/base
v install https://github.com/radoxv/memory
v install https://github.com/radoxv/kernels
v install https://github.com/radoxv/codec
v install https://github.com/radoxv/schemabridge
```

For verified multi-module installation from pinned release tarballs, see the
[organization distribution guide](https://github.com/radoxv/.github/blob/main/README.md#ecosystem-bill-of-materials-bom-and-clean-room-smoke-test).

## Quick Start

Analyze a `codec.schema.Schema`, verify exact value parity, and emit a
deterministic JSON Schema 2020-12 document into a caller-owned buffer:

```v
module main

import base.errors
import codec.schema
import schemabridge

fn run() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'sensor_id'
			kind:        .u64_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'active'
			kind:        .bool_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          3
			name:        'note'
			kind:        .string_t
			requirement: .optional
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('SensorReading', schema.SchemaVersion{ major: 1 }, specs,
		schema.SchemaLimits{ max_fields: 16, max_name_bytes: 64 })!
	defer {
		s.destroy()
	}

	opts := schemabridge.BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     32
	}
	mut rep := schemabridge.analyze_with_options(&s, opts)!
	defer {
		rep.destroy()
	}
	assert rep.exact_values()

	mut dst := []u8{len: 2048}
	defer {
		unsafe { dst.free() }
	}
	n := schemabridge.emit_with_options_into(&s, opts, mut dst)!
	assert n > 0
}

fn main() {
	run() or {
		errors.destroy_error(err)
		eprintln('schemabridge quick start failed')
		exit(1)
	}
}
```

See [`examples/basic/main.v`](examples/basic/main.v) for exact mode, annotated
`max_bytes` export, and deterministic OpenAPI 3.1.1 component emission (verified
leak-free under `-gc none` with `make lsan`).

## Modules

| Module | Import | Summary |
| :--- | :--- | :--- |
| [SchemaBridge](docs/modules/schemabridge.md) | `import schemabridge` | 3-axis loss analysis (`analyze`, `analyze_with_options`), error-atomic JSON Schema 2020-12 export (`emit_into`, `emit_with_options_into`), and OpenAPI 3.1.1 export (`emit_openapi_into`, `validate_local_ref`) |

## Documentation

- [Architecture & Import DAG](docs/architecture.md) · [API Design](docs/api-design.md)
- [Ownership & Lifetime (`-gc none`)](docs/ownership-lifetime.md) · [Mathematical Laws](docs/laws.md)
- [Behaviour Contracts (DRIFT)](docs/contract.md) · [Testing](docs/testing.md) · [Governance](docs/governance.md) · [Evidence](docs/evidence.md) · [Release Checklist](docs/release.md)

## Verification & Development

Pins live in [`.v-version`](.v-version), [`tools/v-commit`](tools/v-commit),
[`vlint.toml`](vlint.toml), [`tools/drift/cli-version`](tools/drift/cli-version),
and [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (1 contract / 14
cases, owner-approved for `v0.1.0`). Install `base`, `memory`,
`kernels`, and `codec` in `~/.vmodules` or as sibling checkouts.

```sh
V_C_ERROR_BUG_REPORT_DISABLED=1 make check   # full local verification gate
make package                                  # reproducible source archive and SHA256SUMS in .build/dist
```

<details>
<summary>Individual verification targets</summary>

```sh
make check-imports     # enforce acyclic DAG and base + codec direct allow-list
make check-docs        # version parity, Markdown links, DRIFT counts, Quick Start check
make ext-probe         # external VMODULES consumer build (GC default and -gc none)
make fmt               # check V formatting
make vet               # reject any v vet diagnostic
make test              # run unit/law suites + example (GC default)
make lsan              # run suites + example under -gc none + ASan/LSan/UBSan
make tsan              # run concurrent suites under -gc none + GCC ThreadSanitizer
make check-ci          # full local verification gate + ThreadSanitizer
make oracle            # run independent Python Draft 2020-12 & OpenAPI 3.1.1 parity oracle
make lint              # run vlint against vlint.toml
make drift-check       # validate .drift/ config, profile, and contract
make drift-gate        # run bridge suite + contract mutants + drift gate
make bridge-provenance # verify SHA-256 digests of vendored tools/drift/bridges/drift_v
```

</details>

Shared CI in [`radoxv/.github`](https://github.com/radoxv/.github) runs docs
checks, native Linux/Windows tests, Linux ASan/LSan/UBSan checks, `vlint`, and
DRIFT schema validation. The mutation-backed DRIFT gate runs locally and on
protected releases.

## Community & Support

- [Contributing](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md) · [Code of Conduct](https://github.com/radoxv/.github/blob/main/CODE_OF_CONDUCT.md)
- [Support](https://github.com/radoxv/.github/blob/main/SUPPORT.md) · [Security reporting](.github/SECURITY.md) · [Changelog](CHANGELOG.md)
- Sponsor development on GitHub Sponsors: [rad-ox](https://github.com/sponsors/rad-ox)

## License

MIT — see [`LICENSE`](LICENSE).
