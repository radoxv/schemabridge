module schemabridge

import base.errors
import codec.schema

const max_losses_per_field = 7

struct LossCollector {
	max_losses int
mut:
	losses              []OwnedLoss
	has_lexical         bool
	has_value           bool
	has_meta            bool
	has_block           bool
	first_field_id      u32
	first_field_name    string
	first_blocking_id   u32
	first_blocking_name string
}

fn max_possible_losses(field_count int) int {
	if field_count <= 0 {
		return 2
	}
	max_safe_fields := (max_int - 2) / max_losses_per_field
	if field_count > max_safe_fields {
		return max_int
	}
	return 2 + field_count * max_losses_per_field
}

fn checked_loss_alloc_cap(field_count int, max_losses int, elem_size int) !int {
	if max_losses <= 0 {
		return errors.new_literal(err_invalid_limits, .invalid_input, 'max_losses must be > 0')
	}
	if field_count < 0 {
		return errors.new_literal(err_invalid_limits, .invalid_input, 'invalid negative field count')
	}
	if elem_size <= 0 {
		return errors.new_literal(err_invalid_limits, .internal, 'invalid element size')
	}
	// Upper bound on possible losses for a schema prevents excessive preallocation when max_losses is large.
	max_possible := max_possible_losses(field_count)
	alloc_cap := if max_losses < max_possible { max_losses } else { max_possible }
	// Leave headroom for runtime allocator overhead so alloc_cap * elem_size + overhead never overflows int.
	max_alloc_elems := (max_int - 64) / elem_size
	if alloc_cap > max_alloc_elems {
		return errors.new_literal(err_invalid_limits, .limit_exceeded, 'loss collector allocation exceeds addressable size')
	}
	return alloc_cap
}

fn new_loss_collector(field_count int, max_losses int) !LossCollector {
	alloc_cap := checked_loss_alloc_cap(field_count, max_losses, int(sizeof(OwnedLoss)))!
	return LossCollector{
		max_losses: max_losses
		losses:     []OwnedLoss{cap: alloc_cap}
	}
}

fn format_u32_into_buf(v u32, mut buf []u8, offset int) int {
	if v == 0 {
		buf[offset] = `0`
		return 1
	}
	mut tmp := [16]u8{}
	mut n := 0
	mut cur := v
	for cur > 0 {
		tmp[n] = `0` + u8(cur % 10)
		n++
		cur /= 10
	}
	for i := 0; i < n; i++ {
		buf[offset + i] = tmp[n - 1 - i]
	}
	return n
}

fn make_loss_overflow_error(first_field string, first_id u32, overflow_path string) IError {
	mut id_buf := []u8{len: 16}
	defer {
		unsafe { id_buf.free() }
	}
	id_len := format_u32_into_buf(first_id, mut id_buf, 0)
	id_view := unsafe { tos(id_buf.data, id_len) }
	mut fields := []errors.Field{cap: 3}
	fields << errors.field('field', first_field)
	fields << errors.field('field_id', id_view)
	fields << errors.field('overflow_field', overflow_path)
	err := errors.with_fields(err_loss_limit_exceeded, .limit_exceeded, 'loss count exceeds max_losses',
		fields)
	errors.destroy_fields(mut fields)
	return err
}

fn make_exact_loss_error(rep &MappingReport) IError {
	mut first_path := '$'
	mut first_constraint := 'value_validation'
	mut first_id := u32(0)
	for i := 0; i < rep.losses.len; i++ {
		item := rep.losses[i]
		if item.severity == .blocking {
			first_path = item.path
			first_constraint = item.constraint
			first_id = item.field_id
			break
		}
	}
	mut id_buf := []u8{len: 16}
	defer {
		unsafe { id_buf.free() }
	}
	id_len := format_u32_into_buf(first_id, mut id_buf, 0)
	id_view := unsafe { tos(id_buf.data, id_len) }
	mut fields := []errors.Field{cap: 3}
	fields << errors.field('field', first_path)
	fields << errors.field('field_id', id_view)
	fields << errors.field('constraint', first_constraint)
	err := errors.with_fields(err_exact_loss, .unsupported, 'schema has blocking semantic loss in exact mode',
		fields)
	errors.destroy_fields(mut fields)
	return err
}

