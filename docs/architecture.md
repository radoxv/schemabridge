# Architecture & Import DAG

`radoxv/schemabridge` is a single-module V library positioned strictly above
`radoxv/base` and `radoxv/codec` in the `radoxv` acyclic dependency DAG:

```text
radoxv/schemabridge
  ├── radoxv/base   (base.errors)
  └── radoxv/codec  (codec.schema, codec.json)
        ├── radoxv/memory   (transitive)
        └── radoxv/kernels  (transitive)
```

`tools/check_imports.py` enforces this exact runtime allow-list (`base.errors`,
`codec.schema`, `codec.json`, `math`, `strconv`) and rejects any cycle or
production DRIFT import.

## Internal File Responsibilities

- `schemabridge.v`: version/vocabulary constants, error codes (`266000..266099`),
  policy enums, `BridgeOptions`, `OpenApiInfo`, `NamedSchema`, `LossEntry`,
  owned `MappingReport`, and pure-V RFC 3629 UTF-8 validation.
- `mapping.v`: `LossCollector`, 3-axis per-field analysis (`lexical_parser`,
  `value_validation`, `metadata_roundtrip`), `max_losses` overflow detection with
  first-field attribution, `analyze`, and `analyze_with_options`.
- `emit.v`: deterministic UTF-8 key ordering, two-pass measure-then-write
  `EmitSink` backed by `codec.json.Encoder` (`.minimal` escape policy),
  `emit_into`, and `emit_with_options_into`.
- `openapi.v`: OpenAPI 3.1.1 document assembly under `components.schemas`,
  strict component-key validation, duplicate-name and remote `$ref` rejection,
  `validate_local_ref`, and error-atomic `emit_openapi_into`.

## Authoritative Validation Boundary

`codec.schema` and `codec.json.validate_against_schema` remain the single
authoritative local validators. External JSON Schema 2020-12 and OpenAPI 3.1.1
consumers receive either:

- a **pure Draft 2020-12 schema** (`Mode.exact`) guaranteed free of blocking
  value-validation losses for the declared `IntPrecisionPolicy` and
  `UnknownFieldPolicy`, or
- an **annotated Draft 2020-12 schema** (`Mode.annotated`) carrying
  `x-radoxv-*` provenance and constraint metadata while preserving the exact
  3-axis `MappingReport` for caller inspection.
