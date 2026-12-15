module schemabridge

import base.errors
import codec.json as cjson
import codec.schema

fn sample_limits() schema.SchemaLimits {
	return schema.SchemaLimits{
		max_fields:     32
		max_name_bytes: 64
	}
}

fn sample_json_limits() cjson.JsonLimits {
	return cjson.JsonLimits{
		max_bytes:        16384
		max_depth:        32
		max_tokens:       1024
		max_string_bytes: 1024
		max_members:      128
	}
}

fn sample_version() schema.SchemaVersion {
	return schema.SchemaVersion{
		major: 1
		minor: 2
		patch: 3
	}
}

fn fill_sentinel(mut buf []u8, val u8) {
	for i := 0; i < buf.len; i++ {
		buf[i] = val
	}
}

fn is_all_sentinel(buf []u8, val u8) bool {
	for i := 0; i < buf.len; i++ {
		if buf[i] != val {
			return false
		}
	}
	return true
}

fn assert_json_bool(v cjson.JsonView, expected bool) ! {
	val := v.as_bool()!
	assert val == expected
}

fn parse_and_validate_json_str(raw string, s &schema.Schema, unknown cjson.UnknownFieldPolicy) ! {
	bytes_view := unsafe { raw.str.vbytes(raw.len) }
	mut doc := cjson.parse(bytes_view, sample_json_limits(), .reject)!
	defer {
		doc.destroy()
	}
	cjson.validate_against_schema(&doc, s, unknown)!
}

fn test_fail_closed_unset_policies_and_invalid_inputs() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'flag'
			kind:        .bool_t
			requirement: .required
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('Flag', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	// Zero-value BridgeOptions{} fails closed.
	zero_opts := BridgeOptions{}
	if mut rep := analyze_with_options(&s, zero_opts) {
		rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_policy
		errors.destroy_error(err)
	}

	// Unset int_precision fails closed.
	if mut rep := analyze_with_options(&s, BridgeOptions{
		mode:           .exact
		int_precision:  .unset
		unknown_fields: .reject
		max_losses:     8
	}) {
		rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_policy
		errors.destroy_error(err)
	}

	// Unset unknown_fields fails closed.
	if mut rep := analyze_with_options(&s, BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .unset
		max_losses:     8
	}) {
		rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_policy
		errors.destroy_error(err)
	}

	// Non-positive max_losses fails closed.
	if mut rep := analyze(&s, .exact, 0) {
		rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_limits
		errors.destroy_error(err)
	}

	// Uninitialized Schema fails closed.
	uninit := schema.Schema{}
	if mut rep := analyze(&uninit, .exact, 8) {
		rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}

	// Unset mode in emit_into leaves dst untouched.
	mut dst := []u8{len: 256}
	defer {
		unsafe { dst.free() }
	}
	fill_sentinel(mut dst, 0xa5)
	if _ := emit_into(&s, .unset, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_policy
		errors.destroy_error(err)
	}
	assert is_all_sentinel(dst, 0xa5)
}