fn (mut c LossCollector) push(field_id u32, path string, clone_path bool, constraint string, reason string, axis LossAxis, severity LossSeverity) ! {
	if c.first_field_id == 0 && field_id > 0 {
		c.first_field_id = field_id
		c.first_field_name = path
	}
	if c.first_blocking_id == 0 && field_id > 0 && axis == .value_validation {
		c.first_blocking_id = field_id
		c.first_blocking_name = path
	}
	if c.losses.len >= c.max_losses {
		mut report_field := path
		mut report_id := field_id
		if c.first_blocking_id > 0 {
			report_field = c.first_blocking_name
			report_id = c.first_blocking_id
		} else if c.first_field_id > 0 {
			report_field = c.first_field_name
			report_id = c.first_field_id
		}
		return make_loss_overflow_error(report_field, report_id, path)
	}
	stored_path := if clone_path && path != '' { path.clone() } else { path }
	owns := clone_path && path != ''
	c.losses << OwnedLoss{
		field_id:   field_id
		path:       stored_path
		owns_path:  owns
		constraint: constraint
		reason:     reason
		axis:       axis
		severity:   severity
	}
	match axis {
		.lexical_parser { c.has_lexical = true }
		.value_validation { c.has_value = true }
		.metadata_roundtrip { c.has_meta = true }
		.unset {}
	}
	if severity == .blocking {
		c.has_block = true
	}
}

fn (mut c LossCollector) destroy() {
	destroy_owned_losses(mut c.losses)
	c.losses = []OwnedLoss{}
}

fn analyze_field(mut c LossCollector, f schema.FieldView, opts BridgeOptions) ! {
	if f.kind == .unset || int(f.kind) < int(schema.FieldKind.bool_t)
		|| int(f.kind) > int(schema.FieldKind.string_t) {
		return errors.new_literal(err_uninitialized, .invalid_input, 'invalid schema field kind')
	}
	if f.requirement == .unset
		|| (f.requirement != .required && f.requirement != .optional
			&& f.requirement != .deprecated) {
		return errors.new_literal(err_uninitialized, .invalid_input, 'invalid schema field requirement')
	}
	if f.default_val.kind != .none_default && f.default_val.kind != .bool_val
		&& f.default_val.kind != .i64_val && f.default_val.kind != .u64_val
		&& f.default_val.kind != .f64_val {
		return errors.new_literal(err_uninitialized, .invalid_input, 'invalid schema field default kind')
	}

	// Axis 1: lexical_parser (codec.json parses integers lexically vs JSON Schema mathematical integer).
	match f.kind {
		.i8_t, .i16_t, .i32_t, .i64_t {
			c.push(f.id, f.name, true, 'lexical_integer', 'codec.json parses signed integers lexically (rejecting 1.0 and 1e0), whereas JSON Schema 2020-12 integer is mathematical',
				.lexical_parser, .warning)!
		}
		.u8_t, .u16_t, .u32_t, .u64_t {
			c.push(f.id, f.name, true, 'lexical_unsigned_integer', 'codec.json parses unsigned integers lexically (rejecting 1.0, 1e0, and -0), whereas JSON Schema 2020-12 integer is mathematical',
				.lexical_parser, .warning)!
		}
		else {}
	}

	// Axis 2: value_validation (blocking losses that prevent exact semantic parity).
	match f.kind {
		.i64_t {
			if opts.int_precision == .ieee754_53bit {
				c.push(f.id, f.name, true, 'int64_precision', 'i64 range [-2^63, 2^63-1] exceeds IEEE-754 binary64 exact integer range (+/-(2^53 - 1))',
					.value_validation, .blocking)!
			}
		}
		.u64_t {
			if opts.int_precision == .ieee754_53bit {
				c.push(f.id, f.name, true, 'uint64_precision', 'u64 range [0, 2^64-1] exceeds IEEE-754 binary64 exact integer range (2^53 - 1)',
					.value_validation, .blocking)!
			}
		}
		.f32_t {
			c.push(f.id, f.name, true, 'f32_finite_bounds', 'codec.json enforces finite IEEE-754 binary32 representability rather than unbounded JSON Schema number',
				.value_validation, .blocking)!
		}
		.f64_t {
			c.push(f.id, f.name, true, 'f64_finite_bounds', 'codec.json requires finite IEEE-754 binary64 (rejecting overflow such as 1e309), whereas arbitrary-precision JSON Schema 2020-12 number is unbounded',
				.value_validation, .warning)!
		}
		.bytes_t {
			c.push(f.id, f.name, true, 'bytes_t', 'JSON Schema has no native raw-byte type and codec.json does not enforce base64 contentEncoding',
				.value_validation, .blocking)!
		}
		else {}
	}
	if (f.kind == .string_t || f.kind == .bytes_t) && f.max_bytes > 0 {
		c.push(f.id, f.name, true, 'max_bytes', 'max_bytes bounds decoded UTF-8 byte length and cannot be represented as JSON Schema character maxLength',
			.value_validation, .blocking)!
	}
	if opts.allow_null && (f.requirement == .optional || f.requirement == .deprecated) {
		c.push(f.id, f.name, true, 'allow_null', 'allow_null emits nullable JSON Schema type whereas codec.json rejects null even on optional fields',
			.value_validation, .blocking)!
	}

	// Axis 3: metadata_roundtrip (standard JSON Schema 2020-12 without x-radoxv-* extensions).
	if opts.mode == .exact {
		c.push(f.id, f.name, true, 'field_id', 'standard JSON Schema 2020-12 omits numeric codec.schema field_id',
			.metadata_roundtrip, .info)!
		if f.requirement == .deprecated {
			c.push(f.id, f.name, true, 'deprecated', 'JSON Schema 2020-12 deprecated is a non-validating annotation without FieldRequirement wire metadata',
				.metadata_roundtrip, .info)!
		}
		if f.default_val.kind != .none_default {
			c.push(f.id, f.name, true, 'default_val', 'JSON Schema 2020-12 default is a non-validating annotation without typed ScalarDefault wire metadata',
				.metadata_roundtrip, .info)!
		}
	}
}

