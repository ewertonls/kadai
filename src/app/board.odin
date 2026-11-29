package app

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "kadai:document"
import "kadai:project"
import "kadai:storage"
import "kadai:task"

Board_Summary :: struct {
	path, title: string,
}

Board_Read :: struct {
	using summary : Board_Summary,
	columns, tasks: []string,
	source        : string,
	groups        : []Board_Group,
	unresolved    : []Target,
}

Board_Group :: struct {
	status: string, // Empty for the derived unplaced group.
	cards : [dynamic]^Task_Candidate,
}

Create_Board :: struct {
	path, title, body: string,
	columns          : []string,
}

list_boards :: proc(
	cwd: string,
	options: Project_Options,
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	[]Board_Summary,
	string,
) {
	if !project.valid_scan_limits(limits) do return nil, "invalid scan limits"
	cfg, issue := project.resolve(cwd, options, limits.yaml)
	if issue != "" do return nil, issue
	inv := project.scan_boards(cfg, limits)
	if !inv.complete do return nil, inv.problem
	rows := make([dynamic]Board_Summary, context.temp_allocator)
	for board in inv.candidates {
		if board.status != .Decoded do continue
		if _, err := append(&rows, Board_Summary{board.path, board.fields.title}); err != nil do return nil, "cannot allocate board list"
	}
	return rows[:], ""
}

get_board :: proc(
	cwd: string,
	options: Project_Options,
	path: string,
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	Board_Read,
	string,
) {
	if !project.valid_scan_limits(limits) do return {}, "invalid scan limits"
	cfg, issue := project.resolve(cwd, options, limits.yaml)
	if issue != "" do return {}, issue
	board, _, problem := read_board(cfg, path, limits)
	if problem != "" do return {}, problem
	index := board_task_index(cfg, &board, limits)
	if !index.complete do return {}, index.problem

	context.allocator = context.temp_allocator
	columns := board.fields.columns
	unplaced := len(columns)
	groups, alloc_err := make([]Board_Group, unplaced + 1)
	if alloc_err != nil do return {}, "cannot allocate board groups"
	by_status: map[string]int
	for status, i in columns {
		groups[i].status = status
		if _, err := map_insert(&by_status, status, i); err != nil do return {}, "cannot index board columns"
	}
	unresolved: [dynamic]Target
	for id in board.fields.tasks {
		target, ok := resolve_reference(&index, id)
		if !ok do return {}, "cannot resolve board reference"
		if target.status != .Resolved {
			if _, err := append(&unresolved, target); err != nil do return {}, "cannot allocate unresolved references"
			continue
		}
		card := target.candidates[0]
		column, found := by_status[card.fields.status]
		if !found do column = unplaced
		if _, err := append(&groups[column].cards, card); err != nil do return {}, "cannot allocate board cards"
	}
	if len(groups[unplaced].cards) == 0 do groups = groups[:unplaced]
	return {
			summary = {board.path, board.fields.title},
			columns = columns,
			tasks = board.fields.tasks,
			source = board.source,
			groups = groups,
			unresolved = unresolved[:],
		},
		""
}

@(private)
board_task_index :: proc(
	cfg: project.Config,
	board: ^document.Board_Document,
	limits: Scan_Limits,
	budget: ^project.Glob_Budget = nil,
) -> project.Index {
	return project.build_index(
		project.scan(cfg, limits, budget, prior_usage = board_scan_usage(board)),
	)
}

@(private)
board_scan_usage :: proc(board: ^document.Board_Document) -> project.Scan_Usage {
	return {
		entries = 1,
		markdown = 1,
		bytes = i64(board.parts.header.end - board.parts.header.start),
		nodes = i64(board.probe.nodes),
	}
}

@(private)
read_board :: proc(
	cfg: project.Config,
	selector: string,
	limits: Scan_Limits,
	mutation := false,
) -> (
	board: document.Board_Document,
	version, issue: string,
) {
	context.allocator = context.temp_allocator
	path, problem := project.board_path(cfg, selector)
	if problem != "" do return {}, "", problem
	f, err := storage.read_file(path, mutation)
	if err != nil do return {}, "", fmt.tprintf("%s: %s", selector, os.error_string(err))
	defer os.close(f)
	before, stat_err := storage.file_info(f)
	if stat_err != nil do return {}, "", fmt.tprintf("%s: %s", selector, os.error_string(stat_err))
	if before.size > i64(limits.source_bytes) do return {}, "", fmt.tprintf("%s: task_source_bytes limit exceeded", selector)
	bytes, read_err := storage.read_bounded(f, limits.source_bytes)
	if read_err != nil do return {}, "", fmt.tprintf("%s: %s", selector, os.error_string(read_err))
	after, after_err := storage.file_info(f)
	if after_err != nil ||
	   after.size != before.size ||
	   after.modification_time != before.modification_time {
		return {}, "", fmt.tprintf("%s: board changed during read", selector)
	}
	actual, path_err := storage.opened_path(f)
	if path_err != nil do return {}, "", fmt.tprintf("%s: %s", selector, os.error_string(path_err))
	prefix := storage.child(cfg.boards, "")
	if !strings.has_prefix(actual, prefix) || !strings.has_suffix(actual, ".md") {
		return {}, "", fmt.tprintf("%s: expected a .md file beneath the effective board root", selector)
	}
	relative := actual[len(prefix):]
	board = document.decode_board(
		string(bytes),
		cfg.vocabulary,
		limits.source_bytes,
		limits.yaml,
		relative,
	)
	if issue = board_problem(&board); issue != "" do return {}, "", issue
	if mutation do version = storage.file_version(after, bytes)
	return
}

