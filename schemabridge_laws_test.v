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

fn fill_law_sentinel(mut buf []u8, val u8) {
	for i := 0; i < buf.len; i++ {
		buf[i] = val
	}
}

fn all_law_sentinel(buf []u8, val u8) bool {
	for i := 0; i < buf.len; i++ {
		if buf[i] != val {
			return false
		}
	}
	return true
}

const catalog_test_names = [
	'k63',
	'k62',
	'k61',
	'k60',
	'k59',
	'k58',
	'k57',
	'k56',
	'k55',
	'k54',
	'k53',
	'k52',
	'k51',
	'k50',
	'k49',
	'k48',
	'k47',
	'k46',
	'k45',
	'k44',
	'k43',
	'k42',
	'k41',
	'k40',
	'k39',
	'k38',
	'k37',
	'k36',
	'k35',
	'k34',
	'k33',
	'k32',
	'k31',
	'k30',
	'k29',
	'k28',
	'k27',
	'k26',
	'k25',
	'k24',
	'k23',
	'k22',
	'k21',
	'k20',
	'k19',
	'k18',
	'k17',
	'k16',
	'k15',
	'k14',
	'k13',
	'k12',
	'k11',
	'k10',
	'k09',
	'k08',
	'k07',
	'k06',
	'k05',
	'k04',
	'k03',
	'k02',
	'k01',
	'k00',
]!

const scrambled_test_names = ['m', 'a', 'z', 'd', 'b', 'y', 'c', 'x']!

fn check_scrambled_heapsort(sz int, sa &schema.Schema) ! {
	mut sc_specs := []schema.FieldSpec{cap: sz}
	mut sc_named := []NamedSchema{cap: sz}
	defer {
		unsafe {
			sc_specs.free()
			sc_named.free()
		}
	}
	for i := 0; i < sz; i++ {
		sc_specs << schema.FieldSpec{
			id:          u32(i + 1)
			name:        scrambled_test_names[i]
			kind:        .bool_t
			requirement: .required
		}
		sc_named << NamedSchema{
			name:   scrambled_test_names[i]
			schema: unsafe { sa }
		}
	}
	mut s_sc := schema.new_schema('Scram', law_version(), sc_specs, law_limits())!
	defer {
		s_sc.destroy()
	}
	f_idx := build_sorted_field_indices(&s_sc)!
	defer {
		if f_idx.cap > 0 {
			unsafe { f_idx.free() }
		}
	}
	assert f_idx.len == sz
	for i := 1; i < f_idx.len; i++ {
		prev_f := s_sc.field_at(f_idx[i - 1])!
		cur_f := s_sc.field_at(f_idx[i])!
		assert compare_utf8_bytes(prev_f.name, cur_f.name) < 0
	}
	s_idx := build_sorted_schema_indices(sc_named)
	defer {
		if s_idx.cap > 0 {
			unsafe { s_idx.free() }
		}
	}
	assert s_idx.len == sz
	for i := 1; i < s_idx.len; i++ {
		assert compare_utf8_bytes(sc_named[s_idx[i - 1]].name, sc_named[s_idx[i]].name) < 0
	}
}

fn check_large_openapi_catalog(sa &schema.Schema, sb &schema.Schema) ! {
	n_items := catalog_test_names.len
	mut named_rev := []NamedSchema{cap: n_items}
	mut named_fwd := []NamedSchema{cap: n_items}
	defer {
		unsafe {
			named_rev.free()
			named_fwd.free()
		}
	}
	for i := 0; i < n_items; i++ {
		named_rev << NamedSchema{
			name:   catalog_test_names[i]
			schema: unsafe { sa }
		}
		named_fwd << NamedSchema{
			name:   catalog_test_names[n_items - 1 - i]
			schema: unsafe { sa }
		}
	}
	info := OpenApiInfo{
		title:   'Catalog'
		version: '1.0.0'
	}
	oa_opts := strict_options(.annotated, 64)
	mut oa_rev := []u8{len: 65536}
	mut oa_fwd := []u8{len: 65536}
	defer {
		unsafe {
			oa_rev.free()
			oa_fwd.free()
		}
	}
	onr := emit_openapi_into(info, named_rev, oa_opts, mut oa_rev)!
	onf := emit_openapi_into(info, named_fwd, oa_opts, mut oa_fwd)!
	assert onr == onf
	for i := 0; i < onr; i++ {
		assert oa_rev[i] == oa_fwd[i]
	}

	// Late duplicate in a 65-item catalog rejected cleanly with buffer untouched.
	mut dup_cat := []NamedSchema{cap: n_items + 1}
	defer {
		unsafe { dup_cat.free() }
	}
	for i := 0; i < n_items; i++ {
		dup_cat << NamedSchema{
			name:   catalog_test_names[i]
			schema: unsafe { sa }
		}
	}
	dup_cat << NamedSchema{
		name:   'k31'
		schema: unsafe { sb }
	}
	fill_law_sentinel(mut oa_fwd, 0xa5)
	if _ := emit_openapi_into(info, dup_cat, oa_opts, mut oa_fwd) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_schema_name
		errors.destroy_error(err)
	}
	assert all_law_sentinel(oa_fwd, 0xa5)
}