fn compute_default_max_losses(field_count int) int {
	if field_count <= 0 {
		return 16
	}
	return max_possible_losses(field_count)
}

fn fetch_field_at(s &schema.Schema, idx int) !schema.FieldView {
	return s.field_at(idx) or {
		errors.destroy_error(err)
		return errors.new_literal(err_uninitialized, .invalid_input, 'failed to read schema field')
	}
}

// analyze evaluates schema s under the conservative strict shorthand profile
// (int_precision: .ieee754_53bit, unknown_fields: .reject, allow_null: false).
// Fails closed on uninitialized schema, .unset mode, or max_losses <= 0.
pub fn analyze(s &schema.Schema, mode Mode, max_losses int) !MappingReport {
	return analyze_with_options(s, strict_options(mode, max_losses))
}

// analyze_with_options evaluates schema s under explicit BridgeOptions and returns
// an owned 3-axis MappingReport. Fails closed with err_loss_limit_exceeded if the
// loss count exceeds opts.max_losses, attaching the first unrepresentable field.
pub fn analyze_with_options(s &schema.Schema, opts BridgeOptions) !MappingReport {
	if s == unsafe { nil } || !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized schema')
	}
	opts.validate()!
	count := s.field_count()
	mut col := new_loss_collector(count, opts.max_losses)!
	mut ok := false
	defer {
		if !ok {
			col.destroy()
		}
	}

	if opts.mode == .exact {
		col.push(0, '$', false, 'schema_metadata', 'standard JSON Schema 2020-12 omits codec.schema version and SHA-256 fingerprint',
			.metadata_roundtrip, .info)!
	}

	mut has_opt_or_dep := false
	for i := 0; i < count; i++ {
		f := fetch_field_at(s, i)!
		if f.requirement == .optional || f.requirement == .deprecated {
			has_opt_or_dep = true
		}
		analyze_field(mut col, f, opts)!
	}

	if opts.allow_null && !has_opt_or_dep {
		col.push(0, '$', false, 'allow_null', 'allow_null policy diverges from codec.json strict null rejection',
			.value_validation, .blocking)!
	}

	ok = true
	return MappingReport{
		report_mode: opts.mode
		initialized: true
		has_lexical: col.has_lexical
		has_value:   col.has_value
		has_meta:    col.has_meta
		has_block:   col.has_block
		losses:      col.losses
	}
}
