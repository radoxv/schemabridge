# Mathematical Laws & Invariants

`schemabridge` enforces five normative laws verified by unit tests, law suites,
DRIFT contracts, and the independent Python oracle:

1. **Byte-for-Byte Determinism & Permutation Invariance:**
   For any schema `s`, calling `emit_with_options_into(s, opts, mut dst)` twice
   produces identical bytes. Constructing two schemas with permuted `FieldSpec`
   slices (same IDs, names, kinds, requirements, defaults, `max_bytes`), or
   calling `emit_openapi_into` with permuted `NamedSchema` slices, produces
   bit-for-bit identical JSON output because object keys and `required` lists
   are sorted lexicographically by UTF-8 bytes.
2. **Error Atomicity (Zero Partial Writes):**
   If `emit_into`, `emit_with_options_into`, or `emit_openapi_into` returns any
   error — including `err_buffer_too_small` when `dst.len == exact_len - 1`,
   `err_exact_loss`, `err_loss_limit_exceeded`, `err_duplicate_schema_name`, or
   `err_remote_ref_rejected` — every byte of `dst` remains bit-for-bit
   identical to its pre-call contents.
3. **Value-Validation Parity in `Mode.exact`:**
   For every schema where `MappingReport.exact_values() == true` (zero
   `value_validation` losses, `allow_null == false`), every JSON data-model
   instance within the declared `IntPrecisionPolicy` and without parser-level
   rejections (`1.0`, `1e0`, `-0` on unsigned, duplicate keys, lone surrogates,
   UTF-8 BOM) yields the exact same accept/reject verdict under
   `codec.json.validate_against_schema` and an arbitrary-precision JSON Schema
   Draft 2020-12 validator. Schemas containing `.f64_t` record a non-blocking
   `value_validation` warning (`f64_finite_bounds`) so `exact_values()` is
   `false` while `Mode.exact` emission remains available for finite IEEE-754
   binary64 JSON runtimes.
4. **Honest Non-Coercion:**
   `max_bytes` is never translated to character-counting `maxLength`; `.bytes_t`
   never forces `contentEncoding: "base64"`; `.f32_t` never emits approximate
   decimal bounds that would falsely reject `3.4028235e38`; `.optional` /
   `.deprecated` fields are never emitted as nullable unless `allow_null == true`
   (which blocks `Mode.exact`).
5. **Bounded Loss Attribution & Idempotent Teardown:**
   Exceeding `max_losses` fails closed with `err_loss_limit_exceeded`
   attributing the first `value_validation` field (or first field with a loss
   if all losses are lexical/metadata) alongside `overflow_field`. Calling
   `MappingReport.destroy()` any number of times is safe and leaks 0 bytes
   under `-gc none`.
