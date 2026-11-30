package document

import "base:runtime"
import "core:strings"
import "kadai:task"
import "kadai:yaml"

Board_Fields :: struct {
	title         : string,
	schema_version: yaml.Integer,
	columns, tasks: []string,
}

Board_Document :: struct {
	using markdown: Markdown_Document,
	fields        : Board_Fields,
}

destroy_board :: proc(doc: ^Board_Document) {
	destroy_markdown(doc)
	delete(doc.fields.columns)
	delete(doc.fields.tasks)
	doc^ = {}
}

// Source and path are borrowed. The document owns its parsed fields.
decode_board :: proc(
	source: string,
	vocabulary := task.Vocabulary{},
	source_bytes := DEFAULT_FRONTMATTER_LIMITS.task_source_bytes,
	yaml_limits := yaml.DEFAULT_LIMITS,
	path := "",
) -> (
	doc: Board_Document,
	alloc_err: runtime.Allocator_Error,
) #optional_allocator_error {
	doc.markdown = {
		source             = source,
		path               = path,
		frontmatter_limits = {source_bytes, yaml_limits.bytes},
	}
	matched, err := decode_markdown(&doc, "board", yaml_limits)
	alloc_err = err
	if matched && alloc_err == nil do alloc_err = decode_board_fields(&doc, vocabulary)
	if alloc_err != nil {
		destroy_board(&doc)
		doc.markdown = {
			source = source,
			path   = path,
			status = .Allocation_Error,
		}
	}
	return
}

@(private)
decode_board_fields :: proc(
	doc: ^Board_Document,
	vocabulary: task.Vocabulary,
) -> runtime.Allocator_Error {
	version := yaml.lookup(&doc.root, "schema_version")
	n, valid := schema_version(version)
	if !valid {
		doc.status = .Invalid_Fields
		code, message := field_problem("schema_version", .Invalid_Value, version)
		return field_diagnostic(doc, code, "schema_version", message, version)
	}
	doc.fields.schema_version = n
	if n.digits != "1" {
		doc.status = .Unsupported_Schema
		return field_diagnostic(
			doc,
			"unsupported_board_schema",
			"schema_version",
			"Use a Kadai version that supports this board schema.",
			version,
		)
	}

	title := yaml.lookup(&doc.root, "title")
	present := board_required(doc, "title", title) or_return
	if present {
		if task.valid_title(title.text) {
			doc.fields.title = title.text
		} else {
			field_diagnostic(
				doc,
				"invalid_title",
				"title",
				"Use a nonblank single-line title.",
				title,
			) or_return
		}
	}
	doc.fields.columns = read_board_list(doc, "columns", vocabulary) or_return
	doc.fields.tasks = read_board_list(doc, "tasks", vocabulary) or_return
	for &entry in doc.root.entries {
		if entry.key.kind != .String {
			field_diagnostic(
				doc,
				"non_string_mapping_key",
				entry.key.text,
				"Use a string key. Quote numeric, boolean or null key names.",
				&entry.key,
			) or_return
			continue
		}
		switch entry.key.text {
		case "kadai", "schema_version", "title", "columns", "tasks":
		case:
			field_diagnostic(
				doc,
				"unknown_top_level_key",
				entry.key.text,
				"Use a field supported by the board schema.",
				&entry.key,
			) or_return
		}
	}
	doc.status = .Decoded if len(doc.diagnostics) == 0 else .Invalid_Fields
	return nil
}

@(private)
board_required :: proc(
	doc: ^Board_Document,
	name: string,
	node: ^yaml.Node,
) -> (
	bool,
	runtime.Allocator_Error,
) {
	if node == nil {
		return false, field_diagnostic(
			doc,
			"missing_required_field",
			name,
			"Add this required field to the board header.",
			nil,
		)
	}
	if node.kind == .Null {
		return false, field_diagnostic(
			doc,
			"required_null",
			name,
			"Replace null with a value for this required field.",
			node,
		)
	}
	return true, nil
}

@(private)
read_board_list :: proc(
	doc: ^Board_Document,
	name: string,
	vocabulary: task.Vocabulary,
) -> (
	values: []string,
	err: runtime.Allocator_Error,
) {
	node := yaml.lookup(&doc.root, name)
	present := board_required(doc, name, node) or_return
	if !present do return

	references := name == "tasks"
	if node.kind != .Sequence || (!references && len(node.items) == 0) {
		message :=
			"Use a sequence of task IDs." if references else "Use a nonempty sequence of configured status slugs."
		return nil, field_diagnostic(doc, "invalid_board_list", name, message, node)
	}
	seen: map[string]bool
	defer {
		if references {
			for key in seen do delete(key)
		}
		delete(seen)
	}
	prior := len(doc.diagnostics)
	for &item in node.items {
		scalar := item.kind != .Null && item.kind != .Sequence && item.kind != .Mapping
		valid :=
			scalar &&
			(task.valid_id(item.text) if references else task.valid_status(item.text, vocabulary))
		if !valid {
			code := "invalid_board_task_id" if references else "invalid_board_column"
			message := "Use a valid task ID." if references else "Use a configured status slug."
			field_diagnostic(doc, code, name, message, &item) or_return
			continue
		}
		key := item.text
		if references {
			key = strings.to_lower(key) or_return // valid IDs are ASCII
			if len(key) != len(item.text) {
				delete(key)
				return nil, .Out_Of_Memory
			}
		}
		if key in seen {
			if references do delete(key)
			code := "duplicate_board_task" if references else "duplicate_board_column"
			message :=
				"Keep each task ID only once, including variants that differ only in case." if references else "Keep each status slug only once."
			field_diagnostic(doc, code, name, message, &item) or_return
			continue
		}
		if _, insert_err := map_insert(&seen, key, true); insert_err != nil {
			if references do delete(key)
			return nil, insert_err
		}
	}
	if len(doc.diagnostics) != prior do return
	values = make([]string, len(node.items)) or_return
	for item, i in node.items do values[i] = item.text
	return
}
