SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
export V_C_ERROR_BUG_REPORT_DISABLED := 1

# Verified compiler baseline is pinned in .v-version and tools/v-commit.
# If bootstrapping a local compiler archive under .toolchain/v, verify its
# SHA-256 before extraction and remove .toolchain/v/AGENTS.md after unzipping.
V ?= $(or $(wildcard .toolchain/v/v),$(shell command -v v))
VLINT ?= $(shell command -v vlint)
DRIFT ?= $(shell command -v drift)
VERSION := $(shell sed -n "s/^[[:space:]]*version: '\(.*\)'[[:space:]]*$$/\1/p" v.mod)
EPOCH := $(shell git log -1 --format=%ct 2>/dev/null || date +%s)
OUT ?= .build/dist
BIN ?=
FMT_TARGETS := $(wildcard *.v) examples
VMOD_ROOT := $(CURDIR)/.build/vmodules
VMODULES_PATH := $(VMOD_ROOT):$(shell dirname '$(CURDIR)'):$(HOME)/.vmodules

COVERAGE_FILES := emit.v mapping.v openapi.v schemabridge.v

.PHONY: vmod-shim test coverage fmt vet lsan tsan check-ci lint check-imports check-docs ext-probe oracle drift-check drift-gate bridge-provenance check package clean

vmod-shim:
	@mkdir -p '$(VMOD_ROOT)'
	@ln -sfn '$(CURDIR)' '$(VMOD_ROOT)/schemabridge'

test: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 tools/test.py

coverage: vmod-shim
	rm -rf -- .build/cover
	mkdir -p .build/cover
	VMODULES='$(VMODULES_PATH)' '$(V)' -coverage .build/cover test $(wildcard *_test.v)
	'$(V)' cover --json .build/cover/report.json .build/cover
	@expected=(); for file in $(COVERAGE_FILES); do \
		path=$$(realpath -e -- "$$file"); expected+=(--expect "$$path"); \
	done; python3 tools/check_v_coverage.py .build/cover/report.json --fail-under 70 "$${expected[@]}"

fmt:
	'$(V)' fmt -verify $(FMT_TARGETS)

vet: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 tools/test.py --vet

