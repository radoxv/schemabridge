#!/usr/bin/env python3
"""Independent JSON Schema 2020-12 & OpenAPI 3.1.1 parity oracle for radoxv/schemabridge.

Compiles a temporary V probe that exports schemas via schemabridge and evaluates payloads
via codec.json.validate_against_schema, then compares those verdicts against an independent
Python Draft 2020-12 validator (using jsonschema.Draft202012Validator when available, plus
an exact stdlib Decimal-backed Draft 2020-12 evaluator that preserves full 64-bit integer
precision without IEEE-754 float truncation).
"""

from __future__ import annotations

from decimal import Decimal
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

try:
    import jsonschema  # type: ignore
    from jsonschema import Draft202012Validator  # type: ignore
except ImportError:
    jsonschema = None
    Draft202012Validator = None

ROOT = Path(__file__).resolve().parents[1]
COMPONENT_NAME_RE = re.compile(r'^[A-Za-z0-9._-]+$')
SHA256_HEX_RE = re.compile(r'^[0-9a-f]{64}$')
SCHEMA_2020_12_URI = 'https://json-schema.org/draft/2020-12/schema'


def _reject_dup_keys(pairs: list[tuple[str, object]]) -> dict:
    out: dict = {}
    for k, v in pairs:
        if k in out:
            raise AssertionError(f'duplicate decoded JSON key in exported document: {k!r}')
        out[k] = v
    return out


def parse_json_exact(raw: str, reject_duplicates: bool = False):
    """Parse JSON preserving exact integer and decimal values (no 53-bit float truncation)."""
    if reject_duplicates:
        return json.loads(raw, parse_float=Decimal, parse_int=int, object_pairs_hook=_reject_dup_keys)
    return json.loads(raw, parse_float=Decimal, parse_int=int)


def is_2020_12_type(val, expected_type: str) -> bool:
    """RFC 8259 / JSON Schema Draft 2020-12 §6.1.1 type assertion (mathematical integer)."""
    if expected_type == 'null':
        return val is None
    if expected_type == 'boolean':
        return isinstance(val, bool)
    if expected_type == 'object':
        return isinstance(val, dict)
    if expected_type == 'array':
        return isinstance(val, list)
    if expected_type == 'string':
        return isinstance(val, str)
    if expected_type == 'integer':
        if isinstance(val, bool):
            return False
        if isinstance(val, int):
            return True
        if isinstance(val, Decimal):
            return val.is_finite() and val == val.to_integral_value()
        return False
    if expected_type == 'number':
        if isinstance(val, bool):
            return False
        if isinstance(val, int):
            return True
        if isinstance(val, Decimal):
            return val.is_finite()
        return False
    raise AssertionError(f'unexpected JSON Schema type: {expected_type}')


def validate_draft_2020_12(schema: dict, instance) -> bool:
    """Independent Draft 2020-12 validator for object/scalar schemas emitted by schemabridge."""
    t = schema.get('type')
    if t is not None:
        if isinstance(t, list):
            if not any(is_2020_12_type(instance, item) for item in t):
                return False
        elif not is_2020_12_type(instance, t):
            return False

    if isinstance(instance, (int, Decimal)) and not isinstance(instance, bool):
        if 'minimum' in schema and instance < schema['minimum']:
            return False
        if 'maximum' in schema and instance > schema['maximum']:
            return False

    if isinstance(instance, str):
        if 'maxLength' in schema and len(instance) > schema['maxLength']:
            return False

    if isinstance(instance, dict):
        for req_key in schema.get('required', []):
            if req_key not in instance:
                return False
        props = schema.get('properties', {})
        addl = schema.get('additionalProperties', True)
        for k, v in instance.items():
            if k in props:
                if not validate_draft_2020_12(props[k], v):
                    return False
            elif addl is False:
                return False
            elif isinstance(addl, dict):
                if not validate_draft_2020_12(addl, v):
                    return False

    return True


