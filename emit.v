module schemabridge

import base.errors
import codec.json
import codec.schema
import math
import strconv

const max_u64_val = u64(18446744073709551615)
const emit_stack_bytes = 1024

enum SinkState {
	root_empty
	root_done
	obj_first
	obj_value
	obj_comma
	arr_first
	arr_comma
}

struct EmitSink {
	measure_only bool
mut:
	enc            json.Encoder
	pos            u64
	depth          int
	max_depth_seen int
	token_count    u64
	max_str_len    u64
	max_members    u64
	cur_members    [16]u64
	state          SinkState
	stack_bits     u64
}

fn checked_add_u64(a u64, b u64) !u64 {
	if a > max_u64_val - b {
		return errors.new_literal(err_encode_failed, .limit_exceeded, 'encoded json measurement overflow')
	}
	return a + b
}

fn (mut e EmitSink) add_pos(delta u64) ! {
	e.pos = checked_add_u64(e.pos, delta)!
}

fn (mut e EmitSink) inc_tokens() ! {
	e.token_count = checked_add_u64(e.token_count, 1)!
}

fn (mut e EmitSink) track_parent_member() ! {
	if e.depth > 0 && e.depth <= 16 {
		idx := e.depth - 1
		e.cur_members[idx] = checked_add_u64(e.cur_members[idx], 1)!
		if e.cur_members[idx] > e.max_members {
			e.max_members = e.cur_members[idx]
		}
	}
}

fn (e &EmitSink) can_write_value() bool {
	return e.state == .root_empty || e.state == .obj_value || e.state == .arr_first
		|| e.state == .arr_comma
}

fn (e &EmitSink) after_value_state() SinkState {
	if e.depth <= 0 {
		return .root_done
	}
	bit := u64(1) << u64(e.depth - 1)
	if (e.stack_bits & bit) != 0 {
		return .obj_comma
	}
	return .arr_comma
}

fn escaped_minimal_len(s string) !u64 {
	mut n := u64(0)
	for i := 0; i < s.len; i++ {
		b := s[i]
		mut step := u64(1)
		if b < 0x80 {
			if b == `"` || b == `\\` || b == 0x08 || b == 0x0c || b == 0x0a || b == 0x0d
				|| b == 0x09 {
				step = 2
			} else if b < 0x20 {
				step = 6
			}
		}
		n = checked_add_u64(n, step)!
	}
	return n
}

fn decimal_u64_len(v u64) u64 {
	if v == 0 {
		return 1
	}
	mut n := u64(0)
	mut cur := v
	for cur > 0 {
		n++
		cur /= 10
	}
	return n
}

fn decimal_i64_len(v i64) u64 {
	if v < 0 {
		mag := if v == i64(-9223372036854775807 - 1) {
			u64(9223372036854775808)
		} else {
			u64(-v)
		}
		return u64(1) + decimal_u64_len(mag)
	}
	return decimal_u64_len(u64(v))
}

fn measure_f64_len(v f64) !u64 {
	if math.is_nan(v) || math.is_inf(v, 0) {
		return errors.new_literal(err_encode_failed, .invalid_input, 'non-finite float cannot be encoded in json')
	}
	s := strconv.f64_to_str_l(v)
	n := u64(s.len)
	if s.len > 0 {
		unsafe { s.free() }
	}
	return n
}

fn wrap_encode_err(err IError) IError {
	errors.destroy_error(err)
	return errors.new_literal(err_encode_failed, .internal, 'json encoder write failed')
}