fn test_utf8_max_bytes_vs_char_max_length_proof() ! {
	// "èèè" is 3 Unicode characters (codepoints) but 6 UTF-8 bytes!
	// max_bytes = 4 MUST block Mode.exact, emit x-radoxv-max-bytes: 4 (NEVER maxLength) in Mode.annotated,
	// and codec.json.validate_against_schema MUST reject "èèè" while accepting "èè" (4 UTF-8 bytes).
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'label'
			kind:        .string_t
			requirement: .required
			max_bytes:   4
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('LabelMsg', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	// 1. Mode.exact analysis reports blocking value_validation loss.
	mut rep := analyze(&s, .exact, 16)!
	defer {
		rep.destroy()
	}
	assert !rep.exact_values()
	assert rep.has_blocking_loss()
	mut saw_max_bytes := false
	for i := 0; i < rep.loss_count(); i++ {
		e := rep.loss_at(i)!
		if e.constraint == 'max_bytes' {
			saw_max_bytes = true
			assert e.field_id == 1
			assert e.path == 'label'
			assert e.axis == .value_validation
			assert e.severity == .blocking
		}
	}
	assert saw_max_bytes

	// 2. Mode.exact emit fails closed leaving dst untouched.
	mut dst := []u8{len: 2048}
	defer {
		unsafe { dst.free() }
	}
	fill_sentinel(mut dst, 0xa5)
	if _ := emit_into(&s, .exact, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_exact_loss
		errors.destroy_error(err)
	}
	assert is_all_sentinel(dst, 0xa5)

	// 3. Mode.annotated emits x-radoxv-max-bytes: 4 and NEVER emits maxLength.
	n := emit_into(&s, .annotated, mut dst)!
	mut doc := cjson.parse(dst[..n], sample_json_limits(), .reject)!
	defer {
		doc.destroy()
	}
	root := doc.root()!
	props := root.get('properties') or { return error('missing properties') }
	label_prop := props.get('label') or { return error('missing label') }
	assert label_prop.get('maxLength') == none
	mb := label_prop.get('x-radoxv-max-bytes') or { return error('missing x-radoxv-max-bytes') }
	assert mb.as_u64()! == 4
	fid := label_prop.get('x-radoxv-field-id') or { return error('missing x-radoxv-field-id') }
	assert fid.as_u64()! == 1

	// 4. Local authoritative codec.json rejects "èèè" (6 bytes > 4) and accepts "èè" (4 bytes).
	if _ := parse_and_validate_json_str('{"label":"èèè"}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_limit_exceeded
		errors.destroy_error(err)
	}
	parse_and_validate_json_str('{"label":"èè"}', &s, .reject)!
	parse_and_validate_json_str('{"label":"abcd"}', &s, .reject)!
}

fn test_null_vs_absent_and_allow_null_policy() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'id'
			kind:        .u32_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'note'
			kind:        .string_t
			requirement: .optional
		},
		schema.FieldSpec{
			id:          3
			name:        'legacy'
			kind:        .string_t
			requirement: .deprecated
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('NullCheck', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	// codec.json accepts absent optional/deprecated, but REJECTS explicit null!
	parse_and_validate_json_str('{"id":1}', &s, .reject)!
	if _ := parse_and_validate_json_str('{"id":1,"note":null}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_type_mismatch
		errors.destroy_error(err)
	}
	if _ := parse_and_validate_json_str('{"id":1,"legacy":null}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_type_mismatch
		errors.destroy_error(err)
	}

	// Default allow_null: false emits non-nullable scalar types.
	mut dst := []u8{len: 4096}
	defer {
		unsafe { dst.free() }
	}
	n := emit_into(&s, .exact, mut dst)!
	mut doc := cjson.parse(dst[..n], sample_json_limits(), .reject)!
	defer {
		doc.destroy()
	}
	root := doc.root()!
	props := root.get('properties') or { return error('missing properties') }
	note := props.get('note') or { return error('missing note') }
	note_type := note.get('type') or { return error('missing note.type') }
	assert note_type.kind() == .string_val
	note_type_str := note_type.as_string()!
	defer {
		unsafe { note_type_str.free() }
	}
	assert note_type_str == 'string'

	// allow_null: true records blocking value_validation loss, blocks .exact, and emits ["string","null"] in .annotated.
	null_exact := BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     true
		max_losses:     32
	}
	if _ := emit_with_options_into(&s, null_exact, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_exact_loss
		errors.destroy_error(err)
	}

	null_ann := BridgeOptions{
		mode:           .annotated
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     true
		max_losses:     32
	}
	mut rep := analyze_with_options(&s, null_ann)!
	defer {
		rep.destroy()
	}
	assert !rep.exact_values()
	assert rep.has_blocking_loss()
	an := emit_with_options_into(&s, null_ann, mut dst)!
	mut doc2 := cjson.parse(dst[..an], sample_json_limits(), .reject)!
	defer {
		doc2.destroy()
	}
	root2 := doc2.root()!
	props2 := root2.get('properties') or { return error('missing properties') }
	note2 := props2.get('note') or { return error('missing note') }
	t2 := note2.get('type') or { return error('missing note.type') }
	assert t2.kind() == .array_val
	assert t2.len() == 2
	legacy2 := props2.get('legacy') or { return error('missing legacy') }
	dep_flag := legacy2.get('deprecated') or { return error('missing deprecated') }
	assert_json_bool(dep_flag, true)!
}

