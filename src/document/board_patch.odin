package document

import "kadai:task"
import "kadai:yaml"

// Edit only the stored membership. The caller resolves new IDs in the
// effective collection before passing their spelling here.
@(require_results)
plan_board_membership :: proc(
	doc: ^Board_Document,
	edit: Sequence_Edit,
	id: string,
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
	if len(id) > limits.bytes {
		return "",
			yaml.limit_diagnostic(
				doc.path,
				"yaml_document_bytes",
				len(id),
				limits.bytes,
				loc,
			) or_return
	}
	if !task.valid_id(id) {
		return "",
			yaml.diagnostic(
				doc.path,
				"invalid_board_task_id",
				name,
				"Supply a valid task ID.",
				loc,
			) or_return
	}
	items := node.items[:]
	want := Expected_Sequence{items, edit, id, len(items)}
	quote, token: string
	switch edit {
	case .Append:
		token = id
		if !plain_text_allowed(id) do quote = "'"
	case .Remove:
		want.index = find_sequence_item(doc, name, items, id, loc, ids = true) or_return
		loc = markdown_location(doc.parts.header, items[want.index].location)
	}
	edited := splice_sequence_item(doc, node, want.index, name, quote, token, loc) or_return
	defer if err != nil {delete(edited)}

	after := decode_board_patch(doc, edited, loc, vocabulary, limits) or_return
	defer destroy_board(&after)
	if !sequence_matches(yaml.lookup(&after.root, name), want) {
		return "",
			yaml.diagnostic(
				doc.path,
				"unsafe_source_patch",
				name,
				"The edit must preserve every other board reference.",
				loc,
			) or_return
	}
	return edited, nil
}

@(private)
decode_board_patch :: proc(
	doc: ^Board_Document,
	edited: string,
	loc: yaml.Location,
	vocabulary: task.Vocabulary,
	limits: yaml.Limits,
) -> (
	after: Board_Document,
	err: Header_Edit_Error,
) {
	parsed := decode_board(
		edited,
		vocabulary,
		doc.frontmatter_limits.task_source_bytes,
		limits,
		doc.path,
	) or_return
	defer if err != nil {destroy_board(&parsed)}
	if parsed.status != .Decoded && len(parsed.diagnostics) > 0 {
		problem := take_diagnostic(&parsed, 0)
		problem.location = loc
		return {}, problem
	}
	if parsed.status != .Decoded ||
	   !unrelated_yaml_fields_match(&doc.root, &parsed.root, "tasks") {
		return {},
			yaml.diagnostic(
				doc.path,
				"unsafe_source_patch",
				"tasks",
				"The edit must preserve unrelated board fields.",
				loc,
			) or_return
	}
	return parsed, nil
}
