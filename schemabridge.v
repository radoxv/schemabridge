// Module schemabridge provides a deterministic JSON Schema 2020-12 and OpenAPI 3.1.1
// export bridge over codec.schema with explicit 3-axis semantic loss reporting
// aligned with codec.json.validate_against_schema.
module schemabridge

import base.errors
import codec.json
import codec.schema

// version is the semantic release version of radoxv/schemabridge.
pub const version = '0.1.0'

// profile_version identifies the schemabridge annotation vocabulary version.
pub const profile_version = 'radoxv.schemabridge.v1'

// json_schema_2020_12 is the canonical JSON Schema Draft 2020-12 meta-schema URI.
pub const json_schema_2020_12 = 'https://json-schema.org/draft/2020-12/schema'

// openapi_version is the emitted OpenAPI specification version.
pub const openapi_version = '3.1.1'

// Stable error codes for module schemabridge (266000..266099; repo allocation 266000..267999).
pub const err_invalid_policy = 266001
pub const err_invalid_limits = 266002
pub const err_uninitialized = 266003
pub const err_out_of_bounds = 266004
pub const err_exact_loss = 266005
pub const err_loss_limit_exceeded = 266006
pub const err_buffer_too_small = 266007
pub const err_invalid_openapi_info = 266008
pub const err_duplicate_schema_name = 266009
pub const err_invalid_schema_name = 266010
pub const err_remote_ref_rejected = 266011
pub const err_encode_failed = 266012

// Mode selects how schemabridge handles semantic losses and metadata extensions.
pub enum Mode {
	unset
	exact
	annotated
}

// IntPrecisionPolicy declares whether the target JSON runtime preserves full 64-bit
// integers or truncates numbers to IEEE-754 binary64 (53-bit significand).
pub enum IntPrecisionPolicy {
	unset
	exact_64bit
	ieee754_53bit
}

// LossAxis classifies semantic divergence between codec.schema/codec.json and JSON Schema 2020-12.
pub enum LossAxis {
	unset
	lexical_parser
	value_validation
	metadata_roundtrip
}

// LossSeverity classifies the impact of a recorded LossEntry.
pub enum LossSeverity {
	unset
	info
	warning
	blocking
}

// LossEntry is a non-owning read-only view of a single recorded semantic loss.
// Valid while the owning MappingReport remains alive.
pub struct LossEntry {
pub:
	field_id   u32
	path       string
	constraint string
	reason     string
	axis       LossAxis
	severity   LossSeverity
}

// BridgeOptions configures explicit fail-closed policies for analysis and emission.
// Zero-initialized BridgeOptions{} always fails validation.
pub struct BridgeOptions {
pub:
	mode           Mode
	int_precision  IntPrecisionPolicy
	unknown_fields json.UnknownFieldPolicy
	allow_null     bool
	max_losses     int
}

// validate rejects any unset policy or non-positive max_losses.
pub fn (o BridgeOptions) validate() ! {
	if o.mode == .unset || (o.mode != .exact && o.mode != .annotated) {
		return errors.new_literal(err_invalid_policy, .invalid_input, 'bridge mode cannot be unset')
	}
	if o.int_precision == .unset
		|| (o.int_precision != .exact_64bit && o.int_precision != .ieee754_53bit) {
		return errors.new_literal(err_invalid_policy, .invalid_input, 'int precision policy cannot be unset')
	}
	if o.unknown_fields == .unset
		|| (o.unknown_fields != .reject && o.unknown_fields != .ignore) {
		return errors.new_literal(err_invalid_policy, .invalid_input, 'unknown field policy cannot be unset')
	}
	if o.max_losses <= 0 {
		return errors.new_literal(err_invalid_limits, .invalid_input, 'max_losses must be > 0')
	}
}

// strict_options builds the documented conservative BridgeOptions used by analyze() and emit_into():
// IEEE-754 53-bit integer precision, unknown fields rejected (additionalProperties: false),
// and allow_null disabled to match codec.json null rejection.
pub fn strict_options(mode Mode, max_losses int) BridgeOptions {
	return BridgeOptions{
		mode:           mode
		int_precision:  .ieee754_53bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     max_losses
	}
}

// OpenApiInfo supplies required top-level OpenAPI 3.1.1 info object fields.
pub struct OpenApiInfo {
pub:
	title   string
	version string
	summary string
}

// validate rejects empty title/version, control characters, or invalid UTF-8.
pub fn (i OpenApiInfo) validate() ! {
	if !is_valid_text(i.title) {
		return errors.new_literal(err_invalid_openapi_info, .invalid_input, 'openapi info title must be non-empty valid UTF-8 without control characters')
	}
	if !is_valid_text(i.version) {
		return errors.new_literal(err_invalid_openapi_info, .invalid_input, 'openapi info version must be non-empty valid UTF-8 without control characters')
	}
	if i.summary != '' && !is_valid_text(i.summary) {
		return errors.new_literal(err_invalid_openapi_info, .invalid_input, 'openapi info summary must be valid UTF-8 without control characters')
	}
}

// NamedSchema pairs an OpenAPI components.schemas key with a borrowed Schema pointer.
pub struct NamedSchema {
pub:
	name   string
	schema &schema.Schema = unsafe { nil }
}

struct OwnedLoss {
	field_id   u32
	path       string
	owns_path  bool
	constraint string
	reason     string
	axis       LossAxis
	severity   LossSeverity
}

