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
		boards_only = true,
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
	edit := Board_Membership_Edit{selector, id, anchor, .Reorder, after}
	return mutate_collection(
		cwd,
		options,
		plan_board_membership,
		&edit,
		limits,
		boards_only = true,
	)
}

@(private)
plan_board_membership :: proc(view: ^Collection, data: rawptr) -> ([]storage.Change, string) {
	context.allocator = context.temp_allocator
	edit := (^Board_Membership_Edit)(data)
	if !task.valid_id(edit.id) do return nil, fmt.tprintf("invalid task ID: %q", edit.id)
	cfg, limits := view.config, view.limits
	board, version, issue := read_board(cfg, edit.selector, limits, mutation = true)
	if issue != "" do return nil, issue

	id := edit.id
	if edit.action == .Add {
		for ref in board.fields.tasks {
			if strings.equal_fold(ref, id) do return nil, fmt.tprintf("%s: duplicate_board_task %s", board.path, id)
		}
		view.index = board_task_index(cfg, &board, limits, &view.glob_budget)
		if !view.index.complete do return nil, view.index.problem
		target, problem := unique_task(view, id)
		if problem != "" do return nil, problem
		id = target.fields.id
	}
	edited: string
	err: document.Header_Edit_Error
	if edit.action == .Reorder {
		edited, err = document.plan_board_order(
			&board,
			id,
			edit.anchor,
			edit.after,
			cfg.vocabulary,
			limits.yaml,
		)
	} else {
		op := document.Sequence_Edit.Remove if edit.action == .Remove else .Append
		edited, err = document.plan_board_membership(&board, op, id, cfg.vocabulary, limits.yaml)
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
		expected = version,
		data     = transmute([]byte)edited,
	}
	return changes, ""
}
