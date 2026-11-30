package app

import "core:fmt"
import "core:strings"
import "kadai:document"
import "kadai:project"
import "kadai:storage"
import "kadai:task"

@(private)
Board_Membership_Action :: enum {
	Add,
	Remove,
	Reorder,
}

@(private)
Board_Membership_Edit :: struct {
	selector, id, anchor: string,
	action              : Board_Membership_Action,
	after               : bool,
	board               : document.Board_Document,
	version             : string,
}

change_board_membership :: proc(
	cwd: string,
	options: Project_Options,
	selector, id: string,
	remove := false,
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	operation, issue: string,
) {
	edit := Board_Membership_Edit {
		selector = selector,
		id       = id,
		action   = .Remove if remove else .Add,
	}
	return mutate_collection(
		cwd,
		options,
		plan_board_membership,
		&edit,
		limits,
		scan_tasks = !remove,
		prepare = read_board_membership,
	)
}

reorder_board_card :: proc(
	cwd: string,
	options: Project_Options,
	selector, id, anchor: string,
	after: bool,
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	operation, issue: string,
) {
	edit := Board_Membership_Edit {
		selector = selector,
		id       = id,
		anchor   = anchor,
		action   = .Reorder,
		after    = after,
	}
	return mutate_collection(
		cwd,
		options,
		plan_board_membership,
		&edit,
		limits,
		scan_tasks = false,
		prepare = read_board_membership,
	)
}

@(private)
read_board_membership :: proc(view: ^Collection, data: rawptr) -> (project.Scan_Usage, string) {
	edit := (^Board_Membership_Edit)(data)
	if !task.valid_id(edit.id) do return {}, fmt.tprintf("invalid task ID: %q", edit.id)
	board, version, issue := read_board(view.config, edit.selector, view.limits, mutation = true)
	if issue != "" do return {}, issue
	if edit.action == .Add {
		for ref in board.fields.tasks {
			if strings.equal_fold(ref, edit.id) do return {}, fmt.tprintf("%s: duplicate_board_task %s", board.path, edit.id)
		}
	}
	edit.board, edit.version = board, version
	return board_scan_usage(&edit.board), ""
}

@(private)
plan_board_membership :: proc(view: ^Collection, data: rawptr) -> ([]storage.Change, string) {
	context.allocator = context.temp_allocator
	edit := (^Board_Membership_Edit)(data)
	board := &edit.board
	id := edit.id
	if edit.action == .Add {
		target, problem := unique_task(view, id)
		if problem != "" do return nil, problem
		id = target.fields.id
	}
	cfg, limits := view.config, view.limits
	edited: string
	err: document.Header_Edit_Error
	if edit.action == .Reorder {
		edited, err = document.plan_board_order(
			board,
			id,
			edit.anchor,
			edit.after,
			cfg.vocabulary,
			limits.yaml,
		)
	} else {
		op := document.Sequence_Edit.Remove if edit.action == .Remove else .Append
		edited, err = document.plan_board_membership(board, op, id, cfg.vocabulary, limits.yaml)
	}
	if problem := patch_issue(err); problem != "" do return nil, problem
	if edited == "" do return nil, ""

	changes, alloc_err := make([]storage.Change, 1)
	if alloc_err != nil do return nil, "cannot allocate board change"
	changes[0] = {
		kind     = .Replace,
		board    = true,
		path     = strings.trim_prefix(
			storage.child(cfg.boards, board.path),
			storage.child(cfg.tasks, ""),
		),
		expected = edit.version,
		data     = transmute([]byte)edited,
	}
	return changes, ""
}