// MappingReport owns the deterministic 3-axis loss report returned by analyze().
// Single owner; call destroy() idempotently under -gc none.
pub struct MappingReport {
	report_mode Mode
	initialized bool
	has_lexical bool
	has_value   bool
	has_meta    bool
	has_block   bool
mut:
	losses []OwnedLoss
}

// is_valid reports whether r was constructed by analyze() and not yet destroyed.
pub fn (r &MappingReport) is_valid() bool {
	return r.initialized
}

// mode returns the Mode under which r was produced (.unset if invalid).
pub fn (r &MappingReport) mode() Mode {
	if !r.initialized {
		return .unset
	}
	return r.report_mode
}

// loss_count returns the number of recorded LossEntry items.
pub fn (r &MappingReport) loss_count() int {
	if !r.initialized {
		return 0
	}
	return r.losses.len
}

// loss_at returns a non-owning LossEntry view at index (valid while r lives).
pub fn (r &MappingReport) loss_at(index int) !LossEntry {
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized mapping report')
	}
	if index < 0 || index >= r.losses.len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'loss index out of bounds')
	}
	item := r.losses[index]
	return LossEntry{
		field_id:   item.field_id
		path:       item.path
		constraint: item.constraint
		reason:     item.reason
		axis:       item.axis
		severity:   item.severity
	}
}

// exact_values reports whether zero value_validation losses were recorded.
pub fn (r &MappingReport) exact_values() bool {
	return r.initialized && !r.has_value
}

// exact_roundtrip reports whether zero metadata_roundtrip losses were recorded.
pub fn (r &MappingReport) exact_roundtrip() bool {
	return r.initialized && !r.has_meta
}

// exact_lexical reports whether zero lexical_parser losses were recorded.
pub fn (r &MappingReport) exact_lexical() bool {
	return r.initialized && !r.has_lexical
}

// has_blocking_loss reports whether any blocking loss prevents Mode.exact emission.
pub fn (r &MappingReport) has_blocking_loss() bool {
	return r.initialized && r.has_block
}

// destroy releases all owned memory idempotently under -gc none.
pub fn (mut r MappingReport) destroy() {
	destroy_owned_losses(mut r.losses)
	r = MappingReport{}
}

fn destroy_owned_losses(mut losses []OwnedLoss) {
	for i in 0 .. losses.len {
		if losses[i].owns_path && losses[i].path.len > 0 {
			unsafe { losses[i].path.free() }
		}
	}
	if losses.cap > 0 {
		unsafe { losses.free() }
	}
}

fn is_valid_utf8_no_ctrl(s string) bool {
	mut i := 0
	for i < s.len {
		rem := s.len - i
		b0 := s[i]
		if b0 < 0x80 {
			if b0 < 0x20 || b0 == 0x7f {
				return false
			}
			i++
		} else if b0 >= 0xc2 && b0 <= 0xdf {
			if rem < 2 {
				return false
			}
			b1 := s[i + 1]
			if b1 < 0x80 || b1 > 0xbf {
				return false
			}
			i += 2
		} else if b0 == 0xe0 {
			if rem < 3 {
				return false
			}
			b1 := s[i + 1]
			b2 := s[i + 2]
			if b1 < 0xa0 || b1 > 0xbf || b2 < 0x80 || b2 > 0xbf {
				return false
			}
			i += 3
		} else if (b0 >= 0xe1 && b0 <= 0xec) || (b0 >= 0xee && b0 <= 0xef) {
			if rem < 3 {
				return false
			}
			b1 := s[i + 1]
			b2 := s[i + 2]
			if b1 < 0x80 || b1 > 0xbf || b2 < 0x80 || b2 > 0xbf {
				return false
			}
			i += 3
		} else if b0 == 0xed {
			if rem < 3 {
				return false
			}
			b1 := s[i + 1]
			b2 := s[i + 2]
			if b1 < 0x80 || b1 > 0x9f || b2 < 0x80 || b2 > 0xbf {
				return false
			}
			i += 3
		} else if b0 == 0xf0 {
			if rem < 4 {
				return false
			}
			b1 := s[i + 1]
			b2 := s[i + 2]
			b3 := s[i + 3]
			if b1 < 0x90 || b1 > 0xbf || b2 < 0x80 || b2 > 0xbf || b3 < 0x80 || b3 > 0xbf {
				return false
			}
			i += 4
		} else if b0 >= 0xf1 && b0 <= 0xf3 {
			if rem < 4 {
				return false
			}
			b1 := s[i + 1]
			b2 := s[i + 2]
			b3 := s[i + 3]
			if b1 < 0x80 || b1 > 0xbf || b2 < 0x80 || b2 > 0xbf || b3 < 0x80 || b3 > 0xbf {
				return false
			}
			i += 4
		} else if b0 == 0xf4 {
			if rem < 4 {
				return false
			}
			b1 := s[i + 1]
			b2 := s[i + 2]
			b3 := s[i + 3]
			if b1 < 0x80 || b1 > 0x8f || b2 < 0x80 || b2 > 0xbf || b3 < 0x80 || b3 > 0xbf {
				return false
			}
			i += 4
		} else {
			return false
		}
	}
	return true
}

fn is_valid_text(s string) bool {
	if s == '' {
		return false
	}
	return is_valid_utf8_no_ctrl(s)
}