fn test_lexical_integers_out_of_range_and_escaped_duplicate_keys() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'signed'
			kind:        .i8_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'unsigned'
			kind:        .u64_t
			requirement: .required
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('IntCheck', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	// Lexical axis warnings recorded for integer fields; under exact_64bit, value_validation is exact.
	opts64 := BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     32
	}
	mut rep := analyze_with_options(&s, opts64)!
	defer {
		rep.destroy()
	}
	assert !rep.exact_lexical()
	assert rep.exact_values()
	assert !rep.exact_roundtrip()
	assert !rep.has_blocking_loss()

	// codec.json rejects 1.0, 1e0, -0 on u64, and out-of-range i8 (128).
	parse_and_validate_json_str('{"signed":-128,"unsigned":0}', &s, .reject)!
	if _ := parse_and_validate_json_str('{"signed":1.0,"unsigned":0}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_invalid_number
		errors.destroy_error(err)
	}
	if _ := parse_and_validate_json_str('{"signed":1e0,"unsigned":0}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_invalid_number
		errors.destroy_error(err)
	}
	if _ := parse_and_validate_json_str('{"signed":0,"unsigned":-0}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_invalid_number
		errors.destroy_error(err)
	}
	if _ := parse_and_validate_json_str('{"signed":128,"unsigned":0}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_invalid_number
		errors.destroy_error(err)
	}
	// Duplicate keys after \uXXXX unescaping rejected by codec.json.parse(..., .reject).
	if _ := parse_and_validate_json_str('{"signed":1,"\\u0073igned":2,"unsigned":0}',
		&s, .reject)
	{
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_duplicate_key
		errors.destroy_error(err)
	}
}

fn test_int64_precision_f32_and_bytes_blocking_losses() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'big_s'
			kind:        .i64_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'big_u'
			kind:        .u64_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          3
			name:        'ratio'
			kind:        .f32_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          4
			name:        'raw'
			kind:        .bytes_t
			requirement: .optional
			max_bytes:   16
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('Lossy', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	// Under ieee754_53bit, all 4 fields produce blocking value_validation losses.
	mut rep := analyze(&s, .annotated, 32)!
	defer {
		rep.destroy()
	}
	assert !rep.exact_values()
	assert rep.exact_roundtrip()
	assert rep.has_blocking_loss()
	mut saw_i64 := false
	mut saw_u64 := false
	mut saw_f32 := false
	mut saw_bytes := false
	mut saw_mb := false
	for i := 0; i < rep.loss_count(); i++ {
		e := rep.loss_at(i)!
		if e.constraint == 'int64_precision' {
			saw_i64 = true
		} else if e.constraint == 'uint64_precision' {
			saw_u64 = true
		} else if e.constraint == 'f32_finite_bounds' {
			saw_f32 = true
		} else if e.constraint == 'bytes_t' {
			saw_bytes = true
		} else if e.constraint == 'max_bytes' {
			saw_mb = true
		}
	}
	assert saw_i64 && saw_u64 && saw_f32 && saw_bytes && saw_mb

	// Annotated emission preserves x-radoxv-type="bytes" and NEVER forces contentEncoding="base64".
	mut dst := []u8{len: 8192}
	defer {
		unsafe { dst.free() }
	}
	n := emit_into(&s, .annotated, mut dst)!
	mut doc := cjson.parse(dst[..n], sample_json_limits(), .reject)!
	defer {
		doc.destroy()
	}
	root := doc.root()!
	props := root.get('properties') or { return error('missing properties') }
	raw_prop := props.get('raw') or { return error('missing raw') }
	assert raw_prop.get('contentEncoding') == none
	assert raw_prop.get('maxLength') == none
	raw_type := raw_prop.get('x-radoxv-type') or { return error('missing x-radoxv-type') }
	raw_type_str := raw_type.as_string()!
	defer {
		unsafe { raw_type_str.free() }
	}
	assert raw_type_str == 'bytes'

	// codec.json rejects f32 overflow (3.4028236e38 and 1e39), accepts shortest f32 max (3.4028235e38),
	// and accepts non-base64 bytes string within max_bytes.
	parse_and_validate_json_str('{"big_s":1,"big_u":2,"ratio":3.4028235e38,"raw":"not!base64!"}',
		&s, .reject)!
	if _ := parse_and_validate_json_str('{"big_s":1,"big_u":2,"ratio":3.4028236e38}', &s,
		.reject)
	{
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_non_finite_float
		errors.destroy_error(err)
	}
	if _ := parse_and_validate_json_str('{"big_s":1,"big_u":2,"ratio":1e39}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_non_finite_float
		errors.destroy_error(err)
	}
	// Annotated f32 omits approximate bounds so 3.4028235e38 is never falsely rejected.
	ratio_prop := props.get('ratio') or { return error('missing ratio') }
	assert ratio_prop.get('minimum') == none
	assert ratio_prop.get('maximum') == none
}

