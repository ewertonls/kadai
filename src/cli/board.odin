package cli

import "core:fmt"
import "core:io"
import "core:strings"
import "kadai:app"

@(private)
execute_board :: proc(
	cwd: string,
	a: Arguments,
	stdin: io.Reader,
	completed: ^string,
) -> (
	output, issue: string,
	code: Exit_Code,
) {
	expected :: "expected board create, list, show, remove, add-card, remove-card, reorder-card or move-card"
	if len(a.words) == 0 do return "", expected, .Usage
	action := a.words[0]
	if action != "create" && (len(a.columns) != 0 || a.stdin || a.body_file != "") {
		return "", "--column, --stdin and --body-file apply only to board create", .Usage
	}
	if action != "remove" && a.yes do return "", "--yes applies only to board remove", .Usage
	if action != "move-card" && a.force do return "", "--force applies only to board move-card", .Usage

	operation: string
	switch action {
	case "list":
		if len(a.words) != 1 do return "", "board list takes no positional arguments", .Usage
		boards, problem := app.list_boards(cwd, a.project, a.limits)
		if problem != "" do return "", problem, .Failure
		if a.json do return json_result(boards)
		b, alloc_err := strings.builder_make(context.temp_allocator)
		if alloc_err != nil do return "", "cannot encode board list", .Output_Failed
		w := strings.to_writer(&b)
		for board in boards {
			if write_terminal_field(w, board.path) != .None ||
			   write_parts(w, "  ") != .None ||
			   write_terminal_field(w, board.title) != .None ||
			   io.write_byte(w, '\n') != .None {
				return "", "cannot encode board list", .Output_Failed
			}
		}
		return strings.to_string(b), "", .Success
	case "show":
		if len(a.words) != 2 do return "", "board show requires a .md path", .Usage
		board, problem := app.get_board(cwd, a.project, a.words[1], a.limits)
		if problem != "" do return "", problem, .Failure
		if a.json do return json_result(board)
		b, alloc_err := strings.builder_make(context.temp_allocator)
		if alloc_err != nil do return "", "cannot allocate board output", .Output_Failed
		if err := write_board_text(strings.to_writer(&b), board); err != nil do return "", "cannot encode board output", .Output_Failed
		return strings.to_string(b), "", .Success
	case "create":
		if len(a.words) != 3 do return "", "board create requires a .md path and a title", .Usage
		body, problem := read_body_input(a, stdin)
		if problem != "" do return "", problem, .Failure
		operation, issue = app.create_board(
			cwd,
			a.project,
			{path = a.words[1], title = a.words[2], body = body, columns = a.columns},
			a.limits,
		)
	case "remove":
		if len(a.words) != 2 do return "", "board remove requires a .md path", .Usage
		if !a.yes do return "", "board remove requires --yes to delete a board", .Usage
		operation, issue = app.remove_board(cwd, a.project, a.words[1], a.limits)
	case "add-card", "remove-card":
		if len(a.words) != 3 do return "", fmt.tprintf("board %s requires a .md path and a task ID", action), .Usage
		operation, issue = app.change_board_membership(
			cwd,
			a.project,
			a.words[1],
			a.words[2],
			remove = action == "remove-card",
			limits = a.limits,
		)
	case "reorder-card":
		if len(a.words) != 5 || (a.words[3] != "before" && a.words[3] != "after") {
			return "", "board reorder-card requires PATH.md ID before|after ANCHOR_ID", .Usage
		}
		operation, issue = app.reorder_board_card(
			cwd,
			a.project,
			a.words[1],
			a.words[2],
			a.words[4],
			a.words[3] == "after",
			a.limits,
		)
	case "move-card":
		if len(a.words) != 4 do return "", "board move-card requires a .md path, a task ID and a destination status", .Usage
		operation, issue = app.move_board_card(
			cwd,
			a.project,
			a.words[1],
			a.words[2],
			a.words[3],
			a.force,
			a.limits,
		)
	case:
		return "", expected, .Usage
	}
	if issue != "" {
		if operation != "" do issue = fmt.tprintf("operation %s: %s", operation, issue)
		return "", issue, .Failure
	}
	if operation != "" do completed^ = fmt.tprintf("board %s completed (operation %s)", action, operation)
	if a.json do return json_result(operation)
	if operation == "" do return "", "", .Success
	return fmt.tprintf("%s\n", operation), "", .Success
}

@(private)
write_board_text :: proc(w: io.Writer, board: app.Board_Read) -> io.Error {
	write_terminal_field(w, board.title) or_return
	io.write_string(w, "  (") or_return
	write_terminal_field(w, board.path) or_return
	io.write_string(w, ")\n") or_return
	for group in board.groups {
		label := "Sem coluna" if group.status == "" else group.status
		write_parts(w, "\n", label, "\n") or_return
		if len(group.cards) == 0 do io.write_string(w, "  (none)\n") or_return
		for card in group.cards {
			io.write_string(w, "  ") or_return
			write_task_label(w, card) or_return
			io.write_byte(w, '\n') or_return
		}
	}
	if len(board.unresolved) == 0 do return nil
	io.write_string(w, "\nUnresolved references\n") or_return
	for ref in board.unresolved {
		write_parts(w, "  ", ref.written_id, " [", TARGET_RESOLUTIONS[ref.status], "]\n") or_return
		for item in ref.candidates {
			io.write_string(w, "    ") or_return
			write_terminal_field(w, item.path) or_return
			io.write_byte(w, '\n') or_return
		}
	}
	return nil
}