def verify_schema_2020_12_structure(schema: dict, require_dollar_schema: bool) -> None:
    """Assert strict Draft 2020-12 structural compliance and zero remote $ref."""
    assert isinstance(schema, dict)
    if require_dollar_schema:
        assert schema.get('$schema') == SCHEMA_2020_12_URI
    assert schema.get('type') == 'object'
    assert isinstance(schema.get('title'), str) and len(schema['title']) > 0
    assert isinstance(schema.get('properties'), dict)
    assert isinstance(schema.get('additionalProperties'), bool)
    if 'required' in schema:
        req = schema['required']
        assert isinstance(req, list)
        assert len(req) == len(set(req))
        for k in req:
            assert k in schema['properties']
    # Schema-position-aware check: verify no JSON Schema $ref keyword is emitted
    # (while allowing a property map entry whose literal field name is "$ref").
    def walk_schema(node: dict):
        assert '$ref' not in node, f'unexpected $ref keyword in schema: {node}'
        props = node.get('properties')
        if isinstance(props, dict):
            for prop_schema in props.values():
                if isinstance(prop_schema, dict):
                    walk_schema(prop_schema)
        addl = node.get('additionalProperties')
        if isinstance(addl, dict):
            walk_schema(addl)
    walk_schema(schema)
    if Draft202012Validator is not None:
        Draft202012Validator.check_schema(schema)


