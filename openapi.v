module schemabridge

import base.errors
import codec.json

const local_schema_ref_prefix = '#/components/schemas/'

fn ascii_lower(b u8) u8 {
	if b >= `A` && b <= `Z` {
		return b + 32
	}
	return b
}

fn starts_with_ascii_ci(s string, prefix string) bool {
	if prefix.len > s.len {
		return false
	}
	for i := 0; i < prefix.len; i++ {
		if ascii_lower(s[i]) != ascii_lower(prefix[i]) {
			return false
		}
	}
	return true
}

fn contains_ascii_ci(s string, needle string) bool {
	if needle == '' || needle.len > s.len {
		return false
	}
	limit := s.len - needle.len
	for i := 0; i <= limit; i++ {
		mut matched := true
		for j := 0; j < needle.len; j++ {
			if ascii_lower(s[i + j]) != ascii_lower(needle[j]) {
				matched = false
				break
			}
		}
		if matched {
			return true
		}
	}
	return false
}

fn has_remote_ref_pattern(s string) bool {
	if s == '.' || contains_ascii_ci(s, '://') || starts_with_ascii_ci(s, 'http:')
		|| starts_with_ascii_ci(s, 'https:') || starts_with_ascii_ci(s, 'file:')
		|| starts_with_ascii_ci(s, 'ftp:') || starts_with_ascii_ci(s, 'data:')
		|| starts_with_ascii_ci(s, 'urn:') {
		return true
	}
	for i := 0; i < s.len; i++ {
		b := s[i]
		if b == `#` || b == `/` || b == `\\` {
			return true
		}
		if b == `.` && s.len - i >= 2 && s[i + 1] == `.` {
			return true
		}
	}
	return false
}

