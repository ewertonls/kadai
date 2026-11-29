#+test
package document

import "core:fmt"
import "core:testing"
import "kadai:yaml"

@(test)
board_membership_patches_block_items_in_place :: proc(t: ^testing.T) {
	header :: "\uFEFF---\r\nkadai: board\r\ntitle: MVP\r\ncolumns: [todo]\r\n"
	tail   :: "---\r\n# Notes\nKeep verbatim"
	cases := []struct {
		before, after, id: string,
		edit             : Sequence_Edit,
	} {
		{
			"tasks: # Cards\r\n  - T-001 # Keep\r\n",
			"tasks: # Cards\r\n  - T-001 # Keep\r\n  - 'NULL'\r\n",
			"NULL",
			.Append,
		},
		{"tasks:\r\n- T-001\r\n", "tasks:\r\n  []\r\n", "t-001", .Remove},
	}
	for c in cases {
		source := fmt.tprintf("%s%s%s", header, c.before, tail)
		doc := decode_board(source)
		defer destroy_board(&doc)
		if !testing.expect_value(t, doc.status, .Decoded) do continue
		edited, err := plan_board_membership(&doc, c.edit, c.id, {}, yaml.DEFAULT_LIMITS)
		defer delete(edited)
		if !testing.expectf(t, err == nil, "%v", err) {
			if d, ok := err.(yaml.Diagnostic); ok do yaml.destroy_diagnostic(&d)
			continue
		}
		testing.expect_value(t, edited, fmt.tprintf("%s%s%s", header, c.after, tail))
	}
}

@(test)
board_membership_refuses_to_drop_a_comment_on_removal :: proc(t: ^testing.T) {
	source :: "---\nkadai: board\ntitle: MVP\ncolumns: [todo]\ntasks:\n  - A # keep this explanation\n---\n"
	doc := decode_board(source)
	defer destroy_board(&doc)
	edited, err := plan_board_membership(&doc, .Remove, "A", {}, yaml.DEFAULT_LIMITS)
	defer delete(edited)
	testing.expect_value(t, edited, "")
	if d, ok := err.(yaml.Diagnostic); testing.expect(t, ok) {
		defer yaml.destroy_diagnostic(&d)
		testing.expect_value(t, d.code, "unsafe_source_patch")
	}
}

@(test)
board_order_moves_block_items_with_their_inline_comments :: proc(t: ^testing.T) {
	head   :: "---\r\nkadai: board\r\ntitle: MVP\r\ncolumns: [todo]\r\ntasks:\r\n"
	tail   :: "---\r\n# Notes"
	first  :: "  - 'A' # First\r\n"
	second :: "  - B # Second\n"
	third  :: "  - C # Third\r\n"
	doc := decode_board(head + first + second + third + tail)
	defer destroy_board(&doc)
	edited, err := plan_board_order(&doc, "c", "a", false, {}, yaml.DEFAULT_LIMITS)
	defer delete(edited)
	if !testing.expectf(t, err == nil, "%v", err) {
		if d, ok := err.(yaml.Diagnostic); ok do yaml.destroy_diagnostic(&d)
		return
	}
	testing.expect_value(t, edited, head + third + first + second + tail)
}

@(test)
board_order_refuses_ambiguous_comment_attachment :: proc(t: ^testing.T) {
	head :: "---\nkadai: board\ntitle: MVP\ncolumns: [todo]\ntasks:"
	for list in ([]string{"\n  - A\n  # Important\n  - B\n", " [A, B # Important\n  ]\n"}) {
		doc := decode_board(fmt.tprintf("%s%s---\n", head, list))
		defer destroy_board(&doc)
		if !testing.expect_value(t, doc.status, .Decoded) do continue
		edited, err := plan_board_order(&doc, "b", "a", false, {}, yaml.DEFAULT_LIMITS)
		defer delete(edited)
		testing.expect_value(t, edited, "")
		if d, ok := err.(yaml.Diagnostic); testing.expect(t, ok) {
			defer yaml.destroy_diagnostic(&d)
			testing.expect_value(t, d.code, "unsafe_source_patch")
		}
	}
}