V_ORACLE_HARNESS = r'''module main

import base.errors
import codec.json as cjson
import codec.schema
import schemabridge

fn check_payload(s &schema.Schema, raw string, unknown cjson.UnknownFieldPolicy) string {
	jlim := cjson.JsonLimits{
		max_bytes:        8192
		max_depth:        16
		max_tokens:       256
		max_string_bytes: 512
		max_members:      64
	}
	view := unsafe { raw.str.vbytes(raw.len) }
	mut doc := cjson.parse(view, jlim, .reject) or {
		code := errors.code_of(err)
		errors.destroy_error(err)
		return 'ERR:${code}'
	}
	defer {
		doc.destroy()
	}
	cjson.validate_against_schema(&doc, s, unknown) or {
		code := errors.code_of(err)
		errors.destroy_error(err)
		return 'ERR:${code}'
	}
	return 'OK'
}

fn run_harness() ! {
	lim := schema.SchemaLimits{
		max_fields:     32
		max_name_bytes: 64
	}
	ver := schema.SchemaVersion{
		major: 1
		minor: 0
		patch: 0
	}

	// Exact schema covering bool, i8, u32, i64, u64, f64, unbounded string, optional & deprecated.
	exact_specs := [
		schema.FieldSpec{ id: 1, name: 'flag', kind: .bool_t, requirement: .required },
		schema.FieldSpec{ id: 2, name: 'tiny', kind: .i8_t, requirement: .required },
		schema.FieldSpec{ id: 3, name: 'count', kind: .u32_t, requirement: .required },
		schema.FieldSpec{ id: 4, name: 'big_s', kind: .i64_t, requirement: .required },
		schema.FieldSpec{ id: 5, name: 'big_u', kind: .u64_t, requirement: .required },
		schema.FieldSpec{ id: 6, name: 'ratio', kind: .f64_t, requirement: .optional },
		schema.FieldSpec{ id: 7, name: 'note', kind: .string_t, requirement: .optional },
		schema.FieldSpec{ id: 8, name: 'legacy', kind: .string_t, requirement: .deprecated },
	]
	defer { unsafe { exact_specs.free() } }
	mut exact_s := schema.new_schema('ParityRecord', ver, exact_specs, lim)!
	defer { exact_s.destroy() }

	// Annotated-only schema with max_bytes=4, f32_t, bytes_t.
	ann_specs := [
		schema.FieldSpec{ id: 1, name: 'label', kind: .string_t, requirement: .required, max_bytes: 4 },
		schema.FieldSpec{ id: 2, name: 'temp', kind: .f32_t, requirement: .optional },
		schema.FieldSpec{ id: 3, name: 'blob', kind: .bytes_t, requirement: .optional, max_bytes: 6 },
	]
	defer { unsafe { ann_specs.free() } }
	mut ann_s := schema.new_schema('AnnotatedRecord', ver, ann_specs, lim)!
	defer { ann_s.destroy() }

	mut buf := []u8{len: 16384}
	defer { unsafe { buf.free() } }

	opts_exact_reject := schemabridge.BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     64
	}
	n_er := schemabridge.emit_with_options_into(&exact_s, opts_exact_reject, mut buf)!
	println('SCHEMA_EXACT_REJECT=' + buf[..n_er].bytestr())

	opts_exact_ignore := schemabridge.BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .ignore
		allow_null:     false
		max_losses:     64
	}
	n_ei := schemabridge.emit_with_options_into(&exact_s, opts_exact_ignore, mut buf)!
	println('SCHEMA_EXACT_IGNORE=' + buf[..n_ei].bytestr())

	opts_ann := schemabridge.BridgeOptions{
		mode:           .annotated
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     64
	}
	n_ann := schemabridge.emit_with_options_into(&ann_s, opts_ann, mut buf)!
	println('SCHEMA_ANNOTATED=' + buf[..n_ann].bytestr())

	info := schemabridge.OpenApiInfo{
		title:   'Oracle API'
		version: '1.0.0'
		summary: 'Parity oracle export'
	}
	named := [
		schemabridge.NamedSchema{ name: 'ParityRecord', schema: &exact_s },
		schemabridge.NamedSchema{ name: 'AnnotatedRecord', schema: &ann_s },
	]
	defer { unsafe { named.free() } }
	n_oa := schemabridge.emit_openapi_into(info, named, opts_ann, mut buf)!
	println('OPENAPI_DOC=' + buf[..n_oa].bytestr())

	fp_exact := exact_s.fingerprint_hex()!
	defer { unsafe { fp_exact.free() } }
	fp_ann := ann_s.fingerprint_hex()!
	defer { unsafe { fp_ann.free() } }
	println('FP_EXACT=' + fp_exact)
	println('FP_ANN=' + fp_ann)

	// Data-model parity cases on exact_s (reject & ignore).
	payloads := [
		'{"flag":true,"tiny":-128,"count":0,"big_s":-9223372036854775808,"big_u":0}',
		'{"flag":false,"tiny":127,"count":4294967295,"big_s":9223372036854775807,"big_u":18446744073709551615,"ratio":3.5,"note":"ok","legacy":"old"}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":1,"note":null}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":1,"legacy":null}',
		'{"flag":true,"tiny":128,"count":1,"big_s":0,"big_u":1}',
		'{"flag":true,"tiny":-129,"count":1,"big_s":0,"big_u":1}',
		'{"flag":true,"tiny":0,"count":4294967296,"big_s":0,"big_u":1}',
		'{"flag":true,"tiny":0,"count":-1,"big_s":0,"big_u":1}',
		'{"flag":true,"tiny":0,"count":1,"big_s":9223372036854775808,"big_u":1}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":18446744073709551616}',
		'{"flag":"true","tiny":0,"count":1,"big_s":0,"big_u":1}',
		'{"tiny":0,"count":1,"big_s":0,"big_u":1}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":1,"extra":99}',
		'[1,2,3]',
	]
	for idx, p in payloads {
		vr := check_payload(&exact_s, p, .reject)
		vi := check_payload(&exact_s, p, .ignore)
		println('PARITY|${idx}|${vr}|${vi}|${p}')
	}

	// Documented lexical-axis divergence cases (codec.json rejects; mathematical Draft 2020-12 accepts).
	lexical_cases := [
		'{"flag":true,"tiny":1.0,"count":1,"big_s":0,"big_u":1}',
		'{"flag":true,"tiny":1e0,"count":1,"big_s":0,"big_u":1}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":-0}',
	]
	for idx, p in lexical_cases {
		vr := check_payload(&exact_s, p, .reject)
		println('LEXICAL|${idx}|${vr}|${p}')
	}

	// Escaped duplicate key rejected by codec.json parser.
	dup_res := check_payload(&exact_s, '{"flag":true,"\\u0066lag":false,"tiny":0,"count":1,"big_s":0,"big_u":1}', .reject)
	println('DUP_KEY=' + dup_res)

	// Annotated max_bytes, bytes_t, and f32 rounding-band cases.
	ann_payloads := [
		'{"label":"èèè"}',
		'{"label":"èè"}',
		'{"label":"abcd","blob":"not!b64"}',
		'{"label":"abcd","blob":"123456"}',
		'{"label":"abcd","temp":3.4028235e38}',
		'{"label":"abcd","temp":3.4028236e38}',
		'{"label":"abcd","temp":1e39}',
	]
	for idx, p in ann_payloads {
		vr := check_payload(&ann_s, p, .reject)
		println('ANN|${idx}|${vr}|${p}')
	}

	// Binary64 overflow & finite extreme cases on f64_t (ratio field of exact_s).
	f64_cases := [
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":1,"ratio":1.7976931348623157e308}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":1,"ratio":5e-324}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":1,"ratio":1e309}',
		'{"flag":true,"tiny":0,"count":1,"big_s":0,"big_u":1,"ratio":-1e309}',
	]
	for idx, p in f64_cases {
		vr := check_payload(&exact_s, p, .reject)
		println('F64|${idx}|${vr}|${p}')
	}
}

fn main() {
	run_harness() or {
		errors.destroy_error(err)
		eprintln('oracle harness failed')
		exit(1)
	}
}
'''