fn is_valid_openapi_component_name(name string) bool {
	if name == '' || name == '.' {
		return false
	}
	for i := 0; i < name.len; i++ {
		b := name[i]
		is_alnum := (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`)
		is_punct := b == `.` || b == `-` || b == `_`
		if !is_alnum && !is_punct {
			return false
		}
		if b == `.` && name.len - i >= 2 && name[i + 1] == `.` {
			return false
		}
	}
	return true
}

// validate_local_ref verifies that ref_str is a strict local OpenAPI component schema
// reference (#/components/schemas/<ComponentName>) and rejects any remote or traversal $ref.
pub fn validate_local_ref(ref_str string) ! {
	if ref_str.len <= local_schema_ref_prefix.len {
		return errors.new_literal(err_remote_ref_rejected, .invalid_input, 'only local #/components/schemas/<Name> references are allowed')
	}
	for i := 0; i < local_schema_ref_prefix.len; i++ {
		if ref_str[i] != local_schema_ref_prefix[i] {
			return errors.new_literal(err_remote_ref_rejected, .invalid_input, 'only local #/components/schemas/<Name> references are allowed')
		}
	}
	suffix_len := ref_str.len - local_schema_ref_prefix.len
	suffix := unsafe { tos(ref_str.str + local_schema_ref_prefix.len, suffix_len) }
	if !is_valid_openapi_component_name(suffix) {
		return errors.new_literal(err_remote_ref_rejected, .invalid_input, 'invalid or remote $ref target')
	}
}

fn validate_named_schema_losses(ns NamedSchema, opts BridgeOptions) ! {
	mut rep := analyze_with_options(ns.schema, opts)!
	defer {
		rep.destroy()
	}
	if opts.mode == .exact && rep.has_blocking_loss() {
		return make_exact_loss_error(&rep)
	}
}

fn sift_down_schema_indices(schemas []NamedSchema, mut indices []int, start int, end int) {
	if end <= 0 {
		return
	}
	mut root := start
	max_parent := (end - 1) / 2
	for root <= max_parent {
		child := root * 2 + 1
		mut swap := root
		if compare_utf8_bytes(schemas[indices[swap]].name, schemas[indices[child]].name) < 0 {
			swap = child
		}
		if child < end
			&& compare_utf8_bytes(schemas[indices[swap]].name, schemas[indices[child + 1]].name) < 0 {
			swap = child + 1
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

fn build_sorted_schema_indices(schemas []NamedSchema) []int {
	mut indices := []int{cap: schemas.len}
	for i := 0; i < schemas.len; i++ {
		indices << i
	}
	if indices.len > 1 {
		mut start := (indices.len - 2) / 2
		for start >= 0 {
			sift_down_schema_indices(schemas, mut indices, start, indices.len - 1)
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
			sift_down_schema_indices(schemas, mut indices, 0, end)
		}
	}
	return indices
}

fn write_single_openapi_component(mut sink EmitSink, ns NamedSchema, opts BridgeOptions) ! {
	sorted_fields := build_sorted_field_indices(ns.schema)!
	defer {
		if sorted_fields.cap > 0 {
			unsafe { sorted_fields.free() }
		}
	}
	sink.write_key(ns.name)!
	write_schema_object(mut sink, ns.schema, sorted_fields, opts, false, true)!
}

fn write_openapi_document(mut sink EmitSink, info OpenApiInfo, schemas []NamedSchema, sorted_indices []int, opts BridgeOptions) ! {
	sink.begin_object()!

	sink.write_key('openapi')!
	sink.write_string(openapi_version)!

	sink.write_key('jsonSchemaDialect')!
	sink.write_string(json_schema_2020_12)!

	sink.write_key('info')!
	sink.begin_object()!
	sink.write_key('title')!
	sink.write_string(info.title)!
	if info.summary != '' {
		sink.write_key('summary')!
		sink.write_string(info.summary)!
	}
	sink.write_key('version')!
	sink.write_string(info.version)!
	sink.end_object()!

	sink.write_key('components')!
	sink.begin_object()!
	sink.write_key('schemas')!
	sink.begin_object()!
	for idx in sorted_indices {
		write_single_openapi_component(mut sink, schemas[idx], opts)!
	}
	sink.end_object()!
	sink.end_object()!

	sink.write_key('x-radoxv-profile-version')!
	sink.write_string(profile_version)!

	sink.end_object()!
}

// emit_openapi_into exports one or more named schemas into a deterministic OpenAPI 3.1.1
// document under components.schemas, preserving x-radoxv-profile-version and each schema's
// x-radoxv-schema-fingerprint.
// Rejects duplicate schema names, invalid component names, remote $ref patterns, unset
// options, and blocking losses in Mode.exact.
// Error-atomic: dst is left bit-for-bit untouched on any error.
pub fn emit_openapi_into(info OpenApiInfo, schemas []NamedSchema, opts BridgeOptions, mut dst []u8) !int {
	opts.validate()!
	info.validate()!
	if schemas.len == 0 {
		return errors.new_literal(err_invalid_openapi_info, .invalid_input, 'openapi export requires at least one schema')
	}

	// Canonical, permutation-invariant validation precedence:
	// 1. Remote/traversal $ref patterns (err_remote_ref_rejected)
	// 2. Component key character set (err_invalid_schema_name)
	// 3. Initialized schema pointers (err_uninitialized)
	// 4. Duplicate component keys (err_duplicate_schema_name)
	// 5. Per-schema loss analysis in sorted component-key order
	for i := 0; i < schemas.len; i++ {
		if has_remote_ref_pattern(schemas[i].name) {
			return errors.new_literal(err_remote_ref_rejected, .invalid_input, 'remote or path-based schema name/$ref is rejected')
		}
	}
	for i := 0; i < schemas.len; i++ {
		if !is_valid_openapi_component_name(schemas[i].name) {
			return errors.new_literal(err_invalid_schema_name, .invalid_input, 'invalid openapi component schema name')
		}
	}
	for i := 0; i < schemas.len; i++ {
		if schemas[i].schema == unsafe { nil } || !schemas[i].schema.is_valid() {
			return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized schema in openapi component list')
		}
	}

	sorted_indices := build_sorted_schema_indices(schemas)
	defer {
		if sorted_indices.cap > 0 {
			unsafe { sorted_indices.free() }
		}
	}

	for i := 1; i < sorted_indices.len; i++ {
		if schemas[sorted_indices[i - 1]].name == schemas[sorted_indices[i]].name {
			return errors.new_literal(err_duplicate_schema_name, .conflict, 'duplicate openapi component schema name')
		}
	}
	for idx in sorted_indices {
		validate_named_schema_losses(schemas[idx], opts)!
	}

	// Pass 1: measure exact encoded byte length without touching dst.
	mut measure_sink := EmitSink{
		measure_only: true
		state:        .root_empty
	}
	write_openapi_document(mut measure_sink, info, schemas, sorted_indices, opts)!
	measure_sink.finish()!
	measured_len, jlim := build_encoder_limits(&measure_sink, dst.len)!

	if measured_len <= emit_stack_bytes {
		mut scratch := [emit_stack_bytes]u8{}
		mut stage := unsafe { voidptr(scratch).vbytes(measured_len) }
		written := write_measured_openapi(info, schemas, sorted_indices, opts, jlim, mut stage, mut dst)!
		return written
	}
	// vlint:allow(mem-into-direct-alloc): Large documents need disjoint staging for caller-borrowed strings and late encoder errors.
	mut stage := []u8{len: measured_len}
	defer {
		unsafe { stage.free() }
	}
	return write_measured_openapi(info, schemas, sorted_indices, opts, jlim, mut stage, mut dst)
}

fn write_measured_openapi(info OpenApiInfo, schemas []NamedSchema, sorted_indices []int, opts BridgeOptions, jlim json.JsonLimits, mut stage []u8, mut dst []u8) !int {
	enc := json.new_encoder_into(mut stage, jlim, .minimal) or { return wrap_encode_err(err) }
	mut write_sink := EmitSink{
		measure_only: false
		enc:          enc
		state:        .root_empty
	}
	write_openapi_document(mut write_sink, info, schemas, sorted_indices, opts)!
	write_sink.finish()!
	written := write_sink.written_len()
	if written != stage.len {
		return errors.new_literal(err_encode_failed, .internal, 'measured length mismatch during openapi emit')
	}
	for i := 0; i < written; i++ {
		dst[i] = stage[i]
	}
	return written
}