fn (mut e EmitSink) begin_object() ! {
	if e.measure_only {
		if !e.can_write_value() {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected begin_object in json measurement state')
		}
		if e.depth >= 16 {
			return errors.new_literal(err_encode_failed, .limit_exceeded, 'json encoding depth exceeded')
		}
		if e.state == .arr_first || e.state == .arr_comma {
			e.track_parent_member()!
		}
		has_comma := e.state == .arr_comma
		e.add_pos(if has_comma { u64(2) } else { u64(1) })!
		e.stack_bits |= u64(1) << u64(e.depth)
		e.cur_members[e.depth] = 0
		e.depth++
		if e.depth > e.max_depth_seen {
			e.max_depth_seen = e.depth
		}
		e.state = .obj_first
		e.inc_tokens()!
		return
	}
	e.enc.begin_object() or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) end_object() ! {
	if e.measure_only {
		if e.depth <= 0 || (e.state != .obj_first && e.state != .obj_comma) {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected end_object in json measurement state')
		}
		e.add_pos(1)!
		e.depth--
		e.state = e.after_value_state()
		e.inc_tokens()!
		return
	}
	e.enc.end_object() or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) begin_array() ! {
	if e.measure_only {
		if !e.can_write_value() {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected begin_array in json measurement state')
		}
		if e.depth >= 16 {
			return errors.new_literal(err_encode_failed, .limit_exceeded, 'json encoding depth exceeded')
		}
		if e.state == .arr_first || e.state == .arr_comma {
			e.track_parent_member()!
		}
		has_comma := e.state == .arr_comma
		e.add_pos(if has_comma { u64(2) } else { u64(1) })!
		e.stack_bits &= ~(u64(1) << u64(e.depth))
		e.cur_members[e.depth] = 0
		e.depth++
		if e.depth > e.max_depth_seen {
			e.max_depth_seen = e.depth
		}
		e.state = .arr_first
		e.inc_tokens()!
		return
	}
	e.enc.begin_array() or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) end_array() ! {
	if e.measure_only {
		if e.depth <= 0 || (e.state != .arr_first && e.state != .arr_comma) {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected end_array in json measurement state')
		}
		e.add_pos(1)!
		e.depth--
		e.state = e.after_value_state()
		e.inc_tokens()!
		return
	}
	e.enc.end_array() or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) write_key(k string) ! {
	if e.measure_only {
		if e.state != .obj_first && e.state != .obj_comma {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected write_key in json measurement state')
		}
		e.track_parent_member()!
		k_u64 := u64(k.len)
		if k_u64 > e.max_str_len {
			e.max_str_len = k_u64
		}
		has_comma := e.state == .obj_comma
		esc := escaped_minimal_len(k)!
		prefix := if has_comma { u64(2) } else { u64(1) }
		needed := checked_add_u64(checked_add_u64(prefix, esc)!, 2)!
		e.add_pos(needed)!
		e.state = .obj_value
		e.inc_tokens()!
		return
	}
	e.enc.write_key(k) or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) write_string(v string) ! {
	if e.measure_only {
		if !e.can_write_value() {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected write_string in json measurement state')
		}
		if e.state == .arr_first || e.state == .arr_comma {
			e.track_parent_member()!
		}
		v_u64 := u64(v.len)
		if v_u64 > e.max_str_len {
			e.max_str_len = v_u64
		}
		has_comma := e.state == .arr_comma
		esc := escaped_minimal_len(v)!
		prefix := if has_comma { u64(2) } else { u64(1) }
		needed := checked_add_u64(checked_add_u64(prefix, esc)!, 1)!
		e.add_pos(needed)!
		e.state = e.after_value_state()
		e.inc_tokens()!
		return
	}
	e.enc.write_string(v) or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) write_bool(v bool) ! {
	if e.measure_only {
		if !e.can_write_value() {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected write_bool in json measurement state')
		}
		if e.state == .arr_first || e.state == .arr_comma {
			e.track_parent_member()!
		}
		has_comma := e.state == .arr_comma
		needed := (if has_comma { u64(1) } else { u64(0) }) + (if v { u64(4) } else { u64(5) })
		e.add_pos(needed)!
		e.state = e.after_value_state()
		e.inc_tokens()!
		return
	}
	e.enc.write_bool(v) or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) write_i64(v i64) ! {
	if e.measure_only {
		if !e.can_write_value() {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected write_i64 in json measurement state')
		}
		if e.state == .arr_first || e.state == .arr_comma {
			e.track_parent_member()!
		}
		has_comma := e.state == .arr_comma
		needed := (if has_comma { u64(1) } else { u64(0) }) + decimal_i64_len(v)
		e.add_pos(needed)!
		e.state = e.after_value_state()
		e.inc_tokens()!
		return
	}
	e.enc.write_i64(v) or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) write_u64(v u64) ! {
	if e.measure_only {
		if !e.can_write_value() {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected write_u64 in json measurement state')
		}
		if e.state == .arr_first || e.state == .arr_comma {
			e.track_parent_member()!
		}
		has_comma := e.state == .arr_comma
		needed := (if has_comma { u64(1) } else { u64(0) }) + decimal_u64_len(v)
		e.add_pos(needed)!
		e.state = e.after_value_state()
		e.inc_tokens()!
		return
	}
	e.enc.write_u64(v) or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) write_f64(v f64) ! {
	norm := if v == 0.0 { 0.0 } else { v }
	if e.measure_only {
		if !e.can_write_value() {
			return errors.new_literal(err_encode_failed, .internal, 'unexpected write_f64 in json measurement state')
		}
		if e.state == .arr_first || e.state == .arr_comma {
			e.track_parent_member()!
		}
		n := measure_f64_len(norm)!
		has_comma := e.state == .arr_comma
		needed := checked_add_u64(if has_comma { u64(1) } else { u64(0) }, n)!
		e.add_pos(needed)!
		e.state = e.after_value_state()
		e.inc_tokens()!
		return
	}
	e.enc.write_f64(norm) or { return wrap_encode_err(err) }
}

