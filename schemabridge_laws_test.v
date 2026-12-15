module schemabridge

import base.errors
import codec.schema

fn law_limits() schema.SchemaLimits {
	return schema.SchemaLimits{
		max_fields:     32
		max_name_bytes: 64
	}
}

fn law_version() schema.SchemaVersion {
	return schema.SchemaVersion{
		major: 2
		minor: 0
		patch: 1
	}
}

fn check_exact_buffer_atomicity(s &schema.Schema, opts BridgeOptions) ! {
	mut big := []u8{len: 8192}
	defer {
		unsafe { big.free() }
	}
	exact_len := emit_with_options_into(s, opts, mut big)!
	assert exact_len > 0

	// Short by 1 byte MUST fail with err_buffer_too_small and leave sentinel untouched.
	mut short := []u8{len: exact_len - 1}
	defer {
		unsafe { short.free() }
	}
	for i := 0; i < short.len; i++ {
		short[i] = 0xa5
	}
	if _ := emit_with_options_into(s, opts, mut short) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	for i := 0; i < short.len; i++ {
		assert short[i] == 0xa5
	}

	// Exact capacity MUST succeed and match big[..exact_len] byte-for-byte.
	mut fit := []u8{len: exact_len}
	defer {
		unsafe { fit.free() }
	}
	fit_len := emit_with_options_into(s, opts, mut fit)!
	assert fit_len == exact_len
	for i := 0; i < exact_len; i++ {
		assert fit[i] == big[i]
	}
}

fn test_law_atomic_buffer_short_by_one_byte() ! {
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'zeta'
			kind:        .i32_t
			requirement: .required
			default_val: schema.ScalarDefault{
				kind:  .i64_val
				i64_v: -7
			}
		},
		schema.FieldSpec{
			id:          2
			name:        'alpha'
			kind:        .string_t
			requirement: .optional
			max_bytes:   32
		},
		schema.FieldSpec{
			id:          3
			name:        'score'
			kind:        .f64_t
			requirement: .deprecated
			default_val: schema.ScalarDefault{
				kind:  .f64_val
				f64_v: 12.5
			}
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('AtomicTest', law_version(), specs, law_limits())!
	defer {
		s.destroy()
	}

	ann_opts := BridgeOptions{
		mode:           .annotated
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     32
	}
	check_exact_buffer_atomicity(&s, ann_opts)!

	// Also verify OpenAPI short-by-1-byte atomicity.
	info := OpenApiInfo{
		title:   'Atomicity API'
		version: '0.1.0'
	}
	named := [
		NamedSchema{
			name:   'AtomicTest'
			schema: &s
		},
	]
	defer {
		unsafe { named.free() }
	}
	mut big := []u8{len: 8192}
	defer {
		unsafe { big.free() }
	}
	oa_len := emit_openapi_into(info, named, ann_opts, mut big)!
	mut short := []u8{len: oa_len - 1}
	defer {
		unsafe { short.free() }
	}
	for i := 0; i < short.len; i++ {
		short[i] = 0xa5
	}
	if _ := emit_openapi_into(info, named, ann_opts, mut short) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	for i := 0; i < short.len; i++ {
		assert short[i] == 0xa5
	}
}

fn test_law_byte_for_byte_determinism_under_permutation() ! {
	f1 := schema.FieldSpec{
		id:          10
		name:        'zeta'
		kind:        .u32_t
		requirement: .required
	}
	f2 := schema.FieldSpec{
		id:          20
		name:        'alpha'
		kind:        .bool_t
		requirement: .required
	}
	f3 := schema.FieldSpec{
		id:          30
		name:        'middle'
		kind:        .string_t
		requirement: .optional
	}
	specs_a := [f1, f2, f3]
	specs_b := [f3, f1, f2]
	defer {
		unsafe {
			specs_a.free()
			specs_b.free()
		}
	}
	mut s1 := schema.new_schema('Det', law_version(), specs_a, law_limits())!
	defer {
		s1.destroy()
	}
	mut s2 := schema.new_schema('Det', law_version(), specs_b, law_limits())!
	defer {
		s2.destroy()
	}

	mut out1 := []u8{len: 4096}
	mut out2 := []u8{len: 4096}
	mut out3 := []u8{len: 4096}
	defer {
		unsafe {
			out1.free()
			out2.free()
			out3.free()
		}
	}
	n1 := emit_into(&s1, .exact, mut out1)!
	n2 := emit_into(&s1, .exact, mut out2)!
	n3 := emit_into(&s2, .exact, mut out3)!
	assert n1 == n2 && n2 == n3
	for i := 0; i < n1; i++ {
		assert out1[i] == out2[i]
		assert out2[i] == out3[i]
	}
}

fn test_law_lsan_probe_loss_at_error_paths_and_idempotent_destroy() ! {
	// Explicit LSan probe targeting vlang/v#32124 (&T methods returning !LossEntry),
	// structured error destruction, and idempotent MappingReport.destroy().
	specs := [
		schema.FieldSpec{
			id:          1
			name:        'ts'
			kind:        .i64_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'payload'
			kind:        .bytes_t
			requirement: .optional
			max_bytes:   64
		},
		schema.FieldSpec{
			id:          3
			name:        'temp'
			kind:        .f32_t
			requirement: .deprecated
			default_val: schema.ScalarDefault{
				kind:  .f64_val
				f64_v: 21.5
			}
		},
	]
	defer {
		unsafe { specs.free() }
	}
	mut s := schema.new_schema('Probe', law_version(), specs, law_limits())!
	defer {
		s.destroy()
	}

	for _ in 0 .. 16 {
		mut rep := analyze(&s, .exact, 32)!
		cnt := rep.loss_count()
		assert cnt > 0
		for idx := 0; idx < cnt; idx++ {
			entry := rep.loss_at(idx)!
			assert entry.axis != .unset
			assert entry.severity != .unset
			assert entry.constraint != ''
			assert entry.reason != ''
		}
		if _ := rep.loss_at(-1) {
			assert false
		} else {
			assert errors.code_of(err) == err_out_of_bounds
			errors.destroy_error(err)
		}
		if _ := rep.loss_at(cnt) {
			assert false
		} else {
			assert errors.code_of(err) == err_out_of_bounds
			errors.destroy_error(err)
		}
		// Idempotent destroy called multiple times.
		rep.destroy()
		rep.destroy()
		assert !rep.is_valid()
		assert rep.loss_count() == 0
		if _ := rep.loss_at(0) {
			assert false
		} else {
			assert errors.code_of(err) == err_uninitialized
			errors.destroy_error(err)
		}
	}
}