fn test_law_mapping_report_determinism_and_large_catalog_ordering() ! {
	// 1. MappingReport entries are identical under FieldSpec permutation.
	f1 := schema.FieldSpec{
		id:          10
		name:        'zeta'
		kind:        .i64_t
		requirement: .required
	}
	f2 := schema.FieldSpec{
		id:          20
		name:        'alpha'
		kind:        .string_t
		requirement: .optional
		max_bytes:   8
	}
	f3 := schema.FieldSpec{
		id:          30
		name:        'middle'
		kind:        .f32_t
		requirement: .deprecated
	}
	pa := [f1, f2, f3]
	pb := [f3, f1, f2]
	defer {
		unsafe {
			pa.free()
			pb.free()
		}
	}
	mut sa := schema.new_schema('RepDet', law_version(), pa, law_limits())!
	defer {
		sa.destroy()
	}
	mut sb := schema.new_schema('RepDet', law_version(), pb, law_limits())!
	defer {
		sb.destroy()
	}
	mut ra := analyze(&sa, .exact, 64)!
	defer {
		ra.destroy()
	}
	mut rb := analyze(&sb, .exact, 64)!
	defer {
		rb.destroy()
	}
	assert ra.loss_count() == rb.loss_count()
	for i := 0; i < ra.loss_count(); i++ {
		ea := ra.loss_at(i)!
		eb := rb.loss_at(i)!
		assert ea.field_id == eb.field_id
		assert ea.path == eb.path
		assert ea.constraint == eb.constraint
		assert ea.axis == eb.axis
		assert ea.severity == eb.severity
	}

	// 2. Large reversed field catalog & OpenAPI component catalog determinism + O(M) duplicate rejection.
	big_lim := schema.SchemaLimits{
		max_fields:     128
		max_name_bytes: 64
	}
	n_items := catalog_test_names.len
	mut rev_specs := []schema.FieldSpec{cap: n_items}
	mut fwd_specs := []schema.FieldSpec{cap: n_items}
	defer {
		unsafe {
			rev_specs.free()
			fwd_specs.free()
		}
	}
	for i := 0; i < n_items; i++ {
		rev_specs << schema.FieldSpec{
			id:          u32(i + 1)
			name:        catalog_test_names[i]
			kind:        .u32_t
			requirement: .required
		}
		fwd_specs << schema.FieldSpec{
			id:          u32(n_items - i)
			name:        catalog_test_names[n_items - 1 - i]
			kind:        .u32_t
			requirement: .required
		}
	}
	mut s_rev := schema.new_schema('BigFields', law_version(), rev_specs, big_lim)!
	defer {
		s_rev.destroy()
	}
	mut s_fwd := schema.new_schema('BigFields', law_version(), fwd_specs, big_lim)!
	defer {
		s_fwd.destroy()
	}
	mut out_rev := []u8{len: 16384}
	mut out_fwd := []u8{len: 16384}
	defer {
		unsafe {
			out_rev.free()
			out_fwd.free()
		}
	}
	nr := emit_into(&s_rev, .exact, mut out_rev)!
	nf := emit_into(&s_fwd, .exact, mut out_fwd)!
	assert nr == nf
	for i := 0; i < nr; i++ {
		assert out_rev[i] == out_fwd[i]
	}

	// Directly verify heapsort ascending UTF-8 order on 64-field schema AND scrambled small sizes.
	sorted_64 := build_sorted_field_indices(&s_rev)!
	defer {
		if sorted_64.cap > 0 {
			unsafe { sorted_64.free() }
		}
	}
	assert sorted_64.len == n_items
	for i := 0; i < n_items; i++ {
		f := s_rev.field_at(sorted_64[i])!
		assert f.name == catalog_test_names[n_items - 1 - i]
	}

	// Verify emitted JSON bytes carry sorted required array starting at k00..k63.
	req_marker := '"required":["k00","k01","k02"'
	out_view := unsafe { tos(out_rev.data, nr) }
	assert out_view.contains(req_marker)

	check_scrambled_heapsort(1, &sa)!
	check_scrambled_heapsort(2, &sa)!
	check_scrambled_heapsort(3, &sa)!
	check_scrambled_heapsort(5, &sa)!
	check_scrambled_heapsort(8, &sa)!

	check_large_openapi_catalog(&sa, &sb)!
}