fn (mut e EmitSink) finish() ! {
	if e.measure_only {
		if e.state != .root_done || e.depth != 0 {
			return errors.new_literal(err_encode_failed, .internal, 'incomplete json measurement')
		}
		return
	}
	e.enc.finish() or { return wrap_encode_err(err) }
}

fn (e &EmitSink) written_len() int {
	if e.measure_only {
		return int(e.pos)
	}
	return e.enc.written_len()
}

fn compare_utf8_bytes(a string, b string) int {
	min_len := if a.len < b.len { a.len } else { b.len }
	for i := 0; i < min_len; i++ {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	if a.len < b.len {
		return -1
	}
	if a.len > b.len {
		return 1
	}
	return 0
}

fn sift_down_field_indices(s &schema.Schema, mut indices []int, start int, end int) ! {
	if end <= 0 {
		return
	}
	mut root := start
	max_parent := (end - 1) / 2
	for root <= max_parent {
		child := root * 2 + 1
		mut swap := root
		swap_f := fetch_field_at(s, indices[swap])!
		child_f := fetch_field_at(s, indices[child])!
		if compare_utf8_bytes(swap_f.name, child_f.name) < 0 {
			swap = child
		}
		if child < end {
			best_f := if swap == root { swap_f } else { child_f }
			right_f := fetch_field_at(s, indices[child + 1])!
			if compare_utf8_bytes(best_f.name, right_f.name) < 0 {
				swap = child + 1
			}
		}
		if swap == root {
			return
		}
		tmp := indices[root]
		indices[root] = indices[swap]
		indices[swap] = tmp
		root = swap
	}
}

fn build_sorted_field_indices(s &schema.Schema) ![]int {
	count := s.field_count()
	mut indices := []int{cap: count}
	mut ok := false
	defer {
		if !ok && indices.cap > 0 {
			unsafe { indices.free() }
		}
	}
	for i := 0; i < count; i++ {
		indices << i
	}
	if indices.len > 1 {
		mut start := (indices.len - 2) / 2
		for start >= 0 {
			sift_down_field_indices(s, mut indices, start, indices.len - 1)!
			if start == 0 {
				break
			}
			start--
		}
		mut end := indices.len - 1
		for end > 0 {
			tmp := indices[end]
			indices[end] = indices[0]
			indices[0] = tmp
			end--
			sift_down_field_indices(s, mut indices, 0, end)!
		}
	}
	ok = true
	return indices
}

fn field_kind_json_type(k schema.FieldKind) string {
	return match k {
		.bool_t { 'boolean' }
		.i8_t, .i16_t, .i32_t, .i64_t, .u8_t, .u16_t, .u32_t, .u64_t { 'integer' }
		.f32_t, .f64_t { 'number' }
		.string_t, .bytes_t { 'string' }
		.unset { '' }
	}
}

fn field_kind_label(k schema.FieldKind) string {
	return match k {
		.bool_t { 'bool' }
		.i8_t { 'i8' }
		.i16_t { 'i16' }
		.i32_t { 'i32' }
		.i64_t { 'i64' }
		.u8_t { 'u8' }
		.u16_t { 'u16' }
		.u32_t { 'u32' }
		.u64_t { 'u64' }
		.f32_t { 'f32' }
		.f64_t { 'f64' }
		.bytes_t { 'bytes' }
		.string_t { 'string' }
		.unset { 'unset' }
	}
}

fn field_requirement_label(req schema.FieldRequirement) string {
	return match req {
		.required { 'required' }
		.optional { 'optional' }
		.deprecated { 'deprecated' }
		.unset { 'unset' }
	}
}

fn format_schema_version_into(v schema.SchemaVersion, mut buf []u8) int {
	mut pos := format_u32_into_buf(v.major, mut buf, 0)
	buf[pos] = `.`
	pos++
	pos += format_u32_into_buf(v.minor, mut buf, pos)
	buf[pos] = `.`
	pos++
	return pos + format_u32_into_buf(v.patch, mut buf, pos)
}

fn write_property_schema(mut sink EmitSink, f schema.FieldView, opts BridgeOptions) ! {
	// "type"
	json_type := field_kind_json_type(f.kind)
	if json_type == '' {
		return errors.new_literal(err_uninitialized, .invalid_input, 'invalid schema field kind')
	}
	sink.begin_object()!
	nullable := opts.allow_null && (f.requirement == .optional || f.requirement == .deprecated)
	sink.write_key('type')!
	if nullable {
		sink.begin_array()!
		sink.write_string(json_type)!
		sink.write_string('null')!
		sink.end_array()!
	} else {
		sink.write_string(json_type)!
	}

	// Numeric bounds ("minimum" / "maximum").
	match f.kind {
		.i8_t {
			sink.write_key('minimum')!
			sink.write_i64(-128)!
			sink.write_key('maximum')!
			sink.write_i64(127)!
		}
		.i16_t {
			sink.write_key('minimum')!
			sink.write_i64(-32768)!
			sink.write_key('maximum')!
			sink.write_i64(32767)!
		}
		.i32_t {
			sink.write_key('minimum')!
			sink.write_i64(-2147483648)!
			sink.write_key('maximum')!
			sink.write_i64(2147483647)!
		}
		.i64_t {
			sink.write_key('minimum')!
			sink.write_i64(i64(-9223372036854775807 - 1))!
			sink.write_key('maximum')!
			sink.write_i64(i64(9223372036854775807))!
		}
		.u8_t {
			sink.write_key('minimum')!
			sink.write_u64(0)!
			sink.write_key('maximum')!
			sink.write_u64(255)!
		}
		.u16_t {
			sink.write_key('minimum')!
			sink.write_u64(0)!
			sink.write_key('maximum')!
			sink.write_u64(65535)!
		}
		.u32_t {
			sink.write_key('minimum')!
			sink.write_u64(0)!
			sink.write_key('maximum')!
			sink.write_u64(4294967295)!
		}
		.u64_t {
			sink.write_key('minimum')!
			sink.write_u64(0)!
			sink.write_key('maximum')!
			sink.write_u64(max_u64_val)!
		}
		else {}
	}

	// Standard JSON Schema 2020-12 metadata annotations ("default", "deprecated").
	match f.default_val.kind {
		.none_default {}
		.bool_val {
			sink.write_key('default')!
			sink.write_bool(f.default_val.bool_v)!
		}
		.i64_val {
			sink.write_key('default')!
			sink.write_i64(f.default_val.i64_v)!
		}
		.u64_val {
			sink.write_key('default')!
			sink.write_u64(f.default_val.u64_v)!
		}
		.f64_val {
			sink.write_key('default')!
			sink.write_f64(f.default_val.f64_v)!
		}
	}
	if f.requirement == .deprecated {
		sink.write_key('deprecated')!
		sink.write_bool(true)!
	}

	// Annotated mode vendor extensions (never emitted in Mode.exact; never convert max_bytes to maxLength).
	if opts.mode == .annotated {
		sink.write_key('x-radoxv-field-id')!
		sink.write_u64(u64(f.id))!
		if opts.int_precision == .ieee754_53bit && (f.kind == .i64_t || f.kind == .u64_t) {
			sink.write_key('x-radoxv-int-precision')!
			sink.write_string('ieee754_53bit')!
		}
		if f.max_bytes > 0 {
			sink.write_key('x-radoxv-max-bytes')!
			sink.write_u64(f.max_bytes)!
		}
		sink.write_key('x-radoxv-requirement')!
		sink.write_string(field_requirement_label(f.requirement))!
		sink.write_key('x-radoxv-type')!
		sink.write_string(field_kind_label(f.kind))!
	}

	sink.end_object()!
}

fn write_schema_object(mut sink EmitSink, s &schema.Schema, sorted_indices []int, opts BridgeOptions, emit_dollar_schema bool, force_provenance bool) ! {
	sink.begin_object()!

	if emit_dollar_schema {
		sink.write_key('\$schema')!
		sink.write_string(json_schema_2020_12)!
	}

	sink.write_key('title')!
	sink.write_string(s.name())!

	sink.write_key('type')!
	sink.write_string('object')!

	sink.write_key('properties')!
	sink.begin_object()!
	mut required_count := 0
	for idx in sorted_indices {
		f := fetch_field_at(s, idx)!
		if f.requirement == .required {
			required_count++
		}
		sink.write_key(f.name)!
		write_property_schema(mut sink, f, opts)!
	}
	sink.end_object()!

	if required_count > 0 {
		sink.write_key('required')!
		sink.begin_array()!
		for idx in sorted_indices {
			f := fetch_field_at(s, idx)!
			if f.requirement == .required {
				sink.write_string(f.name)!
			}
		}
		sink.end_array()!
	}

	sink.write_key('additionalProperties')!
	sink.write_bool(opts.unknown_fields == .ignore)!

	if opts.mode == .annotated || force_provenance {
		mut fp_buf := []u8{len: 64}
		defer {
			unsafe { fp_buf.free() }
		}
		_ = s.fingerprint_hex_into(mut fp_buf) or {
			errors.destroy_error(err)
			return errors.new_literal(err_encode_failed, .internal, 'failed to compute schema fingerprint')
		}
		fp_view := unsafe { tos(fp_buf.data, 64) }

		sink.write_key('x-radoxv-profile-version')!
		sink.write_string(profile_version)!
		sink.write_key('x-radoxv-schema-fingerprint')!
		sink.write_string(fp_view)!
	}
	if opts.mode == .annotated {
		mut ver_buf := []u8{len: 40}
		defer {
			unsafe { ver_buf.free() }
		}
		ver_len := format_schema_version_into(s.version(), mut ver_buf)
		ver_view := unsafe { tos(ver_buf.data, ver_len) }

		sink.write_key('x-radoxv-schema-version')!
		sink.write_string(ver_view)!
	}

	sink.end_object()!
}

fn build_encoder_limits(sink &EmitSink, dst_len int) !(int, json.JsonLimits) {
	if sink.pos == 0 || sink.token_count == 0 {
		return errors.new_literal(err_encode_failed, .internal, 'invalid empty json measurement')
	}
	// Leave headroom for runtime allocator metadata when staging []u8{len: measured_len}.
	if sink.pos > u64(max_int - 64) {
		return errors.new_literal(err_encode_failed, .limit_exceeded, 'encoded json exceeds addressable length')
	}
	measured_len := int(sink.pos)
	if measured_len > dst_len {
		return errors.new_literal(err_buffer_too_small, .limit_exceeded, 'destination buffer too small')
	}
	if sink.token_count > u64(max_int - 16) {
		return errors.new_literal(err_encode_failed, .limit_exceeded, 'encoded json token count exceeds limit')
	}
	if sink.max_members > u64(max_int - 16) {
		return errors.new_literal(err_encode_failed, .limit_exceeded, 'encoded json member count exceeds limit')
	}
	max_depth := if sink.max_depth_seen > 0 { sink.max_depth_seen } else { 1 }
	if max_depth > json.max_supported_depth {
		return errors.new_literal(err_encode_failed, .limit_exceeded, 'encoded json depth exceeds limit')
	}
	max_str := if sink.max_str_len > 64 { sink.max_str_len } else { u64(64) }
	max_mem := if sink.max_members > 16 { int(sink.max_members) } else { 16 }
	jlim := json.JsonLimits{
		max_bytes:        sink.pos
		max_depth:        max_depth
		max_tokens:       int(sink.token_count) + 16
		max_string_bytes: max_str
		max_members:      max_mem
	}
	return measured_len, jlim
}

// emit_into exports schema s as a deterministic JSON Schema 2020-12 document into dst
// using the conservative strict shorthand profile (int_precision: .ieee754_53bit,
// unknown_fields: .reject, allow_null: false).
// Error-atomic: dst is left bit-for-bit untouched on any error.
pub fn emit_into(s &schema.Schema, mode Mode, mut dst []u8) !int {
	if s == unsafe { nil } || !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized schema')
	}
	if mode == .unset {
		return errors.new_literal(err_invalid_policy, .invalid_input, 'bridge mode cannot be unset')
	}
	max_losses := compute_default_max_losses(s.field_count())
	return emit_with_options_into(s, strict_options(mode, max_losses), mut dst)
}

