# AGENTS.md — radoxv/schemabridge

Explicit-policy V library providing a deterministic JSON Schema 2020-12 and
OpenAPI 3.1.1 export bridge over `codec.schema` with 3-axis semantic loss
reporting aligned with `codec.json.validate_against_schema` (pinned compiler in
`.v-version` and `tools/v-commit`).

## Read by task

- **Orient:** start with `README.md`, `schemabridge.v`, `mapping.v`, `emit.v`,
  `openapi.v`, and their tests.
- **Public API:** read `docs/api-design.md` and `docs/modules/schemabridge.md`.
- **Ownership & `-gc none` rules:** read `docs/ownership-lifetime.md` and
  `docs/laws.md`.
- **Covered behaviour:** read `.drift/contracts/schemabridge-core.toml` and
  `docs/contract.md`.
- **V compiler or `vlib` bugs:** follow the
  [upstream V guide](https://github.com/radoxv/.github/blob/main/docs/upstream-v.md).

## Hard invariants

- **Strict import DAG:** direct runtime dependencies are strictly `radoxv/base`
  (`base.errors`) and `radoxv/codec` (`codec.schema`, `codec.json`), plus
  audited vlib `math` and `strconv`. Never modify `codec` from this repo and
  never import DRIFT in production code. Run `make check-imports`.
- **Error-code range:** all `schemabridge` error codes live in `266000..266099`
  (repo allocation `266000..267999`). Zero overlap, zero out-of-range codes.
- **Semantic parity with `codec.json.validate_against_schema`:**
  - `null != absent`: never emit nullable types unless `allow_null == true`
    (which itself records a blocking `value_validation` loss).
  - Never silently convert UTF-8 `max_bytes` into character `maxLength`, and
    never force `contentEncoding: "base64"` on `.bytes_t`.
  - Record `lexical_parser` warnings on integer fields (`1.0`, `1e0`, `-0` on
    unsigned types) and blocking `value_validation` losses on `f32_t`,
    `bytes_t`, `max_bytes > 0`, and `i64_t`/`u64_t` under `.ieee754_53bit`.
  - Derive `additionalProperties: false` explicitly from
    `UnknownFieldPolicy.reject`; fail closed on `.unset`.
- **Error atomicity & determinism:** validate and measure output completely
  before writing any byte to `dst`. Two exports of equivalent schemas (even
  with permuted field or component input order) must produce bit-for-bit
  identical JSON.
- **Manual-memory safety under `-gc none`:** make `MappingReport.destroy()`
  idempotent, free errors with `errors.destroy_error(err)`, isolate narrow
  scalar Result unwraps (`!bool`) away from `defer` (`vlang/v#33658`), and keep
  `make lsan` at 0 leaks. Always set `V_C_ERROR_BUG_REPORT_DISABLED=1`.
- **Governance:** never weaken tests or oracles, fabricate or reuse stale
  evidence, edit trust roots, or run `drift approve` on the owner's behalf.
- Update `CHANGELOG.md` under `## [Unreleased]` for code, build, and contract
  PRs unless `skip-changelog` is applied. On green code PRs, consider a
  [Countergreen](https://github.com/rad-ox/countergreen) test-adequacy review
  before merge and an [Assertide](https://github.com/rad-ox/assertide)
  evidence-bound check on completion/release handoffs.

## Verify

- Targeted: `make check-imports`, `make check-docs`, `make ext-probe`,
  `make fmt`, `make vet`, `make test`, `make lsan`, `make oracle`, `make lint`.
- Full: `make check` adds DRIFT contract checks, DRIFT gate with contract
  mutants, and bridge provenance verification.