def run_v_oracle_harness() -> dict:
    v_bin = os.environ.get('V') or shutil.which('v')
    if not v_bin:
        raise RuntimeError('v compiler not found in PATH')
    shim_dir = ROOT / '.build/vmodules'
    shim_dir.mkdir(parents=True, exist_ok=True)
    link = shim_dir / 'schemabridge'
    if not link.is_symlink() or link.resolve() != ROOT:
        if link.is_symlink():
            link.unlink()
        link.symlink_to(ROOT)
    vmodules = os.pathsep.join([
        str(shim_dir),
        *(p for p in [os.environ.get('VMODULES', ''), str(ROOT.parent), str(Path.home() / '.vmodules')] if p),
    ])
    env = dict(os.environ, V_C_ERROR_BUG_REPORT_DISABLED='1', VMODULES=vmodules)
    with tempfile.TemporaryDirectory(prefix='schemabridge_oracle_') as tmp:
        src = Path(tmp) / 'oracle_harness.v'
        src.write_text(V_ORACLE_HARNESS, encoding='utf-8')
        proc = subprocess.run(
            [v_bin, '-W', 'run', str(src)],
            cwd=tmp,
            env=env,
            capture_output=True,
            text=True,
            check=True,
        )
    data: dict = {'parity': [], 'lexical': [], 'ann': [], 'f64': []}
    for line in proc.stdout.splitlines():
        if line.startswith('SCHEMA_EXACT_REJECT='):
            data['schema_exact_reject'] = parse_json_exact(line.split('=', 1)[1], reject_duplicates=True)
        elif line.startswith('SCHEMA_EXACT_IGNORE='):
            data['schema_exact_ignore'] = parse_json_exact(line.split('=', 1)[1], reject_duplicates=True)
        elif line.startswith('SCHEMA_ANNOTATED='):
            data['schema_annotated'] = parse_json_exact(line.split('=', 1)[1], reject_duplicates=True)
        elif line.startswith('OPENAPI_DOC='):
            data['openapi_doc'] = parse_json_exact(line.split('=', 1)[1], reject_duplicates=True)
        elif line.startswith('FP_EXACT='):
            data['fp_exact'] = line.split('=', 1)[1].strip()
        elif line.startswith('FP_ANN='):
            data['fp_ann'] = line.split('=', 1)[1].strip()
        elif line.startswith('DUP_KEY='):
            data['dup_key'] = line.split('=', 1)[1].strip()
        elif line.startswith('PARITY|'):
            _, idx, vr, vi, raw = line.split('|', 4)
            data['parity'].append((int(idx), vr, vi, raw))
        elif line.startswith('LEXICAL|'):
            _, idx, vr, raw = line.split('|', 3)
            data['lexical'].append((int(idx), vr, raw))
        elif line.startswith('ANN|'):
            _, idx, vr, raw = line.split('|', 3)
            data['ann'].append((int(idx), vr, raw))
        elif line.startswith('F64|'):
            _, idx, vr, raw = line.split('|', 3)
            data['f64'].append((int(idx), vr, raw))
    return data


