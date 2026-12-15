# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `0.1.x` | Yes |

## Reporting a Vulnerability

Do not disclose vulnerabilities in public issues, discussions, or pull requests.
Use one of these private channels:

1. [GitHub Private Vulnerability Reporting](https://github.com/radoxv/schemabridge/security/advisories/new).
2. Email `rad-ox@users.noreply.github.com` with `[SECURITY] schemabridge` in the subject.

Include the affected version, OS and architecture, V version (`v version`),
a minimal reproduction, and the impact and conditions needed to trigger it.

## Security Model and Verification

- **Minimal acyclic dependency graph.** Direct runtime dependencies are restricted
  to `radoxv/base` and `radoxv/codec` (enforced by `python3 tools/check_imports.py`).
- **Fail-closed defaults and policy separation.** Zero values (`BridgeOptions{}`,
  `.unset` enums, non-positive `max_losses`), blocking losses in `.exact` mode,
  duplicate OpenAPI schema names, and remote `$ref` inputs fail closed rather than
  falling back to hidden defaults.
- **Error-atomic emission.** Output buffers are validated and measured before any
  byte is written so failed calls leave caller buffers untouched.
- **Manual-memory safety.** `make lsan` compiles and runs every test suite and
  the public example under `-gc none` with ASan, LSan, and UBSan (`0` leaks).
- **Offline verification.** The Makefile exports
  `V_C_ERROR_BUG_REPORT_DISABLED=1` so V compiler checks do not send compile
  snippets externally. `make bridge-provenance` checks the vendored MIT DRIFT V
  bridge against `tools/drift/bridges/drift_v/PROVENANCE.sha256`.