fn test_law_openapi_partial_failure_atomicity_and_lsan_cleanup() ! {
	ok_specs := [
		schema.FieldSpec{
			id:          1
			name:        'flag'
			kind:        .bool_t
			requirement: .required
		},
	]
	lossy_specs := [
		schema.FieldSpec{
			id:          1
			name:        'raw'
			kind:        .bytes_t
			requirement: .required
			max_bytes:   16
		},
	]
	defer {
		unsafe {
			ok_specs.free()
			lossy_specs.free()
		}
	}
	mut s_ok := schema.new_schema('OkComp', law_version(), ok_specs, law_limits())!
	defer {
		s_ok.destroy()
	}
	mut s_lossy := schema.new_schema('LossyComp', law_version(), lossy_specs, law_limits())!
	defer {
		s_lossy.destroy()
	}
	info := OpenApiInfo{
		title:   'PartialFail'
		version: '1.0.0'
	}
	exact_opts := BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     16
	}
	tiny_opts := BridgeOptions{
		mode:           .annotated
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     1
	}
	pair_lossy := [
		NamedSchema{
			name:   'A_Ok'
			schema: &s_ok
		},
		NamedSchema{
			name:   'B_Lossy'
			schema: &s_lossy
		},
	]
	pair_dup := [
		NamedSchema{
			name:   'Same'
			schema: &s_lossy
		},
		NamedSchema{
			name:   'Same'
			schema: &s_ok
		},
	]
	pair_nil := [
		NamedSchema{
			name:   'A_Ok'
			schema: &s_ok
		},
		NamedSchema{
			name: 'B_Nil'
		},
	]
	defer {
		unsafe {
			pair_lossy.free()
			pair_dup.free()
			pair_nil.free()
		}
	}
	mut dst := []u8{len: 4096}
	defer {
		unsafe { dst.free() }
	}

	for _ in 0 .. 8 {
		// 1. Valid first schema followed by blocking loss in .exact mode.
		fill_law_sentinel(mut dst, 0xa5)
		if _ := emit_openapi_into(info, pair_lossy, exact_opts, mut dst) {
			assert false
		} else {
			assert errors.code_of(err) == err_exact_loss
			errors.destroy_error(err)
		}
		assert all_law_sentinel(dst, 0xa5)

		// 2. Valid first schema followed by max_losses overflow on second schema.
		fill_law_sentinel(mut dst, 0xa5)
		if _ := emit_openapi_into(info, pair_lossy, tiny_opts, mut dst) {
			assert false
		} else {
			assert errors.code_of(err) == err_loss_limit_exceeded
			errors.destroy_error(err)
		}
		assert all_law_sentinel(dst, 0xa5)

		// 3. Duplicate component name rejected deterministically even when first schema has blocking loss.
		fill_law_sentinel(mut dst, 0xa5)
		if _ := emit_openapi_into(info, pair_dup, exact_opts, mut dst) {
			assert false
		} else {
			assert errors.code_of(err) == err_duplicate_schema_name
			errors.destroy_error(err)
		}
		assert all_law_sentinel(dst, 0xa5)

		// 4. Valid first schema followed by nil schema pointer.
		fill_law_sentinel(mut dst, 0xa5)
		if _ := emit_openapi_into(info, pair_nil, exact_opts, mut dst) {
			assert false
		} else {
			assert errors.code_of(err) == err_uninitialized
			errors.destroy_error(err)
		}
		assert all_law_sentinel(dst, 0xa5)
	}
}
