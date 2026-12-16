# Module `schemabridge`

Import path: `import schemabridge`

`schemabridge` exports immutable `codec.schema.Schema` descriptors to
deterministic JSON Schema Draft 2020-12 and OpenAPI 3.1.1 documents while
reporting every semantic divergence against `codec.json.validate_against_schema`
along three orthogonal axes.

## Constants & Error Codes (`266000..266099`)

| Symbol | Value | Category | Meaning |
| :--- | :--- | :--- | :--- |
| `version` | `'0.1.0'` | — | Module release version |
| `profile_version` | `'radoxv.schemabridge.v1'` | — | Annotation extension vocabulary version |
| `json_schema_2020_12` | `'https://json-schema.org/draft/2020-12/schema'` | — | JSON Schema Draft 2020-12 meta-schema URI |
| `openapi_version` | `'3.1.1'` | — | Emitted OpenAPI specification version |
| `err_invalid_policy` | `266001` | `invalid_input` | Unset `Mode`, `IntPrecisionPolicy`, or `UnknownFieldPolicy` |
| `err_invalid_limits` | `266002` | `invalid_input` / `limit_exceeded` | `max_losses <= 0`, negative bound, or non-addressable loss-buffer allocation |
| `err_uninitialized` | `266003` | `invalid_input` | Nil/uninitialized `Schema`, corrupt enum descriptor, or destroyed `MappingReport` |
| `err_out_of_bounds` | `266004` | `invalid_input` | `loss_at(index)` index outside `0 .. loss_count()` |
| `err_exact_loss` | `266005` | `unsupported` | Blocking `value_validation` loss rejected in `Mode.exact` |
| `err_loss_limit_exceeded` | `266006` | `limit_exceeded` | Losses exceeded `max_losses` (attaches `field`, `field_id`, `overflow_field`) |
| `err_buffer_too_small` | `266007` | `limit_exceeded` | `dst.len` smaller than measured JSON output (buffer untouched) |
| `err_invalid_openapi_info` | `266008` | `invalid_input` | Invalid `OpenApiInfo` or empty `schemas` slice |
| `err_duplicate_schema_name` | `266009` | `conflict` | Duplicate component key in `emit_openapi_into` |
| `err_invalid_schema_name` | `266010` | `invalid_input` | Component key outside ASCII `[A-Za-z0-9._-]` |
| `err_remote_ref_rejected` | `266011` | `invalid_input` | Remote URI (`http:`, `https:`, `file:`, `ftp:`, `data:`, `urn:`, `://`), path separator, or dot-segment (`.`, `..`) `$ref` rejected |
| `err_encode_failed` | `266012` | `internal` / `invalid_input` | Non-finite float or internal encoder measurement mismatch |

## Public Types & Functions

- **Policies:** `Mode` (`exact`, `annotated`), `IntPrecisionPolicy` (`exact_64bit`, `ieee754_53bit`), `BridgeOptions` (`validate()`), `strict_options(mode, max_losses)`.
- **Loss Reporting:** `LossAxis` (`lexical_parser`, `value_validation`, `metadata_roundtrip`), `LossSeverity` (`info`, `warning`, `blocking`), non-owning `LossEntry`, owned `MappingReport` (`is_valid`, `mode`, `loss_count`, `loss_at`, `exact_values`, `exact_roundtrip`, `exact_lexical`, `has_blocking_loss`, `destroy`).
- **Analysis:** `analyze(s, mode, max_losses) !MappingReport`, `analyze_with_options(s, opts) !MappingReport`.
- **JSON Schema 2020-12 Emission:** `emit_into(s, mode, mut dst) !int`, `emit_with_options_into(s, opts, mut dst) !int`.
- **OpenAPI 3.1.1 Emission:** `OpenApiInfo` (`validate()`), `NamedSchema`, `emit_openapi_into(info, schemas, opts, mut dst) !int`, `validate_local_ref(ref_str) !`. `emit_openapi_into` enforces canonical, permutation-invariant validation precedence: remote/traversal `$ref` patterns (`266011`), component-name syntax (`266010`), initialized schema pointers (`266003`), duplicate keys (`266009`), then per-schema loss analysis in sorted component-key order. Both `emit_with_options_into` and `emit_openapi_into` stage Pass 2 into a disjoint buffer and commit to `dst` only after completion, ensuring unconditional error atomicity even if `dst` aliases borrowed caller strings.

## Semantic Mapping Matrix

| `codec.schema.FieldKind` | JSON Schema `type` | Bounds | `lexical_parser` | `value_validation` | `.annotated` extensions |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `.bool_t` | `"boolean"` | — | none | none | `x-radoxv-type: "bool"` |
| `.i8_t`..`.i32_t` | `"integer"` | exact signed min/max | `.warning` (`1.0`, `1e0`) | none | `x-radoxv-type` |
| `.u8_t`..`.u32_t` | `"integer"` | `0`..exact unsigned max | `.warning` (`1.0`, `1e0`, `-0`) | none | `x-radoxv-type` |
| `.i64_t` | `"integer"` | `-2^63`..`2^63-1` | `.warning` (`1.0`, `1e0`) | `.blocking` under `.ieee754_53bit` | `x-radoxv-type: "i64"`, optional `x-radoxv-int-precision` |
| `.u64_t` | `"integer"` | `0`..`2^64-1` | `.warning` (`1.0`, `1e0`, `-0`) | `.blocking` under `.ieee754_53bit` | `x-radoxv-type: "u64"`, optional `x-radoxv-int-precision` |
| `.f32_t` | `"number"` | omitted (avoid false rejection of round-to-nearest `3.4028235e38`) | none | `.blocking` (binary32 finite bounds) | `x-radoxv-type: "f32"` |
| `.f64_t` | `"number"` | omitted | none | `.warning` (finite binary64 vs unbounded arbitrary-precision `1e309`) | `x-radoxv-type: "f64"` |
| `.string_t` | `"string"` | never `maxLength` | none | `.blocking` when `max_bytes > 0` | `x-radoxv-type: "string"`, optional `x-radoxv-max-bytes` |
| `.bytes_t` | `"string"` | never `contentEncoding: "base64"`, never `maxLength` | none | `.blocking` (+ `.blocking` if `max_bytes > 0`) | `x-radoxv-type: "bytes"`, optional `x-radoxv-max-bytes` |