class TestSchemaBridgeOracle(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.data = run_v_oracle_harness()

    def test_exact_json_schema_2020_12_parity(self) -> None:
        s_rej = self.data['schema_exact_reject']
        s_ign = self.data['schema_exact_ignore']
        verify_schema_2020_12_structure(s_rej, require_dollar_schema=True)
        verify_schema_2020_12_structure(s_ign, require_dollar_schema=True)
        self.assertFalse(s_rej['additionalProperties'])
        self.assertTrue(s_ign['additionalProperties'])
        # Mode.exact must not emit custom x-radoxv-* extensions.
        self.assertFalse(any(k.startswith('x-radoxv-') for k in s_rej))

        self.assertGreaterEqual(len(self.data['parity']), 14)
        for idx, v_rej, v_ign, raw in self.data['parity']:
            inst = parse_json_exact(raw)
            py_rej = validate_draft_2020_12(s_rej, inst)
            py_ign = validate_draft_2020_12(s_ign, inst)
            self.assertEqual(
                v_rej == 'OK',
                py_rej,
                f'reject parity mismatch on case {idx} ({raw}): codec.json={v_rej}, py2020-12={py_rej}',
            )
            self.assertEqual(
                v_ign == 'OK',
                py_ign,
                f'ignore parity mismatch on case {idx} ({raw}): codec.json={v_ign}, py2020-12={py_ign}',
            )
            if Draft202012Validator is not None:
                # Cross-check with jsonschema when installed (for values representable cleanly).
                j_inst = json.loads(raw)
                self.assertEqual(py_rej, Draft202012Validator(s_rej).is_valid(j_inst))
                self.assertEqual(py_ign, Draft202012Validator(s_ign).is_valid(j_inst))

    def test_lexical_axis_divergence_and_escaped_dup_key(self) -> None:
        s_rej = self.data['schema_exact_reject']
        self.assertEqual(len(self.data['lexical']), 3)
        for idx, v_rej, raw in self.data['lexical']:
            inst = parse_json_exact(raw)
            self.assertTrue(
                v_rej.startswith('ERR:'),
                f'expected codec.json to reject lexical case {idx}: {raw}',
            )
            self.assertTrue(
                validate_draft_2020_12(s_rej, inst),
                f'expected mathematical JSON Schema 2020-12 to accept lexical case {idx}: {raw}',
            )
        self.assertEqual(self.data['dup_key'], 'ERR:30212')

    def test_annotated_max_bytes_and_authoritative_codec_validation(self) -> None:
        s_ann = self.data['schema_annotated']
        verify_schema_2020_12_structure(s_ann, require_dollar_schema=True)
        label_prop = s_ann['properties']['label']
        self.assertNotIn('maxLength', label_prop)
        self.assertEqual(label_prop['x-radoxv-max-bytes'], 4)
        blob_prop = s_ann['properties']['blob']
        self.assertNotIn('contentEncoding', blob_prop)
        self.assertNotIn('maxLength', blob_prop)
        self.assertEqual(blob_prop['x-radoxv-type'], 'bytes')
        self.assertEqual(blob_prop['x-radoxv-max-bytes'], 6)

        by_idx = {idx: (vr, raw) for idx, vr, raw in self.data['ann']}
        # "èèè" (3 chars, 6 UTF-8 bytes): standard 2020-12 accepts (ignores x-*), codec.json rejects!
        self.assertTrue(by_idx[0][0].startswith('ERR:'))
        self.assertTrue(validate_draft_2020_12(s_ann, parse_json_exact(by_idx[0][1])))
        # "èè" (2 chars, 4 UTF-8 bytes): both accept.
        self.assertEqual(by_idx[1][0], 'OK')
        self.assertTrue(validate_draft_2020_12(s_ann, parse_json_exact(by_idx[1][1])))
        # blob "not!b64" (7 bytes > 6): codec.json rejects; blob "123456" (6 bytes, non-base64): codec.json accepts.
        self.assertTrue(by_idx[2][0].startswith('ERR:'))
        self.assertEqual(by_idx[3][0], 'OK')
        # f32 rounding band: 3.4028235e38 rounds to finite f32 max and is accepted by BOTH codec.json
        # and annotated schema (which omits approximate bounds to avoid false rejections).
        temp_prop = s_ann['properties']['temp']
        self.assertNotIn('minimum', temp_prop)
        self.assertNotIn('maximum', temp_prop)
        self.assertEqual(temp_prop['x-radoxv-type'], 'f32')
        self.assertEqual(by_idx[4][0], 'OK')
        self.assertTrue(validate_draft_2020_12(s_ann, parse_json_exact(by_idx[4][1])))
        # 3.4028236e38 and 1e39 overflow f32 -> rejected by authoritative codec.json while standard 2020-12 accepts.
        self.assertTrue(by_idx[5][0].startswith('ERR:'))
        self.assertTrue(validate_draft_2020_12(s_ann, parse_json_exact(by_idx[5][1])))
        self.assertTrue(by_idx[6][0].startswith('ERR:'))
        self.assertTrue(validate_draft_2020_12(s_ann, parse_json_exact(by_idx[6][1])))

    def test_f64_finite_bounds_divergence_documented(self) -> None:
        s_rej = self.data['schema_exact_reject']
        by_idx = {idx: (vr, raw) for idx, vr, raw in self.data['f64']}
        # Finite DBL_MAX and subnormal accepted by both codec.json and Draft 2020-12.
        self.assertEqual(by_idx[0][0], 'OK')
        self.assertTrue(validate_draft_2020_12(s_rej, parse_json_exact(by_idx[0][1])))
        self.assertEqual(by_idx[1][0], 'OK')
        self.assertTrue(validate_draft_2020_12(s_rej, parse_json_exact(by_idx[1][1])))
        # 1e309 and -1e309 overflow binary64 -> rejected by codec.json, accepted by arbitrary-precision Decimal 2020-12.
        self.assertTrue(by_idx[2][0].startswith('ERR:'))
        self.assertTrue(validate_draft_2020_12(s_rej, parse_json_exact(by_idx[2][1])))
        self.assertTrue(by_idx[3][0].startswith('ERR:'))
        self.assertTrue(validate_draft_2020_12(s_rej, parse_json_exact(by_idx[3][1])))

    def test_openapi_3_1_1_document_structure_and_fingerprints(self) -> None:
        doc = self.data['openapi_doc']
        self.assertEqual(doc.get('openapi'), '3.1.1')
        self.assertEqual(doc.get('jsonSchemaDialect'), SCHEMA_2020_12_URI)
        self.assertEqual(doc.get('x-radoxv-profile-version'), 'radoxv.schemabridge.v1')
        info = doc.get('info')
        self.assertIsInstance(info, dict)
        self.assertEqual(info.get('title'), 'Oracle API')
        self.assertEqual(info.get('version'), '1.0.0')
        self.assertEqual(info.get('summary'), 'Parity oracle export')

        schemas = doc.get('components', {}).get('schemas', {})
        self.assertEqual(list(schemas.keys()), ['AnnotatedRecord', 'ParityRecord'])
        for name, comp in schemas.items():
            self.assertRegex(name, COMPONENT_NAME_RE)
            verify_schema_2020_12_structure(comp, require_dollar_schema=False)
            self.assertEqual(comp.get('x-radoxv-profile-version'), 'radoxv.schemabridge.v1')
            self.assertRegex(comp.get('x-radoxv-schema-fingerprint', ''), SHA256_HEX_RE)

        self.assertEqual(schemas['ParityRecord']['x-radoxv-schema-fingerprint'], self.data['fp_exact'])
        self.assertEqual(schemas['AnnotatedRecord']['x-radoxv-schema-fingerprint'], self.data['fp_ann'])

    def test_external_jsonschema_validator_when_required_or_present(self) -> None:
        require_ext = os.environ.get('SCHEMABRIDGE_REQUIRE_JSONSCHEMA') == '1'
        if require_ext:
            self.assertIsNotNone(
                Draft202012Validator,
                'SCHEMABRIDGE_REQUIRE_JSONSCHEMA=1 requires the external jsonschema package',
            )
        if Draft202012Validator is None:
            return
        for key in ('schema_exact_reject', 'schema_exact_ignore', 'schema_annotated'):
            Draft202012Validator.check_schema(self.data[key])


if __name__ == '__main__':
    unittest.main()