@(private)
board_problem :: proc(doc: ^document.Board_Document) -> string {
	if doc.status == .Decoded do return ""
	if len(doc.diagnostics) == 0 {
		message :=
			"expected a Kadai board" if doc.status == .Unrecognized else "cannot decode board"
		return fmt.tprintf("%s: %s", doc.path, message)
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s: invalid or unsupported board", doc.path)
	for d in doc.diagnostics {
		fmt.sbprintf(&b, "\n%s", d.code)
		if d.field != "" do fmt.sbprintf(&b, " (%s)", d.field)
		fmt.sbprintf(&b, ": %s", d.message)
	}
	return strings.to_string(b)
}

create_board :: proc(
	cwd: string,
	options: Project_Options,
	request: Create_Board,
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	operation, issue: string,
) {
	req := request
	return mutate_collection(cwd, options, plan_create_board, &req, limits, boards_only = true)
}

@(private)
plan_create_board :: proc(view: ^Collection, data: rawptr) -> ([]storage.Change, string) {
	context.allocator = context.temp_allocator
	req := (^Create_Board)(data)
	path, issue := project.board_path(view.config, req.path, .Create)
	if issue != "" do return nil, issue
	l := view.limits
	if !task.valid_title(req.title) do return nil, "invalid board title"
	if len(req.title) > l.yaml.bytes do return nil, "title exceeds yaml_document_bytes"
	if len(req.body) > l.source_bytes do return nil, "body exceeds task_source_bytes"
	columns := req.columns
	if len(columns) == 0 do columns = {"todo", "in_progress", "blocked", "done", "canceled"}
	column_bytes := 0
	for column in columns {
		if !task.valid_status(column, view.config.vocabulary) do return nil, fmt.tprintf("unknown board column: %s", column)
		if len(column) + 2 > l.yaml.bytes - column_bytes do return nil, "columns exceed yaml_document_bytes"
		column_bytes += len(column) + 2
	}
	slugs, join_err := strings.join(columns, ", ", context.temp_allocator)
	if join_err != nil do return nil, "cannot allocate board columns"
	header := fmt.tprintf(
		"---\nkadai: board\nschema_version: 1\ntitle: %q\ncolumns: [%s]\ntasks: []\n---\n",
		req.title,
		slugs,
	)
	if len(header) > l.source_bytes - len(req.body) do return nil, "board exceeds task_source_bytes"
	source, alloc_err := strings.concatenate({header, req.body}, context.temp_allocator)
	if alloc_err != nil do return nil, "cannot allocate board source"
	doc := document.decode_board(source, view.config.vocabulary, l.source_bytes, l.yaml, req.path)
	if issue = board_problem(&doc); issue != "" do return nil, issue
	if doc.fields.title != req.title ||
	   doc.parts.body.start != len(header) ||
	   !slice.equal(doc.fields.columns, columns) {
		return nil, "cannot encode board without changing its fields"
	}
	changes, change_err := make([]storage.Change, 1)
	if change_err != nil do return nil, "cannot allocate board change"
	changes[0] = {
		kind  = .Create,
		board = true,
		path  = strings.trim_prefix(path, storage.child(view.config.tasks, "")),
		data  = transmute([]byte)source,
	}
	return changes, ""
}

remove_board :: proc(
	cwd: string,
	options: Project_Options,
	selector: string,
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	operation, issue: string,
) {
	path := selector
	return mutate_collection(cwd, options, plan_remove_board, &path, limits, boards_only = true)
}

@(private)
plan_remove_board :: proc(view: ^Collection, data: rawptr) -> ([]storage.Change, string) {
	context.allocator = context.temp_allocator
	board, version, issue := read_board(
		view.config,
		(^string)(data)^,
		view.limits,
		mutation = true,
	)
	if issue != "" do return nil, issue
	path := storage.child(view.config.boards, board.path)
	changes, change_err := make([]storage.Change, 1)
	if change_err != nil do return nil, "cannot allocate board change"
	changes[0] = {
		kind     = .Delete,
		board    = true,
		path     = strings.trim_prefix(path, storage.child(view.config.tasks, "")),
		expected = version,
	}
	return changes, ""
}