fn test_unknown_field_policy_explicit_additional_properties() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'ok'
			kind:        .bool_t
			requirement: .required
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('StrictObj', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	mut dst := []u8{len: 2048}
	defer {
		unsafe { dst.free() }
	}
	n_rej := emit_with_options_into(&s, BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     16
	}, mut dst)!
	mut doc_rej := cjson.parse(dst[..n_rej], sample_json_limits(), .reject)!
	defer {
		doc_rej.destroy()
	}
	ap_rej := doc_rej.root()!.get('additionalProperties') or {
		return error('missing additionalProperties')
	}
	assert_json_bool(ap_rej, false)!

	n_ign := emit_with_options_into(&s, BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .ignore
		allow_null:     false
		max_losses:     16
	}, mut dst)!
	mut doc_ign := cjson.parse(dst[..n_ign], sample_json_limits(), .reject)!
	defer {
		doc_ign.destroy()
	}
	ap_ign := doc_ign.root()!.get('additionalProperties') or {
		return error('missing additionalProperties')
	}
	assert_json_bool(ap_ign, true)!
}

fn test_max_losses_overflow_reports_first_unrepresentable_field() ! {
	specs := [
		schema.FieldSpec{
			id:          10
			name:        'first_lossy'
			kind:        .string_t
			requirement: .required
			max_bytes:   8
		},
		schema.FieldSpec{
			id:          20
			name:        'second_lossy'
			kind:        .bytes_t
			requirement: .optional
			max_bytes:   16
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('Overflow', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	// In .annotated mode, first_lossy adds 1 loss; second_lossy overflows max_losses = 1.
	if mut rep := analyze(&s, .annotated, 1) {
		rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_loss_limit_exceeded
		assert errors.category_of(err) == .limit_exceeded
		f0 := errors.field_at_of(err, 0) or { return error('missing field 0') }
		assert f0.key == 'field'
		assert f0.value == 'first_lossy'
		f1 := errors.field_at_of(err, 1) or { return error('missing field 1') }
		assert f1.key == 'field_id'
		assert f1.value == '10'
		f2 := errors.field_at_of(err, 2) or { return error('missing field 2') }
		assert f2.key == 'overflow_field'
		assert f2.value == 'second_lossy'
		errors.destroy_error(err)
	}
}

fn test_openapi_export_determinism_fingerprint_and_rejections() ! {
	specs_a := [
		schema.FieldSpec{
			id:          1
			name:        'user_id'
			kind:        .u64_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'email'
			kind:        .string_t
			requirement: .optional
			max_bytes:   128
		},
	]
	specs_b := [
		schema.FieldSpec{
			id:          1
			name:        'active'
			kind:        .bool_t
			requirement: .required
			default_val: schema.ScalarDefault{
				kind:   .bool_val
				bool_v: true
			}
		},
	]
	defer {
		unsafe {
			specs_a.free()
			specs_b.free()
		}
	}
	mut sa := schema.new_schema('User', sample_version(), specs_a, sample_limits())!
	defer {
		sa.destroy()
	}
	mut sb := schema.new_schema('Status', sample_version(), specs_b, sample_limits())!
	defer {
		sb.destroy()
	}

	info := OpenApiInfo{
		title:   'Bridge API'
		version: '1.0.0'
		summary: 'Deterministic schema components'
	}
	opts := BridgeOptions{
		mode:           .annotated
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     32
	}

	list1 := [
		NamedSchema{
			name:   'User'
			schema: &sa
		},
		NamedSchema{
			name:   'Status'
			schema: &sb
		},
	]
	list2 := [
		NamedSchema{
			name:   'Status'
			schema: &sb
		},
		NamedSchema{
			name:   'User'
			schema: &sa
		},
	]
	defer {
		unsafe {
			list1.free()
			list2.free()
		}
	}

	mut buf1 := []u8{len: 8192}
	mut buf2 := []u8{len: 8192}
	defer {
		unsafe {
			buf1.free()
			buf2.free()
		}
	}
	n1 := emit_openapi_into(info, list1, opts, mut buf1)!
	n2 := emit_openapi_into(info, list2, opts, mut buf2)!
	assert n1 == n2
	for i := 0; i < n1; i++ {
		assert buf1[i] == buf2[i]
	}

	// Verify OpenAPI 3.1.1 structure, profile version, and exact SHA-256 fingerprint.
	mut doc := cjson.parse(buf1[..n1], sample_json_limits(), .reject)!
	defer {
		doc.destroy()
	}
	root := doc.root()!
	oa_ver := root.get('openapi') or { return error('missing openapi') }
	oa_ver_str := oa_ver.as_string()!
	defer {
		unsafe { oa_ver_str.free() }
	}
	assert oa_ver_str == '3.1.1'
	pv := root.get('x-radoxv-profile-version') or { return error('missing profile version') }
	pv_str := pv.as_string()!
	defer {
		unsafe { pv_str.free() }
	}
	assert pv_str == profile_version

	comps := root.get('components') or { return error('missing components') }
	schemas_obj := comps.get('schemas') or { return error('missing schemas') }
	user_obj := schemas_obj.get('User') or { return error('missing User') }
	fp_view := user_obj.get('x-radoxv-schema-fingerprint') or {
		return error('missing fingerprint')
	}
	fp_emitted := fp_view.as_string()!
	defer {
		unsafe { fp_emitted.free() }
	}
	fp_expected := sa.fingerprint_hex()!
	defer {
		unsafe { fp_expected.free() }
	}
	assert fp_emitted == fp_expected

	// Duplicate schema name rejected cleanly without modifying dst.
	dup := [
		NamedSchema{
			name:   'User'
			schema: &sa
		},
		NamedSchema{
			name:   'User'
			schema: &sb
		},
	]
	defer {
		unsafe { dup.free() }
	}
	fill_sentinel(mut buf2, 0xa5)
	if _ := emit_openapi_into(info, dup, opts, mut buf2) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_schema_name
		errors.destroy_error(err)
	}
	assert is_all_sentinel(buf2, 0xa5)

	// Remote $ref patterns rejected in NamedSchema.name and validate_local_ref.
	remote := [
		NamedSchema{
			name:   'https://evil.example/schema.json'
			schema: &sb
		},
	]
	defer {
		unsafe { remote.free() }
	}
	if _ := emit_openapi_into(info, remote, opts, mut buf2) {
		assert false
	} else {
		assert errors.code_of(err) == err_remote_ref_rejected
		errors.destroy_error(err)
	}
	assert is_all_sentinel(buf2, 0xa5)

	validate_local_ref('#/components/schemas/User')!
	if _ := validate_local_ref('https://example.com/schemas/User.json') {
		assert false
	} else {
		assert errors.code_of(err) == err_remote_ref_rejected
		errors.destroy_error(err)
	}
	if _ := validate_local_ref('#/components/schemas/../Admin') {
		assert false
	} else {
		assert errors.code_of(err) == err_remote_ref_rejected
		errors.destroy_error(err)
	}
}

fn test_f64_finite_bounds_warning_and_codec_overflow() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'ratio'
			kind:        .f64_t
			requirement: .required
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('Float64Check', sample_version(), specs, sample_limits())!
	defer {
		s.destroy()
	}

	mut rep := analyze(&s, .exact, 16)!
	defer {
		rep.destroy()
	}
	assert !rep.exact_values()
	assert !rep.has_blocking_loss()
	assert rep.exact_lexical()
	mut saw_f64 := false
	for i := 0; i < rep.loss_count(); i++ {
		e := rep.loss_at(i)!
		if e.constraint == 'f64_finite_bounds' {
			saw_f64 = true
			assert e.axis == .value_validation
			assert e.severity == .warning
			assert e.field_id == 1
			assert e.path == 'ratio'
		}
	}
	assert saw_f64

	// Mode.exact succeeds for f64_t (non-blocking warning for IEEE-754 binary64 runtimes).
	mut dst := []u8{len: 1024}
	defer {
		unsafe { dst.free() }
	}
	n := emit_into(&s, .exact, mut dst)!
	assert n > 0

	// codec.json accepts finite binary64 max & subnormal, and rejects 1e309 / -1e309.
	parse_and_validate_json_str('{"ratio":1.7976931348623157e308}', &s, .reject)!
	parse_and_validate_json_str('{"ratio":5e-324}', &s, .reject)!
	if _ := parse_and_validate_json_str('{"ratio":1e309}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_non_finite_float
		errors.destroy_error(err)
	}
	if _ := parse_and_validate_json_str('{"ratio":-1e309}', &s, .reject) {
		assert false
	} else {
		assert errors.code_of(err) == cjson.err_non_finite_float
		errors.destroy_error(err)
	}
}

fn test_edge_cases_empty_schema_escaped_names_and_openapi_boundaries() ! {
	// 1. Empty schema (0 fields), zero-length dst, allow_null: true on empty & required-only schemas.
	empty_specs := []schema.FieldSpec{}
	mut empty_s := schema.new_schema('Metadata: v1', sample_version(), empty_specs, sample_limits())!
	defer {
		empty_s.destroy()
	}

	mut empty_rep := analyze(&empty_s, .annotated, max_int)!
	defer {
		empty_rep.destroy()
	}
	assert empty_rep.loss_count() == 0
	assert empty_rep.exact_values() && empty_rep.exact_lexical() && empty_rep.exact_roundtrip()

	mut empty_null_rep := analyze_with_options(&empty_s, BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     true
		max_losses:     8
	})!
	defer {
		empty_null_rep.destroy()
	}
	assert empty_null_rep.has_blocking_loss()
	assert !empty_null_rep.exact_values()

	mut zero_buf := []u8{}
	if _ := emit_into(&empty_s, .exact, mut zero_buf) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}

	// Negative max_losses fails closed.
	if mut neg_rep := analyze(&empty_s, .exact, -5) {
		neg_rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_limits
		errors.destroy_error(err)
	}

	// 2. Schema title "Metadata: v1" (contains "data:") and fields with quotes, backslashes, Unicode, and "$ref".
	special_specs := [
		schema.FieldSpec{
			id:          1
			name:        '\$ref'
			kind:        .bool_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'quote"and\\slash'
			kind:        .string_t
			requirement: .optional
		},
		schema.FieldSpec{
			id:          3
			name:        'café'
			kind:        .u32_t
			requirement: .optional
			default_val: schema.ScalarDefault{
				kind:  .u64_val
				u64_v: 7
			}
		},
	]
	defer {
		unsafe { special_specs.free() }
	}
	mut special_s := schema.new_schema('Metadata: v1', sample_version(), special_specs,
		sample_limits())!
	defer {
		special_s.destroy()
	}

	mut buf := []u8{len: 4096}
	defer {
		unsafe { buf.free() }
	}
	// Exact-mode OpenAPI export succeeds for "Metadata: v1" and preserves provenance extensions.
	oa_info := OpenApiInfo{
		title:   'Edge API'
		version: '0.1.0'
	}
	oa_exact_opts := BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     32
	}
	named_ok := [
		NamedSchema{
			name:   'MetadataV1'
			schema: &special_s
		},
	]
	defer {
		unsafe { named_ok.free() }
	}
	n_oa := emit_openapi_into(oa_info, named_ok, oa_exact_opts, mut buf)!
	mut exact_fit := []u8{len: n_oa}
	defer {
		unsafe { exact_fit.free() }
	}
	n_fit := emit_openapi_into(oa_info, named_ok, oa_exact_opts, mut exact_fit)!
	assert n_fit == n_oa

	mut doc := cjson.parse(exact_fit[..n_fit], sample_json_limits(), .reject)!
	defer {
		doc.destroy()
	}
	comps := doc.root()!.get('components') or { return error('missing components') }
	schemas_obj := comps.get('schemas') or { return error('missing schemas') }
	meta_comp := schemas_obj.get('MetadataV1') or { return error('missing MetadataV1') }
	title_v := meta_comp.get('title') or { return error('missing title') }
	title_s := title_v.as_string()!
	defer {
		unsafe { title_s.free() }
	}
	assert title_s == 'Metadata: v1'

	// 3. Invalid OpenApiInfo, empty schemas list, nil schema pointer, invalid component key.
	fill_sentinel(mut buf, 0xa5)
	if _ := emit_openapi_into(OpenApiInfo{ title: '', version: '1.0.0' }, named_ok, oa_exact_opts, mut
		buf)
	{
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_openapi_info
		errors.destroy_error(err)
	}
	if _ := emit_openapi_into(OpenApiInfo{ title: 'Ok', version: '1\n0' }, named_ok, oa_exact_opts, mut
		buf)
	{
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_openapi_info
		errors.destroy_error(err)
	}
	empty_named := []NamedSchema{}
	if _ := emit_openapi_into(oa_info, empty_named, oa_exact_opts, mut buf) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_openapi_info
		errors.destroy_error(err)
	}
	nil_named := [NamedSchema{
		name: 'NilSchema'
	}]
	defer {
		unsafe { nil_named.free() }
	}
	if _ := emit_openapi_into(oa_info, nil_named, oa_exact_opts, mut buf) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	bad_key := [
		NamedSchema{
			name:   'Bad Key!'
			schema: &special_s
		},
	]
	defer {
		unsafe { bad_key.free() }
	}
	if _ := emit_openapi_into(oa_info, bad_key, oa_exact_opts, mut buf) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_schema_name
		errors.destroy_error(err)
	}
	assert is_all_sentinel(buf, 0xa5)

	// 4. Overflow in exact mode prefers first value_validation field over earlier metadata-only field.
	mixed_specs := [
		schema.FieldSpec{
			id:          1
			name:        'meta_only'
			kind:        .bool_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'real_blocker'
			kind:        .string_t
			requirement: .required
			max_bytes:   4
		},
		schema.FieldSpec{
			id:          3
			name:        'overflow_here'
			kind:        .bytes_t
			requirement: .optional
		},
	]
	defer {
		unsafe { mixed_specs.free() }
	}
	mut mixed_s := schema.new_schema('MixedOverflow', sample_version(), mixed_specs, sample_limits())!
	defer {
		mixed_s.destroy()
	}
	// Exact mode slots: 0=root($), 1=meta_only(field_id), 2=real_blocker(max_bytes), 3=real_blocker(field_id) -> limit 3 overflows!
	if mut ov_rep := analyze(&mixed_s, .exact, 3) {
		ov_rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_loss_limit_exceeded
		f0 := errors.field_at_of(err, 0) or { return error('missing field') }
		assert f0.value == 'real_blocker'
		errors.destroy_error(err)
	}

	// 5. Checked u64 measurement arithmetic boundary.
	assert checked_add_u64(10, 20)! == 30
	if _ := checked_add_u64(max_u64_val, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_encode_failed
		errors.destroy_error(err)
	}
}
