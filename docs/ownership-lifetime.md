# Ownership & Lifetime (`-gc none`)

`schemabridge` supports both default GC builds and `-gc none` manual-memory
builds, verified leak-free with ASan/LSan/UBSan via `make lsan`.

## Ownership Rules

- **`MappingReport` (single owner):** owns its internal `[]OwnedLoss` slice and
  every cloned field `path` string (`owns_path == true`; static `'$'`,
  `constraint`, and `reason` literals are never freed). Call
  `mut rep := ...; defer { rep.destroy() }`. `destroy()` is idempotent and
  resets `rep` to an invalid zero state.
- **`LossEntry` (borrowed view):** returned by `MappingReport.loss_at(index)`
  with zero heap allocations. Borrowed strings remain valid only while the
  owning `MappingReport` is alive and undestroyed.
- **`NamedSchema` & `OpenApiInfo` (borrowed inputs):** `emit_openapi_into`
  borrows caller strings and `&schema.Schema` pointers without taking
  ownership.
- **`IError` cleanup:** every returned error is a `base.errors.StructuredError`.
  Under `-gc none`, release caught errors via `errors.destroy_error(err)` so
  structured context fields (`err_loss_limit_exceeded`, `err_exact_loss`) are
  freed cleanly.

## V 0.5.3 Compiler Safeguards

- Pre-sized slices: `LossCollector` caps preallocation at
  `min(max_losses, 2 + field_count * 7)` so appends never reallocate past
  capacity and large `max_losses` values cannot trigger over-allocation.
- Fallible rollback: every temporary slice (`indices`, `col.losses`, scratch
  formatting buffers) uses function-scoped `defer` cleanup (never inside loops).
- Narrow-scalar Result unwraps (`!bool` in tests): isolated from `defer` scopes
  (`vlang/v#33658`).
- `MappingReport.loss_at(i)` (`vlang/v#32124`): explicitly probed in
  `schemabridge_laws_test.v` under `-gc none` ASan/LSan/UBSan across valid,
  out-of-bounds, and post-destroy calls (`0` leaks).
