# Release Checklist

1. Verify pinned compiler (`.v-version`, `tools/v-commit`), dependency tags in
   `.github/workflows/ci.yml` (`v_deps`), `vlint.toml`, and DRIFT pins
   (`tools/drift/cli-version`, `tools/drift/revision`). Run `make check` and
   confirm CI passes on Linux and Windows.
2. Verify `.drift/config.toml` and `.drift/contracts/schemabridge-core.toml`
   (1 contract / 14 cases) are owner-approved, current, and green
   (`make drift-check`, `make drift-gate`), and vendored bridge hashes pass
   (`make bridge-provenance`).
3. Verify `v.mod` / `schemabridge.version` parity, `vlint` (`0` errors / `0`
   warnings), `make lsan` (`0` leaks), `make oracle` (independent Draft 2020-12
   and OpenAPI 3.1.1 parity), `make ext-probe`, and `CHANGELOG.md`. Confirm
   honest scope boundaries: `codec.json.validate_against_schema` remains the
   authoritative local validator whenever `MappingReport` records lexical or
   value-validation losses.
4. Run `tools/harden-github-repo.sh --repo radoxv/schemabridge --ci-check "ci / ci-gate" --topics "vlang,library,gc-none,json-schema,openapi,schema" --discussions`
   (after dry-run review), then run `make package` and verify inner and outer
   `SHA256SUMS` manifests and archive contents (0 `.drift/` entries, 0 `.sha256`
   sidecars) in `.build/dist/` before creating annotated tag `v0.1.0` and
   publishing the GitHub Release (`attach_drift_evidence: true` in
   `.github/workflows/release.yml`).
