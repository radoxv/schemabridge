module main

import base.errors
import codec.json as cjson
import codec.schema
import drift_v
import schemabridge
import x.json2

fn drift_schema_limits() schema.SchemaLimits {
	return schema.SchemaLimits{
		max_fields:     32
		max_name_bytes: 64
	}
}

fn drift_json_limits() cjson.JsonLimits {
	return cjson.JsonLimits{
		max_bytes:        16384
		max_depth:        32
		max_tokens:       1024
		max_string_bytes: 1024
		max_members:      128
	}
}

fn drift_schema_version() schema.SchemaVersion {
	return schema.SchemaVersion{
		major: 1
		minor: 0
		patch: 0
	}
}

fn parse_mode(s string) !schemabridge.Mode {
	return match s {
		'exact' { .exact }
		'annotated' { .annotated }
		else { error('invalid mode: ${s}') }
	}
}

fn parse_int_policy(s string) !schemabridge.IntPrecisionPolicy {
	return match s {
		'exact_64bit' { .exact_64bit }
		'ieee754_53bit' { .ieee754_53bit }
		else { error('invalid int precision policy: ${s}') }
	}
}

fn parse_unknown_policy(s string) !cjson.UnknownFieldPolicy {
	return match s {
		'reject' { .reject }
		'ignore' { .ignore }
		else { error('invalid unknown field policy: ${s}') }
	}
}

fn json_bool_val(v cjson.JsonView) !bool {
	return v.as_bool()!
}

fn is_sentinel_buf(buf []u8, val u8) bool {
	for i := 0; i < buf.len; i++ {
		if buf[i] != val {
			return false
		}
	}
	return true
}

fn fill_buf(mut buf []u8, val u8) {
	for i := 0; i < buf.len; i++ {
		buf[i] = val
	}
}

fn check_codec_json(raw string, s &schema.Schema, unknown cjson.UnknownFieldPolicy) bool {
	view := unsafe { raw.str.vbytes(raw.len) }
	mut doc := cjson.parse(view, drift_json_limits(), .reject) or {
		errors.destroy_error(err)
		return false
	}
	defer {
		doc.destroy()
	}
	cjson.validate_against_schema(&doc, s, unknown) or {
		errors.destroy_error(err)
		return false
	}
	return true
}

fn snapshot_dst(buf []u8, written int) string {
	mut sum := u64(14695981039346656037)
	for i := 0; i < buf.len; i++ {
		sum ^= u64(buf[i])
		sum *= u64(1099511628211)
	}
	return 'w=${written},h=${sum}'
}

