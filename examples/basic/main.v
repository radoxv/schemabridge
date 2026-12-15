module main

import base.errors
import codec.json as cjson
import codec.schema
import schemabridge

fn run_example() ! {
	lim := schema.SchemaLimits{
		max_fields:     16
		max_name_bytes: 64
	}
	ver := schema.SchemaVersion{
		major: 1
		minor: 0
		patch: 0
	}

	// 1. Exact-mode exportable schema (no blocking value_validation losses under exact_64bit).
	exact_specs := [
		schema.FieldSpec{
			id:          1
			name:        'sensor_id'
			kind:        .u64_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          2
			name:        'reading'
			kind:        .f64_t
			requirement: .required
		},
		schema.FieldSpec{
			id:          3
			name:        'active'
			kind:        .bool_t
			requirement: .optional
		},
	]
	defer {
		unsafe { exact_specs.free() }
	}
	mut sensor := schema.new_schema('SensorReading', ver, exact_specs, lim)!
	defer {
		sensor.destroy()
	}

	exact_opts := schemabridge.BridgeOptions{
		mode:           .exact
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     32
	}
	mut exact_rep := schemabridge.analyze_with_options(&sensor, exact_opts)!
	defer {
		exact_rep.destroy()
	}
	assert !exact_rep.has_blocking_loss()
	assert !exact_rep.exact_lexical()

	mut out := []u8{len: 4096}
	defer {
		unsafe { out.free() }
	}
	n_exact := schemabridge.emit_with_options_into(&sensor, exact_opts, mut out)!
	assert n_exact > 0

	// 2. Schema with UTF-8 max_bytes constraint: blocked in .exact, annotated in .annotated.
	note_specs := [
		schema.FieldSpec{
			id:          1
			name:        'tag'
			kind:        .string_t
			requirement: .required
			max_bytes:   4
		},
		schema.FieldSpec{
			id:          2
			name:        'legacy_code'
			kind:        .u32_t
			requirement: .deprecated
		},
	]
	defer {
		unsafe { note_specs.free() }
	}
	mut note := schema.new_schema('TaggedNote', ver, note_specs, lim)!
	defer {
		note.destroy()
	}

	mut note_rep := schemabridge.analyze(&note, .exact, 16)!
	defer {
		note_rep.destroy()
	}
	assert note_rep.has_blocking_loss()
	n_ann := schemabridge.emit_into(&note, .annotated, mut out)!
	assert n_ann > 0

	// 3. Export both schemas into a deterministic OpenAPI 3.1.1 document.
	oa_opts := schemabridge.BridgeOptions{
		mode:           .annotated
		int_precision:  .exact_64bit
		unknown_fields: .reject
		allow_null:     false
		max_losses:     32
	}
	info := schemabridge.OpenApiInfo{
		title:   'Telemetry Schemas'
		version: '1.0.0'
		summary: 'Exported from codec.schema via schemabridge'
	}
	named := [
		schemabridge.NamedSchema{
			name:   'SensorReading'
			schema: &sensor
		},
		schemabridge.NamedSchema{
			name:   'TaggedNote'
			schema: &note
		},
	]
	defer {
		unsafe { named.free() }
	}
	n_oa := schemabridge.emit_openapi_into(info, named, oa_opts, mut out)!
	assert n_oa > 0

	jlim := cjson.JsonLimits{
		max_bytes:        8192
		max_depth:        16
		max_tokens:       512
		max_string_bytes: 512
		max_members:      64
	}
	mut doc := cjson.parse(out[..n_oa], jlim, .reject)!
	defer {
		doc.destroy()
	}
	assert doc.root()!.kind() == .object_val
	println('schemabridge example ok')
}

fn main() {
	run_example() or {
		errors.destroy_error(err)
		eprintln('schemabridge example failed')
		exit(1)
	}
}
