package document

import "core:strings"
import "kadai:task"
import "kadai:yaml"

// Reorder references by their stored IDs. Empty success means the requested
// order is already present. A nonempty result is an owned Markdown buffer.
@(require_results)
plan_board_order :: proc(
	doc: ^Board_Document,
	id, anchor: string,
	after: bool,
	vocabulary: task.Vocabulary,
	limits: yaml.Limits,
) -> (
	candidate: string,
	err: Header_Edit_Error,
) {
	name :: "tasks"
	if doc.status != .Decoded {
		return "",
			yaml.diagnostic(
				doc.path,
				"unsafe_source_patch",
				name,
				"Select a valid v1 board.",
			) or_return
	}
	node := yaml.lookup(&doc.root, name)
	loc := markdown_location(doc.parts.header, node.location)
	if !task.valid_id(id) || !task.valid_id(anchor) {
		return "",
			yaml.diagnostic(
				doc.path,
				"invalid_board_task_id",
				name,
				"Supply valid task IDs.",
				loc,
			) or_return
	}
	items := node.items[:]
	from := find_sequence_item(doc, name, items, id, loc, ids = true) or_return
	position := find_sequence_item(doc, name, items, anchor, loc, ids = true) or_return
	if from == position {
		return "",
			yaml.diagnostic(
				doc.path,
				"invalid_board_anchor",
				name,
				"Use a different card as the anchor.",
				loc,
			) or_return
	}
	to := position + (1 if after else 0)
	if from < to do to -= 1
	if from == to do return

	first, last := min(from, to), max(from, to)
	spans := make([]Byte_Range, last - first + 1) or_return
	defer delete(spans)
	header := doc.source[doc.parts.header.start:doc.parts.header.end]
	if !board_order_spans(header, node, items[first:last + 1], spans) {
		return "",
			yaml.diagnostic(
				doc.path,
				"unsafe_source_patch",
				name,
				"Reorder cards with isolated items and unambiguous comments.",
				loc,
			) or_return
	}
	parts := make([]string, 2 * len(spans) - 1) or_return
	defer delete(parts)
	for span, i in spans {
		original := spans[board_order_index(first + i, from, to) - first]
		parts[2 * i] = header[original.start:original.end]
		if i > 0 do parts[2 * i - 1] = header[spans[i - 1].end:span.start]
	}
	edited := splice_header_parts(
		doc,
		{spans[0].start, spans[len(spans) - 1].end},
		parts,
	) or_return
	defer if err != nil {delete(edited)}

	proposed := decode_board_patch(doc, edited, loc, vocabulary, limits) or_return
	defer destroy_board(&proposed)
	moved := yaml.lookup(&proposed.root, name).items
	matches := len(moved) == len(items)
	for &item, i in moved {
		if !matches || !same_yaml_value(&item, &items[board_order_index(i, from, to)]) {
			matches = false
			break
		}
	}
	if !matches {
		return "",
			yaml.diagnostic(
				doc.path,
				"unsafe_source_patch",
				name,
				"The edit must preserve the card IDs in the requested order.",
				loc,
			) or_return
	}
	return edited, nil
}

// Original index for each position after shifting one item.
@(private)
board_order_index :: proc(i, from, to: int) -> int {
	if i == to do return from
	if from <= i && i < to do return i + 1
	if to < i && i <= from do return i - 1
	return i
}

@(private)
board_order_spans :: proc(
	header: string,
	node: ^yaml.Node,
	items: []yaml.Node,
	spans: []Byte_Range,
) -> bool {
	style := node.style
	if style == .Flow && !single_line_flow_sequence(header, node) do return false
	for &item, i in items {
		span := item.span
		#partial switch style {
		case .Flow:
			if !single_line_token(&item, header[span.start:span.end]) do return false
		case .Block:
			line, ok := block_item_line(header, &item)
			if !ok do return false
			tail := strings.trim(header[span.end:line.end - 1], " \t\r")
			if tail != "" && !strings.has_prefix(tail, "#") do return false
			span = line
		case:
			return false
		}
		if i > 0 {
			gap := header[spans[i - 1].end:span.start]
			if style == .Flow && strings.trim(gap, " \t") != "," do return false
			if style == .Block && strings.trim(gap, " \t\r\n") != "" do return false
		}
		spans[i] = span
	}
	block_range := Byte_Range{spans[0].start, spans[len(spans) - 1].end}
	return style != .Block || !adjacent_comment(header, block_range)
}