fn run_schemabridge_core_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	lim := drift_schema_limits()
	ver := drift_schema_version()

	mut ok := true
	mut err_code := ''
	mut category := ''
	mut int_out := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut text_out := ''
	mut observed_writes := []string{cap: 1}
	mut dst := []u8{len: 8192}
	fill_buf(mut dst, 0xa5)
	mut written := 0
	mut dst_before := snapshot_dst(dst, 0)
	mut dst_after := ''

	defer {
		unsafe {
			if ctx.in_mutation && observed_writes.cap > 0 {
				observed_writes.free()
			}
			dst.free()
			dst_before.free()
			if dst_after != '' {
				dst_after.free()
			}
		}
	}

	match op {
		'exact_export_determinism' {
			mode := parse_mode(ctx.when_str(case_id, 'mode')!)!
			f1 := schema.FieldSpec{
				id:          1
				name:        'zeta'
				kind:        .u32_t
				requirement: .required
			}
			f2 := schema.FieldSpec{
				id:          2
				name:        'alpha'
				kind:        .bool_t
				requirement: .required
			}
			specs1 := [f1, f2]
			specs2 := [f2, f1]
			defer {
				unsafe {
					specs1.free()
					specs2.free()
				}
			}
			mut s1 := schema.new_schema('Det', ver, specs1, lim)!
			defer {
				s1.destroy()
			}
			mut s2 := schema.new_schema('Det', ver, specs2, lim)!
			defer {
				s2.destroy()
			}
			mut rep := schemabridge.analyze(&s1, mode, 16)!
			defer {
				rep.destroy()
			}
			bool_out = rep.exact_values() && !rep.exact_lexical() && !rep.exact_roundtrip()
			n1 := schemabridge.emit_into(&s1, mode, mut dst)!
			written = n1
			observed_writes << 'dst'
			mut dst2 := []u8{len: 8192}
			defer {
				unsafe { dst2.free() }
			}
			n2 := schemabridge.emit_into(&s2, mode, mut dst2)!
			mut same := n1 == n2
			if same {
				for i := 0; i < n1; i++ {
					if dst[i] != dst2[i] {
						same = false
						break
					}
				}
			}
			bool_sec = same
			mut doc := cjson.parse(dst[..n1], drift_json_limits(), .reject)!
			defer {
				doc.destroy()
			}
			ds := doc.root()!.get('\$schema') or { return error('missing \$schema') }
			text_out = ds.as_string()!
		}
		'utf8_max_bytes_exact' {
			mode := parse_mode(ctx.when_str(case_id, 'mode')!)!
			mb := u64(ctx.when_int(case_id, 'limit')!)
			specs := [
				schema.FieldSpec{
					id:          1
					name:        'label'
					kind:        .string_t
					requirement: .required
					max_bytes:   mb
				},
			]
			defer {
				unsafe { specs.free() }
			}
			mut s := schema.new_schema('Utf8Bound', ver, specs, lim)!
			defer {
				s.destroy()
			}
			if n := schemabridge.emit_into(&s, mode, mut dst) {
				written = n
				observed_writes << 'dst'
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
				bool_out = is_sentinel_buf(dst, 0xa5)
			}
		}
		'utf8_max_bytes_annotated' {
			mode := parse_mode(ctx.when_str(case_id, 'mode')!)!
			mb := u64(ctx.when_int(case_id, 'limit')!)
			specs := [
				schema.FieldSpec{
					id:          1
					name:        'label'
					kind:        .string_t
					requirement: .required
					max_bytes:   mb
				},
			]
			defer {
				unsafe { specs.free() }
			}
			mut s := schema.new_schema('Utf8Bound', ver, specs, lim)!
			defer {
				s.destroy()
			}
			n := schemabridge.emit_into(&s, mode, mut dst)!
			written = n
			observed_writes << 'dst'
			mut doc := cjson.parse(dst[..n], drift_json_limits(), .reject)!
			defer {
				doc.destroy()
			}
			props := doc.root()!.get('properties') or { return error('missing properties') }
			lp := props.get('label') or { return error('missing label') }
			mb_v := lp.get('x-radoxv-max-bytes') or { return error('missing x-radoxv-max-bytes') }
			int_out = i64(mb_v.as_u64()!)
			bool_out = lp.get('maxLength') == none
			bool_sec = !check_codec_json('{"label":"èèè"}', &s, .reject)
				&& check_codec_json('{"label":"èè"}', &s, .reject)
		}
		'null_policy_parity' {
			flag_any := ctx.when_any(case_id, 'flag')!
			if flag_any !is bool {
				return error('expected bool flag')
			}
			allow_null := flag_any as bool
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
			]
			defer {
				unsafe { specs.free() }
			}
			mut s := schema.new_schema('NullParity', ver, specs, lim)!
			defer {
				s.destroy()
			}
			bool_out = check_codec_json('{"id":1}', &s, .reject)
				&& !check_codec_json('{"id":1,"note":null}', &s, .reject)
			opts := schemabridge.BridgeOptions{
				mode:           .exact
				int_precision:  .exact_64bit
				unknown_fields: .reject
				allow_null:     allow_null
				max_losses:     16
			}
			if n := schemabridge.emit_with_options_into(&s, opts, mut dst) {
				written = n
				observed_writes << 'dst'
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
				bool_sec = is_sentinel_buf(dst, 0xa5)
			}
		}
		'int64_precision_53bit' {
			ip := parse_int_policy(ctx.when_str(case_id, 'policy')!)!
			specs_u := [
				schema.FieldSpec{
					id:          1
					name:        'big_u'
					kind:        .u64_t
					requirement: .required
				},
			]
			specs_i := [
				schema.FieldSpec{
					id:          1
					name:        'big_i'
					kind:        .i64_t
					requirement: .required
				},
			]
			defer {
				unsafe {
					specs_u.free()
					specs_i.free()
				}
			}
			mut su := schema.new_schema('BigU', ver, specs_u, lim)!
			defer {
				su.destroy()
			}
			mut si := schema.new_schema('BigI', ver, specs_i, lim)!
			defer {
				si.destroy()
			}
			opts := schemabridge.BridgeOptions{
				mode:           .exact
				int_precision:  ip
				unknown_fields: .reject
				allow_null:     false
				max_losses:     16
			}
			mut i64_blocked := false
			if _ := schemabridge.emit_with_options_into(&si, opts, mut dst) {
			} else {
				i64_blocked = errors.code_of(err) == schemabridge.err_exact_loss
				errors.destroy_error(err)
			}
			if n := schemabridge.emit_with_options_into(&su, opts, mut dst) {
				written = n
				observed_writes << 'dst'
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
				bool_out = i64_blocked && is_sentinel_buf(dst, 0xa5)
			}
		}
		'int64_precision_64bit' {
			ip := parse_int_policy(ctx.when_str(case_id, 'policy')!)!
			specs := [
				schema.FieldSpec{
					id:          1
					name:        'big_i'
					kind:        .i64_t
					requirement: .required
				},
				schema.FieldSpec{
					id:          2
					name:        'big_u'
					kind:        .u64_t
					requirement: .required
				},
			]
			defer {
				unsafe { specs.free() }
			}
			mut s := schema.new_schema('BigInt', ver, specs, lim)!
			defer {
				s.destroy()
			}
			opts := schemabridge.BridgeOptions{
				mode:           .exact
				int_precision:  ip
				unknown_fields: .reject
				allow_null:     false
				max_losses:     16
			}
			mut rep := schemabridge.analyze_with_options(&s, opts)!
			defer {
				rep.destroy()
			}
			bool_out = rep.exact_values()
			bool_sec = rep.has_blocking_loss()
			n := schemabridge.emit_with_options_into(&s, opts, mut dst)!
			written = n
			observed_writes << 'dst'
		}
		'f32_and_bytes_annotated' {
			mode := parse_mode(ctx.when_str(case_id, 'mode')!)!
			f32_specs := [
				schema.FieldSpec{
					id:          1
					name:        'ratio'
					kind:        .f32_t
					requirement: .required
				},
			]
			bytes_specs := [
				schema.FieldSpec{
					id:          2
					name:        'raw'
					kind:        .bytes_t
					requirement: .optional
				},
			]
			specs := [f32_specs[0], bytes_specs[0]]
			defer {
				unsafe {
					f32_specs.free()
					bytes_specs.free()
					specs.free()
				}
			}
			mut s_f32 := schema.new_schema('OnlyF32', ver, f32_specs, lim)!
			defer {
				s_f32.destroy()
			}
			mut s_bytes := schema.new_schema('OnlyBytes', ver, bytes_specs, lim)!
			defer {
				s_bytes.destroy()
			}
			mut s := schema.new_schema('LossyTypes', ver, specs, lim)!
			defer {
				s.destroy()
			}
			mut rep_f32 := schemabridge.analyze(&s_f32, .exact, 16)!
			defer {
				rep_f32.destroy()
			}
			mut rep_bytes := schemabridge.analyze(&s_bytes, .exact, 16)!
			defer {
				rep_bytes.destroy()
			}
			bool_out = rep_f32.has_blocking_loss() && rep_bytes.has_blocking_loss()
			n := schemabridge.emit_into(&s, mode, mut dst)!
			written = n
			observed_writes << 'dst'
			mut doc := cjson.parse(dst[..n], drift_json_limits(), .reject)!
			defer {
				doc.destroy()
			}
			props := doc.root()!.get('properties') or { return error('missing properties') }
			raw_p := props.get('raw') or { return error('missing raw') }
			ratio_p := props.get('ratio') or { return error('missing ratio') }
			bool_sec = raw_p.get('contentEncoding') == none && ratio_p.get('minimum') == none
				&& ratio_p.get('maximum') == none
			xt := raw_p.get('x-radoxv-type') or { return error('missing x-radoxv-type') }
			text_out = xt.as_string()!
		}
		'f64_finite_bounds_warning' {
			mode := parse_mode(ctx.when_str(case_id, 'mode')!)!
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
			mut s := schema.new_schema('Float64Rec', ver, specs, lim)!
			defer {
				s.destroy()
			}
			mut rep := schemabridge.analyze(&s, mode, 16)!
			defer {
				rep.destroy()
			}
			bool_out = !rep.exact_values() && !rep.has_blocking_loss()
			for i := 0; i < rep.loss_count(); i++ {
				e := rep.loss_at(i)!
				if e.constraint == 'f64_finite_bounds' {
					text_out = e.constraint.clone()
					break
				}
			}
			n := schemabridge.emit_into(&s, mode, mut dst)!
			written = n
			observed_writes << 'dst'
			bool_sec = check_codec_json('{"ratio":1.7976931348623157e308}', &s, .reject)
				&& !check_codec_json('{"ratio":1e309}', &s, .reject)
		}
		'unknown_field_policy' {
			ufp := parse_unknown_policy(ctx.when_str(case_id, 'policy')!)!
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
			mut s := schema.new_schema('UnkPol', ver, specs, lim)!
			defer {
				s.destroy()
			}
			n := schemabridge.emit_with_options_into(&s, schemabridge.BridgeOptions{
				mode:           .exact
				int_precision:  .exact_64bit
				unknown_fields: ufp
				allow_null:     false
				max_losses:     16
			}, mut dst)!
			written = n
			observed_writes << 'dst'
			mut doc := cjson.parse(dst[..n], drift_json_limits(), .reject)!
			defer {
				doc.destroy()
			}
			ap := doc.root()!.get('additionalProperties') or {
				return error('missing additionalProperties')
			}
			bool_out = json_bool_val(ap)!

			mut dst2 := []u8{len: 2048}
			defer {
				unsafe { dst2.free() }
			}
			n2 := schemabridge.emit_with_options_into(&s, schemabridge.BridgeOptions{
				mode:           .exact
				int_precision:  .exact_64bit
				unknown_fields: .ignore
				allow_null:     false
				max_losses:     16
			}, mut dst2)!
			mut doc2 := cjson.parse(dst2[..n2], drift_json_limits(), .reject)!
			defer {
				doc2.destroy()
			}
			ap2 := doc2.root()!.get('additionalProperties') or {
				return error('missing additionalProperties')
			}
			bool_sec = json_bool_val(ap2)!

			if mut r_bad := schemabridge.analyze_with_options(&s, schemabridge.BridgeOptions{
				mode:           .exact
				int_precision:  .exact_64bit
				unknown_fields: .unset
				max_losses:     16
			}) {
				r_bad.destroy()
			} else {
				text_out = '${errors.code_of(err)}'
				errors.destroy_error(err)
			}
		}
		'max_losses_overflow' {
			max_l := int(ctx.when_int(case_id, 'limit')!)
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
					kind:        .string_t
					requirement: .optional
					max_bytes:   16
				},
			]
			defer {
				unsafe { specs.free() }
			}
			mut s := schema.new_schema('Over', ver, specs, lim)!
			defer {
				s.destroy()
			}
			if mut rep := schemabridge.analyze(&s, .annotated, max_l) {
				rep.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				if fv := errors.field_at_of(err, 0) {
					text_out = fv.value.clone()
				}
				errors.destroy_error(err)
			}
		}
		'buffer_short_by_one' {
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
			mut s := schema.new_schema('Buf', ver, specs, lim)!
			defer {
				s.destroy()
			}
			mut probe := []u8{len: 2048}
			defer {
				unsafe { probe.free() }
			}
			exact_len := schemabridge.emit_into(&s, .exact, mut probe)!
			mut short := []u8{len: exact_len - 1}
			defer {
				unsafe { short.free() }
			}
			fill_buf(mut short, 0xa5)
			unsafe { dst_before.free() }
			dst_before = snapshot_dst(short, 0)
			if n := schemabridge.emit_into(&s, .exact, mut short) {
				written = n
				observed_writes << 'dst'
				dst_after = snapshot_dst(short, n)
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
				bool_out = is_sentinel_buf(short, 0xa5)
				dst_after = snapshot_dst(short, 0)
			}
		}
		'openapi_deterministic' {
			mode := parse_mode(ctx.when_str(case_id, 'mode')!)!
			specs_a := [
				schema.FieldSpec{
					id:          1
					name:        'id'
					kind:        .u32_t
					requirement: .required
				},
			]
			specs_b := [
				schema.FieldSpec{
					id:          1
					name:        'ok'
					kind:        .bool_t
					requirement: .required
				},
			]
			defer {
				unsafe {
					specs_a.free()
					specs_b.free()
				}
			}
			mut sa := schema.new_schema('Order', ver, specs_a, lim)!
			defer {
				sa.destroy()
			}
			mut sb := schema.new_schema('Ack', ver, specs_b, lim)!
			defer {
				sb.destroy()
			}
			info := schemabridge.OpenApiInfo{
				title:   'Orders'
				version: '1.0.0'
			}
			opts := schemabridge.BridgeOptions{
				mode:           mode
				int_precision:  .exact_64bit
				unknown_fields: .reject
				allow_null:     false
				max_losses:     32
			}
			l1 := [
				schemabridge.NamedSchema{
					name:   'Order'
					schema: &sa
				},
				schemabridge.NamedSchema{
					name:   'Ack'
					schema: &sb
				},
			]
			l2 := [
				schemabridge.NamedSchema{
					name:   'Ack'
					schema: &sb
				},
				schemabridge.NamedSchema{
					name:   'Order'
					schema: &sa
				},
			]
			defer {
				unsafe {
					l1.free()
					l2.free()
				}
			}
			n1 := schemabridge.emit_openapi_into(info, l1, opts, mut dst)!
			written = n1
			observed_writes << 'dst'
			mut dst2 := []u8{len: 8192}
			defer {
				unsafe { dst2.free() }
			}
			n2 := schemabridge.emit_openapi_into(info, l2, opts, mut dst2)!
			mut same := n1 == n2
			if same {
				for i := 0; i < n1; i++ {
					if dst[i] != dst2[i] {
						same = false
						break
					}
				}
			}
			bool_out = same
			mut doc := cjson.parse(dst[..n1], drift_json_limits(), .reject)!
			defer {
				doc.destroy()
			}
			root := doc.root()!
			oav := root.get('openapi') or { return error('missing openapi') }
			pv := root.get('x-radoxv-profile-version') or { return error('missing profile') }
			comps := root.get('components') or { return error('missing components') }
			schemas_obj := comps.get('schemas') or { return error('missing schemas') }
			ord := schemas_obj.get('Order') or { return error('missing Order') }
			fpv := ord.get('x-radoxv-schema-fingerprint') or { return error('missing fp') }
			fp_emitted := fpv.as_string()!
			defer {
				unsafe { fp_emitted.free() }
			}
			fp_exp := sa.fingerprint_hex()!
			defer {
				unsafe { fp_exp.free() }
			}
			bool_sec = fp_emitted == fp_exp
			oa_s := oav.as_string()!
			defer {
				unsafe { oa_s.free() }
			}
			pv_s := pv.as_string()!
			defer {
				unsafe { pv_s.free() }
			}
			text_out = '${oa_s}|${pv_s}'
		}
		'openapi_duplicate_name' {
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
			mut s := schema.new_schema('Dup', ver, specs, lim)!
			defer {
				s.destroy()
			}
			info := schemabridge.OpenApiInfo{
				title:   'Dup'
				version: '1.0.0'
			}
			opts := schemabridge.strict_options(.annotated, 16)
			dup := [
				schemabridge.NamedSchema{
					name:   'Same'
					schema: &s
				},
				schemabridge.NamedSchema{
					name:   'Same'
					schema: &s
				},
			]
			defer {
				unsafe { dup.free() }
			}
			if n := schemabridge.emit_openapi_into(info, dup, opts, mut dst) {
				written = n
				observed_writes << 'dst'
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
				bool_out = is_sentinel_buf(dst, 0xa5)
			}
		}
		'openapi_remote_ref' {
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
			mut s := schema.new_schema('Remote', ver, specs, lim)!
			defer {
				s.destroy()
			}
			info := schemabridge.OpenApiInfo{
				title:   'Ref'
				version: '1.0.0'
			}
			opts := schemabridge.strict_options(.annotated, 16)
			bad := [
				schemabridge.NamedSchema{
					name:   'https://example.invalid/remote.json'
					schema: &s
				},
			]
			defer {
				unsafe { bad.free() }
			}
			if n := schemabridge.emit_openapi_into(info, bad, opts, mut dst) {
				written = n
				observed_writes << 'dst'
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
				bool_out = is_sentinel_buf(dst, 0xa5)
			}
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	if dst_after == '' {
		dst_after = snapshot_dst(dst, written)
	}
	mut dst_frame := map[string]json2.Any{}
	dst_frame['before'] = json2.Any(dst_before)
	dst_frame['after'] = json2.Any(dst_after)
	mut frame_map := map[string]json2.Any{}
	frame_map['dst'] = json2.Any(dst_frame)
	frame_json := json2.Any(frame_map).json_str()
	defer {
		unsafe {
			frame_json.free()
			dst_frame.free()
			frame_map.free()
		}
	}
	ctx.check_frame(case_id, frame_json)!

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['text_output'] = json2.Any(text_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			obs.free()
			obs_map.free()
			if err_code != '' {
				err_code.free()
			}
			if text_out != '' {
				text_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_schemabridge_core_contract() ! {
	cases := [
		'exact-schema-export-and-determinism',
		'exact-rejects-utf8-max-bytes',
		'annotated-preserves-max-bytes-without-maxlength',
		'null-rejected-vs-absent-and-allow-null-loss',
		'int64-precision-policy-53bit-blocks-exact',
		'int64-precision-policy-64bit-allows-exact',
		'f32-and-bytes-blocking-losses-no-base64',
		'f64-finite-bounds-warning-and-exact-export',
		'unknown-field-policy-reject-vs-ignore-and-unset',
		'max-losses-overflow-reports-first-field',
		'buffer-short-by-one-byte-atomic',
		'openapi-311-deterministic-and-fingerprint',
		'openapi-rejects-duplicate-name',
		'openapi-rejects-remote-ref',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'schemabridge-core'
		test:     'tools.drift.tests.schemabridge_core_drift_test#test_schemabridge_core_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_schemabridge_core_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