# Compile and run every module test binary AND public example directly under
# -gc none + ASan/LSan/UBSan to verify 0 leaks without instrumenting vtest.
lsan: vmod-shim
	@mkdir -p .build/lsan
	@mapfile -t test_files < <(find . -maxdepth 2 \( -name '*_test.v' \) ! -path './tools/*' ! -path './.build/*' ! -path './.vendor/*' | sed 's|^\./||' | sort); \
	if [ "$${#test_files[@]}" -eq 0 ]; then echo "no *_test.v files found" >&2; exit 1; fi; \
	for f in "$${test_files[@]}"; do \
		slug="$${f%.v}"; \
		slug="$${slug//\//_}"; \
		out=".build/lsan/$$slug"; \
		echo "[lsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -skip-running -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$out" "$$f"; \
		ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 \
		UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$out"; \
	done
	@shopt -s nullglob; examples=(examples/*/main.v); \
	if [ "$${#examples[@]}" -eq 0 ]; then echo "no examples/*/main.v files found" >&2; exit 1; fi; \
	for f in "$${examples[@]}"; do \
		dir="$${f%/main.v}"; \
		out=".build/lsan/$${dir//\//_}"; \
		echo "[lsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$out" "$$dir"; \
		ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 \
		UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$out" >/dev/null; \
	done


TSAN_TESTS := schemabridge_test.v schemabridge_laws_test.v

tsan: vmod-shim
	@mkdir -p .build/tsan
	@for f in $(TSAN_TESTS); do \
		slug="$${f%.v}"; \
		out=".build/tsan/$${slug//\//_}"; \
		echo "[tsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -skip-running -gc none -cc gcc -cflags '-O1 -g -fno-omit-frame-pointer -fsanitize=thread' -o "$$out" "$$f"; \
		TSAN_OPTIONS=halt_on_error=1:second_deadlock_stack=1 setarch "$$(uname -m)" -R "$$out"; \
	done

# Verify external VMODULES consumer can import and execute schemabridge alongside
# codec.schema, codec.json, and vlib x.json2 under GC default and -gc none.
ext-probe: vmod-shim
	@tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	printf 'module main\nimport x.json2\nimport base.errors\nimport codec.schema\nimport codec.json as cjson\nimport schemabridge\nfn probe() ! {\n\t_ = json2.Any(1)\n\tassert schemabridge.version == \x27$(VERSION)\x27\n\tspecs := [\n\t\tschema.FieldSpec{ id: 1, name: \x27id\x27, kind: .u32_t, requirement: .required },\n\t\tschema.FieldSpec{ id: 2, name: \x27label\x27, kind: .string_t, requirement: .optional },\n\t]\n\tdefer { unsafe { specs.free() } }\n\tmut s := schema.new_schema(\x27Probe\x27, schema.SchemaVersion{ major: 1 }, specs, schema.SchemaLimits{ max_fields: 16, max_name_bytes: 64 })!\n\tdefer { s.destroy() }\n\tmut rep := schemabridge.analyze(&s, .exact, 16)!\n\tdefer { rep.destroy() }\n\tassert rep.exact_values()\n\tmut buf := []u8{len: 2048}\n\tdefer { unsafe { buf.free() } }\n\tn := schemabridge.emit_into(&s, .exact, mut buf)!\n\tassert n > 0\n\topts := schemabridge.BridgeOptions{ mode: .annotated, int_precision: .exact_64bit, unknown_fields: .reject, allow_null: false, max_losses: 32 }\n\tinfo := schemabridge.OpenApiInfo{ title: \x27Probe API\x27, version: \x271.0.0\x27 }\n\tnamed := [schemabridge.NamedSchema{ name: \x27Probe\x27, schema: &s }]\n\tdefer { unsafe { named.free() } }\n\ton := schemabridge.emit_openapi_into(info, named, opts, mut buf)!\n\tassert on > 0\n\tjlim := cjson.JsonLimits{ max_bytes: 4096, max_depth: 16, max_tokens: 256, max_string_bytes: 512, max_members: 64 }\n\tmut doc := cjson.parse(buf[..on], jlim, .reject)!\n\tdefer { doc.destroy() }\n\troot := doc.root()!\n\toa := root.get(\x27openapi\x27) or { return error(\x27missing openapi\x27) }\n\tver_str := oa.as_string()!\n\tdefer { unsafe { ver_str.free() } }\n\tassert ver_str == \x273.1.1\x27\n}\nfn main() {\n\tprobe() or {\n\t\terrors.destroy_error(err)\n\t\teprintln(\x27ext-probe failed\x27)\n\t\texit(1)\n\t}\n}\n' > "$$tmp/ext_probe.v"; \
	(cd "$$tmp" && VMODULES='$(VMODULES_PATH)' '$(V)' -W run ext_probe.v && VMODULES='$(VMODULES_PATH)' '$(V)' -W -gc none run ext_probe.v)

oracle: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 -m unittest tools/test_schema_oracle.py

lint:
	@test -n '$(VLINT)' || { echo 'vlint not found in PATH' >&2; exit 2; }
	'$(VLINT)' check-config --config vlint.toml .
	'$(VLINT)' --config vlint.toml --fail-on-warn --check-suppressions .

check-imports:
	python3 tools/check_imports.py

check-docs: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 tools/check_docs.py --check-snippets

drift-check:
	@test -n '$(DRIFT)' || { echo 'drift not found in PATH' >&2; exit 2; }
	'$(DRIFT)' check .drift

drift-gate: vmod-shim bridge-provenance
	@test -n '$(DRIFT)' || { echo 'drift not found in PATH' >&2; exit 2; }
	@rm -rf .build/events .build/mut-events .build/resolved
	@mkdir -p .build/resolved .build/events .build/mut-events
	'$(DRIFT)' show .drift/contracts --as json --out .build/resolved >/dev/null
	'$(DRIFT)' mutants .drift/contracts --out .build/mutants.json >/dev/null
	VJOBS=1 VMODULES='$(VMODULES_PATH):$(CURDIR)/tools/drift/bridges' DRIFT_CLI='$(DRIFT)' \
		DRIFT_RESOLVED=.build/resolved DRIFT_EVENTS=.build/events \
		DRIFT_MUTANTS=.build/mutants.json DRIFT_MUTATION_EVENTS=.build/mut-events \
		'$(V)' -W -gc none test tools/drift/tests
	'$(DRIFT)' gate .drift/contracts --events .build/events \
		--mutants .build/mutants.json --mutation-events .build/mut-events --explain

bridge-provenance:
	sha256sum -c --quiet tools/drift/bridges/drift_v/PROVENANCE.sha256

check: check-imports check-docs ext-probe fmt vet test lsan oracle lint drift-check drift-gate bridge-provenance

check-ci: check tsan

package:
	tools/package.sh schemabridge '$(VERSION)' '$(EPOCH)' '$(OUT)' $(if $(BIN),'$(BIN)')

clean:
	rm -rf .build dist
