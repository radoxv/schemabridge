# API Design

`schemabridge` follows the `radoxv` explicit-policy, fail-closed API conventions:

1. **No hidden defaults in `BridgeOptions`:** zero-initialized `BridgeOptions{}`
   always fails validation (`err_invalid_policy` / `err_invalid_limits`). Every
   policy enum starts with `.unset = 0`.
2. **Documented strict shorthand:** `analyze(s, mode, max_losses)` and
   `emit_into(s, mode, mut dst)` delegate explicitly to
   `strict_options(mode, max_losses)`:
   - `int_precision: .ieee754_53bit` (conservative RFC 8259 §6 interoperable
     integer range; callers targeting full 64-bit JSON runtimes opt into
     `.exact_64bit` via `analyze_with_options` / `emit_with_options_into`),
   - `unknown_fields: .reject` (emits `"additionalProperties": false`),
   - `allow_null: false` (matches `codec.json.validate_against_schema`, which
     rejects `null` even on `.optional` and `.deprecated` fields).
3. **Orthogonal 3-axis loss reporting:** `MappingReport` exposes three
   independent predicates matching the three `LossAxis` values 1-to-1:
   - `exact_lexical()` ⇔ zero `lexical_parser` entries,
   - `exact_values()` ⇔ zero `value_validation` entries,
   - `exact_roundtrip()` ⇔ zero `metadata_roundtrip` entries.
   Blocking losses (`LossSeverity.blocking`) always fail `Mode.exact` emission
   with `err_exact_loss` and structured fields (`field`, `field_id`,
   `constraint`).
4. **Caller-owned output buffers:** `emit_into`, `emit_with_options_into`, and
   `emit_openapi_into` write into caller-provided `mut dst []u8` and return
   `!int` (exact bytes written), leaving `dst` untouched on any error.
5. **Local-only OpenAPI references & provenance:** `emit_openapi_into` rejects
   duplicate component keys (`err_duplicate_schema_name`) and any remote URI or
   path traversal pattern (`err_remote_ref_rejected`). `validate_local_ref`
   enforces strict `#/components/schemas/<ComponentName>` format. Standalone
   `Mode.exact` emits zero `x-radoxv-*` keys; OpenAPI 3.1.1 export always
   attaches Specification Extensions `x-radoxv-profile-version` and
   `x-radoxv-schema-fingerprint` to preserve component provenance.
6. **Loss-budget precondition on emission:** `emit_with_options_into` and
   `emit_openapi_into` run `analyze_with_options` under `opts.max_losses`
   before emitting, failing closed with `err_loss_limit_exceeded` if the
   caller's budget is exceeded. All propagated internal errors are wrapped
   within `schemabridge`'s `266000..266099` error-code range.
