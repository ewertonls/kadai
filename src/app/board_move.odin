package app

import "core:fmt"
import "core:slice"
import "core:strings"
import "kadai:project"
import "kadai:storage"
import "kadai:task"

@(private)
Board_Card_Move :: struct {
	selector, id, status: string,
	force               : bool,
}

move_board_card :: proc(
	cwd: string,
	options: Project_Options,
	selector, id, status: string,
	force := false,
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	operation, issue: string,
) {
	edit := Board_Card_Move{selector, id, status, force}
	return mutate_collection(
		cwd,
		options,
		plan_board_move,
		&edit,
		limits,
		prepare_scan = check_board_move,
	)
}

@(private)
check_board_move :: proc(view: ^Collection, data: rawptr) -> (project.Scan_Usage, string) {
	edit := (^Board_Card_Move)(data)
	if !task.valid_id(edit.id) do return {}, fmt.tprintf("invalid task ID: %q", edit.id)
	board, _, issue := read_board(view.config, edit.selector, view.limits)
	if issue != "" do return {}, issue
	if !slice.contains(board.fields.columns, edit.status) do return {}, fmt.tprintf("%s: %q is not a board column", board.path, edit.status)
	for id in board.fields.tasks {
		if strings.equal_fold(id, edit.id) do return board_scan_usage(&board), ""
	}
	return {}, fmt.tprintf("%s: task %s is not a board member", board.path, edit.id)
}

@(private)
plan_board_move :: proc(view: ^Collection, data: rawptr) -> ([]storage.Change, string) {
	edit := (^Board_Card_Move)(data)
	item, issue := unique_task(view, edit.id)
	if issue != "" do return nil, issue
	update := Update {
		id     = edit.id,
		field  = "status",
		values = {edit.status},
		force  = edit.force,
	}
	return plan_task_update(view, &update, item)
}
