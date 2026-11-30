#+test
package document

import "core:fmt"
import "core:testing"
import "kadai:yaml"

@(test)
board_v1_distinguishes_invalid_fields_from_future_schema :: proc(t: ^testing.T) {
	cases := []struct {
		header, field, diagnostic: string,
		status                   : Decode_Status,
	} {
		{"title: MVP\ncolumns: [todo]\n", "tasks", "missing_required_field", .Invalid_Fields},
		{"title: MVP\ncolumns: [todo]\ntasks: null\n", "tasks", "required_null", .Invalid_Fields},
		{"title: MVP\ncolumns: []\ntasks: []\n", "columns", "invalid_board_list", .Invalid_Fields},
		{
			"title: MVP\ncolumns: [Todo]\ntasks: []\n",
			"columns",
			"invalid_board_column",
			.Invalid_Fields,
		},
		{
			"title: MVP\ncolumns: [todo, todo]\ntasks: []\n",
			"columns",
			"duplicate_board_column",
			.Invalid_Fields,
		},
		{
			"title: MVP\ncolumns: [todo]\ntasks: [T-005, t-005]\n",
			"tasks",
			"duplicate_board_task",
			.Invalid_Fields,
		},
		{
			"title: MVP\ncolumns: [todo]\ntasks: [null]\n",
			"tasks",
			"invalid_board_task_id",
			.Invalid_Fields,
		},
		{
			"title: MVP\ncolumns: [todo]\ntasks: []\nmode: manual\n",
			"mode",
			"unknown_top_level_key",
			.Invalid_Fields,
		},
		{
			"schema_version: '1'\n",
			"schema_version",
			"invalid_schema_version_type",
			.Invalid_Fields,
		},
		{
			"schema_version: 2\nfuture: value\n",
			"schema_version",
			"unsupported_board_schema",
			.Unsupported_Schema,
		},
	}
	for c in cases {
		source := fmt.tprintf("---\nkadai: board\n%s---", c.header)
		doc := decode_board(source)
		defer destroy_board(&doc)
		testing.expect_value(t, doc.status, c.status)
		if testing.expect_value(t, len(doc.diagnostics), 1) {
			testing.expect_value(t, doc.diagnostics[0].field, c.field)
			testing.expect_value(t, doc.diagnostics[0].code, c.diagnostic)
		}
	}
}

@(test)
board_recognition_requires_a_root_marker :: proc(t: ^testing.T) {
	cases := []struct {
		source   : string,
		candidate: bool,
		status   : Decode_Status,
	} {
		{"---\nkadai: Board\n---", false, .Unrecognized},
		{"---\n---\nkadai: board\n", false, .Unrecognized},
		{"---\n# kadai: board\ninvalid: [\n---", false, .YAML_Error},
		{"---\nmetadata: {kadai: board}\ninvalid: [\n---", false, .YAML_Error},
		{"---\n'kadai': 'board' # known marker\ntitle: MVP\n", true, .Boundary_Error},
		{"---\nkadai: board\n'kadai': task\n---", true, .YAML_Error},
	}
	for c in cases {
		doc := decode_board(c.source)
		defer destroy_board(&doc)
		candidate, _, issue := recognize_candidate(&doc, yaml.DEFAULT_LIMITS)
		testing.expect_value(t, issue, "")
		testing.expect_value(t, candidate, c.candidate)
		testing.expect_value(t, doc.status, c.status)
	}
}