// emit_with_options_into exports schema s as a deterministic JSON Schema 2020-12 document
// into dst under explicit BridgeOptions.
// Rejects blocking losses in Mode.exact with err_exact_loss, and fails closed if losses
// exceed opts.max_losses (err_loss_limit_exceeded).
// Error-atomic: validates and measures total output length before writing any byte to dst.
pub fn emit_with_options_into(s &schema.Schema, opts BridgeOptions, mut dst []u8) !int {
	mut rep := analyze_with_options(s, opts)!
	defer {
		rep.destroy()
	}
	if opts.mode == .exact && rep.has_blocking_loss() {
		return make_exact_loss_error(&rep)
	}

	sorted_indices := build_sorted_field_indices(s)!
	defer {
		if sorted_indices.cap > 0 {
			unsafe { sorted_indices.free() }
		}
	}

	// Pass 1: measure exact encoded byte length without touching dst.
	mut measure_sink := EmitSink{
		measure_only: true
		state:        .root_empty
	}
	write_schema_object(mut measure_sink, s, sorted_indices, opts, true, false)!
	measure_sink.finish()!
	measured_len, jlim := build_encoder_limits(&measure_sink, dst.len)!

	if measured_len <= emit_stack_bytes {
		mut scratch := [emit_stack_bytes]u8{}
		mut stage := unsafe { voidptr(scratch).vbytes(measured_len) }
		written := write_measured_schema(s, sorted_indices, opts, jlim, mut stage, mut dst)!
		return written
	}
	// vlint:allow(mem-into-direct-alloc): Large documents need disjoint staging for borrowed strings and late encoder errors.
	mut stage := []u8{len: measured_len}
	defer {
		unsafe { stage.free() }
	}
	return write_measured_schema(s, sorted_indices, opts, jlim, mut stage, mut dst)
}

fn write_measured_schema(s &schema.Schema, sorted_indices []int, opts BridgeOptions, jlim json.JsonLimits, mut stage []u8, mut dst []u8) !int {
	enc := json.new_encoder_into(mut stage, jlim, .minimal) or { return wrap_encode_err(err) }
	mut write_sink := EmitSink{
		measure_only: false
		enc:          enc
		state:        .root_empty
	}
	write_schema_object(mut write_sink, s, sorted_indices, opts, true, false)!
	write_sink.finish()!
	written := write_sink.written_len()
	if written != stage.len {
		return errors.new_literal(err_encode_failed, .internal, 'measured length mismatch during json schema emit')
	}
	for i := 0; i < written; i++ {
		dst[i] = stage[i]
	}
	return written
}
