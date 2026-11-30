#+test
package cli

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "kadai:storage"

@(test)
validate_reports_board_definitions_and_references_under_a_shared_budget :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-validate-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	boards_flag :: "--boards-root=planning"
	board_path  :: "planning/releases/a.md"
	broken_path :: "planning/releases/b.md"
	board       :: "\uFEFF---\r\nkadai: board\r\ntitle: Release\r\ncolumns: [review, unknown]\r\ntasks: [t-001, T-Gone, 'bad id']\r\n---\r\n# Keep\r\n"
	broken      :: "---\nkadai: board\ncolumns: [\n---\n"
	if !testing.expect(t, os.mkdir_all(storage.child(root, "tasks/planning/releases")) == nil) do return
	for fixture in ([]struct {
			path, text: string,
		}{{".kadai.yaml", "statuses: {review: in_progress}\n"}, {"tasks/a.md", "---\nkadai: task\nid: T-001\ntitle: Found\nstatus: canceled\n---\n"}, {"tasks/b.md", "---\nkadai: task\nid: T-002\ntitle: Another\nstatus: todo\n---\n"}, {"tasks/" + board_path, board}, {"tasks/" + broken_path, broken}}) {
		if !testing.expect(t, os.write_entire_file(storage.child(root, fixture.path), fixture.text) == nil) do return
	}

	checked := invoke_cli(
		t,
		{"validate", project, boards_flag, "--limit=markdown_candidates=4", "--json"},
		1,
	)
	report := parse_result(t, checked.stdout).(json.Object)
	testing.expect(t, report["scan_complete"].(bool))
	findings := report["findings"].(json.Array)
	if !testing.expect_value(t, len(findings), 4) do return
	column := findings[0].(json.Object)
	testing.expect_value(t, column["path"].(string), board_path)
	testing.expect_value(t, column["code"].(string), "invalid_board_column")
	testing.expect_value(t, column["field"].(string), "columns")
	missing := findings[1].(json.Object)
	testing.expect_value(t, missing["path"].(string), board_path)
	testing.expect_value(t, missing["code"].(string), "missing_board_task")
	testing.expect_value(t, missing["field"].(string), "tasks")
	testing.expect_value(t, missing["target_id"].(string), "T-Gone")
	loc := missing["location"].(json.Object)
	testing.expect_value(t, loc["line"].(i64), 5)
	testing.expect_value(t, loc["column"].(i64), 16)
	testing.expect_value(t, findings[2].(json.Object)["code"].(string), "invalid_board_task_id")
	syntax := findings[3].(json.Object)
	testing.expect_value(t, syntax["path"].(string), broken_path)
	testing.expect_value(t, syntax["code"].(string), "yaml_syntax")

	partial := invoke_cli(
		t,
		{"validate", project, boards_flag, "--limit=markdown_candidates=3", "--json"},
		1,
	)
	report = parse_result(t, partial.stdout).(json.Object)
	testing.expect(t, !report["scan_complete"].(bool))
	findings = report["findings"].(json.Array)
	if testing.expect_value(t, len(findings), 4) {
		testing.expect_value(
			t,
			findings[0].(json.Object)["code"].(string),
			"board_scan_incomplete",
		)
		testing.expect_value(t, findings[2].(json.Object)["code"].(string), "missing_board_task")
	}
	partial = invoke_cli(t, {"validate", project, boards_flag, "--limit=markdown_candidates=1"}, 1)
	testing.expect(t, strings.contains(partial.stdout, "Task scan incomplete."), partial.stdout)
	testing.expect(t, !strings.contains(partial.stdout, "missing_board_task"), partial.stdout)
	source, read_err := os.read_entire_file(
		storage.child(root, "tasks/" + board_path),
		context.temp_allocator,
	)
	testing.expect(t, read_err == nil && string(source) == board)
	testing.expect(t, !os.exists(storage.child(root, "tasks/.kadai")))
}

@(test)
board_commands_use_the_collection_journal_and_recorded_path :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-cli-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	config :: "tasks: {root: work}\nboards: {root: releases}\nstatuses: {review: in_progress, 'null': in_progress}\n"
	if !testing.expect(t, os.write_entire_file(storage.child(root, ".kadai.yaml"), config) == nil) do return

	list := invoke_cli(t, {"board", "list", project, "--json"})
	testing.expect_value(t, len(parse_result(t, list.stdout).(json.Array)), 0)
	testing.expect(t, !os.exists(storage.child(root, "work")))

	selector   :: "sprints/MVP.md"
	other_root :: "--boards-root=drafts"
	title      :: "Entrega do \"MVP\""
	body       :: "# Release\r\nKeep this exact body"
	reader: strings.Reader
	input := strings.to_reader(&reader, body)
	_ = invoke_cli(
		t,
		{
			"board",
			"create",
			selector,
			title,
			project,
			"--column",
			"review",
			"--column=null",
			"--stdin",
		},
		stdin = input,
	)
	other := invoke_cli(t, {"board", "create", selector, "Draft", project, other_root, "--json"})
	create_draft := parse_result(t, other.stdout).(json.Object)["operation"].(string)
	list = invoke_cli(t, {"board", "list", project, "--json"})
	rows := parse_result(t, list.stdout).(json.Array)
	if !testing.expect_value(t, len(rows), 1) do return
	testing.expect_value(t, rows[0].(json.Object)["path"].(string), selector)
	testing.expect_value(t, rows[0].(json.Object)["title"].(string), title)
	detail := invoke_cli(t, {"board", "show", selector, project, "--json"})
	board := parse_result(t, detail.stdout).(json.Object)
	testing.expect_value(t, board["schema_version"].(i64), 1)
	columns := board["columns"].(json.Array)
	if !testing.expect_value(t, len(columns), 2) do return
	testing.expect_value(t, columns[0].(string), "review")
	testing.expect_value(t, columns[1].(string), "null")
	testing.expect_value(t, len(board["tasks"].(json.Array)), 0)
	expect_workflow_body(t, board, body)
	shown := invoke_cli(t, {"board", "show", selector, project})
	testing.expect(t, strings.contains(shown.stdout, selector))
	testing.expect(t, strings.contains(shown.stdout, "\nreview\n  (none)\n"))
	testing.expect(t, strings.contains(shown.stdout, "\nnull\n  (none)\n"))

	path := storage.child(root, "work/releases/" + selector)
	draft := storage.child(root, "work/drafts/" + selector)
	task := storage.child(root, "work/task.md")
	task_source :: "---\nkadai: task\nid: T-001\ntitle: Shared task\nstatus: review\n---\r\n"
	if !testing.expect(t, os.write_entire_file(task, task_source) == nil) do return
	// A board edited by hand must return with the same metadata and body bytes.
	manual ::
		"\uFEFF---\r\nkadai: board\r\ntitle: Edited by hand\r\ncolumns: [review]\r\ntasks: [T-001] # member\r\n---\r\n" +
		body
	if !testing.expect(t, os.write_entire_file(path, manual) == nil) do return
	_ = invoke_cli(t, {"board", "remove", selector, project}, 2)
	testing.expect(t, os.exists(path))
	result := invoke_cli(t, {"board", "remove", selector, project, "--yes", "--json"})
	remove := parse_result(t, result.stdout).(json.Object)["operation"].(string)
	testing.expect(t, !os.exists(path) && os.exists(draft))
	conflict := invoke_cli(t, {"recover", "rollback", remove, project, other_root, "--yes"}, 1)
	testing.expect(
		t,
		strings.contains(conflict.stderr, "outside the effective board root"),
		conflict.stderr,
	)
	testing.expect(t, !os.exists(path) && os.exists(draft))

	_ = invoke_cli(t, {"recover", "rollback", remove, project, "--yes"})
	restored, read_err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, read_err == nil && string(restored) == manual)
	_ = invoke_cli(t, {"recover", "rollback", create_draft, project, other_root, "--yes"})
	testing.expect(t, !os.exists(draft) && os.exists(path))
	unchanged, task_err := os.read_entire_file(task, context.temp_allocator)
	testing.expect(t, task_err == nil && string(unchanged) == task_source)
	_ = invoke_cli(t, {"validate", project})
}

@(test)
board_recovery_validates_pending_board_before_publishing :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-resume-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	config := storage.child(root, ".kadai.yaml")
	vocabulary :: "statuses: {review: in_progress}\n"
	if !testing.expect(t, os.write_entire_file(config, vocabulary) == nil) do return
	created := invoke_cli(t, {"board", "create", "mvp.md", "MVP", "--column", "review", project})
	id := strings.trim_space(created.stdout)
	path := storage.child(root, "tasks/boards/mvp.md")
	original, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expect(t, read_err == nil) do return

	// Recreate the state after intent publication and before the staged
	// rename, using the recorded inode and receipt from the real commit.
	state := storage.child(root, "tasks/.kadai")
	journal := storage.child(storage.child(state, "recovery"), id)
	staged := storage.child(journal, "0-next")
	receipt := storage.child(journal, "committed")
	ptr, ptr_err := os.read_entire_file(receipt, context.temp_allocator)
	if !testing.expect(t, ptr_err == nil && os.rename(path, staged) == nil) do return
	if !testing.expect(t, os.remove(receipt) == nil && os.write_entire_file(storage.child(state, "pending"), ptr) == nil) do return
	if !testing.expect(t, os.write_entire_file(config, "statuses: {}\n") == nil) do return

	refused := invoke_cli(t, {"recover", "resume", project, "--yes"}, 1)
	testing.expect(t, strings.contains(refused.stderr, "invalid_board_column"), refused.stderr)
	testing.expect(t, !os.exists(path) && os.exists(staged))
	if !testing.expect(t, os.write_entire_file(config, vocabulary) == nil) do return
	_ = invoke_cli(t, {"recover", "resume", project, "--yes"})
	published, published_err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, published_err == nil && string(published) == string(original))
	testing.expect(t, !os.exists(storage.child(state, "pending")))
}

@(test)
board_mutations_refuse_an_occupied_or_ineligible_path :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-path-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	boards := storage.child(root, "tasks/boards")
	if !testing.expect(t, os.mkdir_all(boards) == nil) do return
	path := storage.child(boards, "other.md")
	source :: "---\nkadai: task\nid: T-001\ntitle: Task-shaped file\nstatus: todo\n---\n"
	if !testing.expect(t, os.write_entire_file(path, source) == nil) do return
	_ = invoke_cli(t, {"board", "create", "other.md", "MVP", project}, 1)
	_ = invoke_cli(t, {"board", "remove", "other.md", project, "--yes"}, 1)
	_ = invoke_cli(t, {"board", "create", "../escaped.md", "MVP", project}, 1)
	unchanged, file_err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, file_err == nil && string(unchanged) == source)
	testing.expect(t, !os.exists(storage.child(root, "tasks/escaped.md")))
	testing.expect(t, !os.exists(storage.child(root, "tasks/.kadai/recovery")))
}

@(test)
board_card_commands_use_the_task_id_and_change_only_the_selected_board :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-cards-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	boards := storage.child(root, "tasks/boards")
	if !testing.expect(t, os.mkdir_all(boards) == nil) do return
	head    :: "---\r\nkadai: board\r\ntitle: MVP\r\ncolumns: [todo]\r\ntasks: "
	tail    :: " # Keep\r\n---\r\n# Keep these notes"
	initial :: head + "[T-001, T-Gone]" + tail
	first   :: "---\nkadai: task\nid: T-001\ntitle: First\nstatus: todo\n---\n"
	second  :: "---\nkadai: task\nid: T-002\ntitle: Second\nstatus: canceled\n---\n# Keep\n"
	other   :: head + "[T-001]" + tail
	for f in ([]struct {
			path, source: string,
		}{{"tasks/first.md", first}, {"tasks/second.md", second}, {"tasks/boards/mvp.md", initial}, {"tasks/boards/another.md", other}}) {
		if !testing.expect(t, os.write_entire_file(storage.child(root, f.path), f.source) == nil) do return
	}

	_ = invoke_cli(
		t,
		{"board", "add-card", "mvp.md", "t-002", project, "--exclude", "second.md"},
		3,
	)
	_ = invoke_cli(t, {"board", "add-card", "mvp.md", "t-002", project})
	duplicate := invoke_cli(t, {"board", "add-card", "mvp.md", "t-002", project}, 1)
	testing.expect(t, strings.contains(duplicate.stderr, "duplicate_board_task"), duplicate.stderr)

	path := storage.child(boards, "mvp.md")
	appended, read_err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(
		t,
		read_err == nil && string(appended) == head + "[T-001, T-Gone, T-002]" + tail,
	)
	_ = invoke_cli(t, {"board", "remove-card", "mvp.md", "t-gone", project})
	removed := invoke_cli(t, {"board", "remove-card", "mvp.md", "t-001", project, "--json"})
	operation := parse_result(t, removed.stdout).(json.Object)["operation"].(string)
	edited, edit_err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, edit_err == nil && string(edited) == head + "[T-002]" + tail)

	_ = invoke_cli(t, {"recover", "rollback", operation, "--yes", project})
	for f in ([]struct {
			path, source: string,
		}{{"tasks/first.md", first}, {"tasks/second.md", second}, {"tasks/boards/another.md", other}, {"tasks/boards/mvp.md", head + "[T-001, T-002]" + tail}}) {
		contents, file_err := os.read_entire_file(
			storage.child(root, f.path),
			context.temp_allocator,
		)
		testing.expect(t, file_err == nil && string(contents) == f.source, f.path)
	}
}

@(test)
board_add_card_records_manually_created_ids_before_publishing :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-history-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	_ = invoke_cli(t, {"board", "create", "mvp.md", "MVP", project})
	manual := storage.child(root, "tasks/manual.md")
	source :: "---\nkadai: task\nid: 0001\ntitle: Original\nstatus: todo\n---\n"
	if !testing.expect(t, os.write_entire_file(manual, source) == nil) do return

	limited := invoke_cli(
		t,
		{"board", "add-card", "mvp.md", "0001", project, "--limit=markdown_candidates=1"},
		1,
	)
	testing.expect(t, strings.contains(limited.stderr, "markdown_candidates"), limited.stderr)
	_ = invoke_cli(
		t,
		{"board", "add-card", "mvp.md", "0001", project, "--limit=markdown_candidates=2"},
	)
	if !testing.expect(t, os.rename(manual, storage.child(root, "manual.md")) == nil) do return
	replacement := invoke_cli(t, {"add", "Replacement", project, "--json"})
	testing.expect_value(
		t,
		parse_result(t, replacement.stdout).(json.Object)["id"].(string),
		"0002",
	)
	shown := invoke_cli(t, {"board", "show", "mvp.md", project})
	testing.expect(t, strings.contains(shown.stdout, "0001 [missing]"), shown.stdout)
}

@(test)
board_show_projects_current_status_in_stored_order :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-order-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	boards := storage.child(root, "tasks/boards")
	if !testing.expect(t, os.mkdir_all(boards) == nil) do return
	board_path := storage.child(boards, "mvp.md")
	config    :: "statuses: {review: in_progress, qa: in_progress}\n"
	head      :: "\uFEFF---\r\nkadai: board\r\ntitle: MVP\r\ncolumns: [review, in_progress, done]\r\ntasks: "
	tail      :: ", T-Queue, T-Canceled, t-gone, T-Bad, T-Dup, T-Future] # keep\r\n---\r\n# Notes"
	source    :: head + "['t-a',  T-B, T-C" + tail
	reordered :: head + "[T-B,  T-C, 't-a'" + tail
	if !testing.expect(t, os.write_entire_file(storage.child(root, ".kadai.yaml"), config) == nil) do return
	if !testing.expect(t, os.write_entire_file(board_path, source) == nil) do return
	for row in ([]struct {
			file, id, status, extra: string,
		}{{"a", "T-A", "in_progress", "depends_on: [UnknownPrerequisite]\n"}, {"b", "T-B", "review", ""}, {"c", "T-C", "in_progress", ""}, {"queue", "T-Queue", "qa", ""}, {"canceled", "T-Canceled", "canceled", ""}, {"bad", "T-Bad", "unconfigured", ""}, {"dup-1", "T-Dup", "done", ""}, {"dup-2", "t-dup", "done", ""}, {"future", "T-Future", "todo", "schema_version: 2\n"}}) {
		task_path := storage.child(root, fmt.tprintf("tasks/%s.md", row.file))
		task_source := fmt.tprintf(
			"---\nkadai: task\nid: %s\ntitle: %s\nstatus: %s\n%s---\n",
			row.id,
			row.id,
			row.status,
			row.extra,
		)
		if !testing.expect(t, os.write_entire_file(task_path, task_source) == nil) do return
	}

	show := []string{"board", "show", "mvp.md", project, "--json"}
	board := parse_result(t, invoke_cli(t, show).stdout).(json.Object)
	groups := board["groups"].(json.Array)
	if !testing.expect_value(t, len(groups), 4) do return
	for expected, i in ([]struct {
			status: string,
			ids   : []string,
		}{{"review", {"T-B"}}, {"in_progress", {"T-A", "T-C"}}, {"done", {}}, {"", {"T-Queue", "T-Canceled"}}}) {
		group := groups[i].(json.Object)
		if expected.status == "" {
			_, null := group["status"].(json.Null)
			testing.expect(t, null)
		} else {
			testing.expect_value(t, group["status"].(string), expected.status)
		}
		cards := group["cards"].(json.Array)
		if !testing.expect_value(t, len(cards), len(expected.ids)) do continue
		for card, j in cards do testing.expect_value(t, card.(json.Object)["id"].(string), expected.ids[j])
	}
	unresolved := board["unresolved"].(json.Array)
	if !testing.expect_value(t, len(unresolved), 4) do return
	for expected, i in ([]struct {
			id, resolution: string,
		}{{"t-gone", "missing"}, {"T-Bad", "invalid"}, {"T-Dup", "ambiguous"}, {"T-Future", "unsupported"}}) {
		ref := unresolved[i].(json.Object)
		testing.expect_value(t, ref["id"].(string), expected.id)
		testing.expect_value(t, ref["resolution"].(string), expected.resolution)
	}
	shown := invoke_cli(t, {"board", "show", "mvp.md", project})
	testing.expect(t, strings.contains(shown.stdout, "\nSem coluna\n  T-Queue  [qa]"))
	incomplete := invoke_cli(
		t,
		{"board", "show", "mvp.md", "--limit=markdown_candidates=1", project, "--json"},
		1,
	)
	testing.expect(
		t,
		incomplete.stdout == "" && strings.contains(incomplete.stderr, "markdown_candidates"),
	)

	move := []string{"board", "reorder-card", "mvp.md", "T-A", "after", "t-c", project, "--json"}
	operation := parse_result(t, invoke_cli(t, move).stdout).(json.Object)["operation"].(string)
	noop := parse_result(t, invoke_cli(t, move).stdout).(json.Object)
	_, null := noop["operation"].(json.Null)
	testing.expect(t, null)
	manual :: "---\nkadai: task\nid: T-B\ntitle: T-B\nstatus: in_progress\n---\n"
	b_path := storage.child(root, "tasks/b.md")
	if !testing.expect(t, os.write_entire_file(b_path, manual) == nil) do return
	board = parse_result(t, invoke_cli(t, show).stdout).(json.Object)
	testing.expect_value(t, board["source"].(string), reordered)
	groups = board["groups"].(json.Array)
	cards := groups[1].(json.Object)["cards"].(json.Array)
	if !testing.expect_value(t, len(cards), 3) do return
	for id, i in ([3]string{"T-B", "T-C", "T-A"}) {
		testing.expect_value(t, cards[i].(json.Object)["id"].(string), id)
	}
	_ = invoke_cli(t, {"recover", "rollback", operation, project, "--yes"})
	restored, file_err := os.read_entire_file(board_path, context.temp_allocator)
	testing.expect(t, file_err == nil && string(restored) == source)
}

@(test)
board_move_card_uses_task_status_rules_and_keeps_board_order :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-move-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	boards := storage.child(root, "tasks/boards")
	if !testing.expect(t, os.mkdir_all(boards) == nil) do return
	config :: "statuses: {review: in_progress, shipped: done}\n"
	if !testing.expect(t, os.write_entire_file(storage.child(root, ".kadai.yaml"), config) == nil) do return
	mvp   :: "---\nkadai: board\ntitle: MVP\ncolumns: [review, shipped]\ntasks: [T-B, 't-a', T-C, T-Bad] # keep\n---\n# MVP notes\n"
	other :: "---\nkadai: board\ntitle: Other\ncolumns: [review]\ntasks: [T-C, T-A]\n---\n"
	if !testing.expect(t, os.write_entire_file(storage.child(boards, "mvp.md"), mvp) == nil) do return
	if !testing.expect(t, os.write_entire_file(storage.child(boards, "other.md"), other) == nil) do return
	head :: "---\r\nkadai: task\r\nid: T-A\r\ntitle: Shared task\r\nstatus: '"
	tail :: "' # keep\r\ndepends_on: [T-Prerequisite]\r\n---\r\n# Shared notes\r\n"
	task_path := storage.child(root, "tasks/a.md")
	if !testing.expect(t, os.write_entire_file(task_path, head + "canceled" + tail) == nil) do return
	for row in ([]struct {
			file, id, status: string,
		}{{"b", "T-B", "review"}, {"c", "T-C", "review"}, {"bad", "T-Bad", "unconfigured"}, {"dep", "T-Prerequisite", "todo"}}) {
		path := storage.child(root, fmt.tprintf("tasks/%s.md", row.file))
		source := fmt.tprintf(
			"---\nkadai: task\nid: %s\ntitle: %s\nstatus: %s\n---\n",
			row.id,
			row.id,
			row.status,
		)
		if !testing.expect(t, os.write_entire_file(path, source) == nil) do return
	}

	for rejected in ([]struct {
			id, status, diagnostic: string,
		}{{"T-A", "in_progress", "is not a board column"}, {"T-Prerequisite", "review", "is not a board member"}, {"T-Bad", "review", "requires repair"}}) {
		out := invoke_cli(
			t,
			{"board", "move-card", "mvp.md", rejected.id, rejected.status, project},
			1,
		)
		testing.expect(t, strings.contains(out.stderr, rejected.diagnostic), out.stderr)
	}
	cutoff := invoke_cli(
		t,
		{
			"board",
			"move-card",
			"mvp.md",
			"T-A",
			"review",
			project,
			"--limit=markdown_candidates=5",
		},
		1,
	)
	testing.expect(t, strings.contains(cutoff.stderr, "markdown_candidates"), cutoff.stderr)
	source, read_err := os.read_entire_file(task_path, context.temp_allocator)
	testing.expect(t, read_err == nil && string(source) == head + "canceled" + tail)

	move := []string {
		"board",
		"move-card",
		"mvp.md",
		"t-A",
		"review",
		project,
		"--limit=markdown_candidates=6",
		"--json",
	}
	receipt := parse_result(t, invoke_cli(t, move).stdout).(json.Object)
	testing.expect(t, receipt["operation"].(string) != "")
	source, read_err = os.read_entire_file(task_path, context.temp_allocator)
	testing.expect(t, read_err == nil && string(source) == head + "review" + tail)
	noop := parse_result(t, invoke_cli(t, move).stdout).(json.Object)
	_, null := noop["operation"].(json.Null)
	testing.expect(t, null)

	blocked := invoke_cli(t, {"board", "move-card", "mvp.md", "T-A", "shipped", project}, 1)
	testing.expect(
		t,
		strings.contains(blocked.stderr, "prerequisites are Blocked"),
		blocked.stderr,
	)
	source, read_err = os.read_entire_file(task_path, context.temp_allocator)
	testing.expect(t, read_err == nil && string(source) == head + "review" + tail)
	forced := invoke_cli(t, {"board", "move-card", "mvp.md", "T-A", "shipped", project, "--force"})
	source, read_err = os.read_entire_file(task_path, context.temp_allocator)
	testing.expect(t, read_err == nil && string(source) == head + "shipped" + tail)
	_ = invoke_cli(t, {"recover", "rollback", strings.trim_space(forced.stdout), project, "--yes"})
	source, read_err = os.read_entire_file(task_path, context.temp_allocator)
	testing.expect(t, read_err == nil && string(source) == head + "review" + tail)

	for expected in ([]struct {
			path, source: string,
			ids         : []string,
		}{{"mvp.md", mvp, {"T-B", "T-A", "T-C"}}, {"other.md", other, {"T-C", "T-A"}}}) {
		show := invoke_cli(t, {"board", "show", expected.path, project, "--json"})
		board := parse_result(t, show.stdout).(json.Object)
		testing.expect_value(t, board["source"].(string), expected.source)
		group := board["groups"].(json.Array)[0].(json.Object)
		testing.expect_value(t, group["status"].(string), "review")
		cards := group["cards"].(json.Array)
		if !testing.expect_value(t, len(cards), len(expected.ids)) do continue
		for card, i in cards do testing.expect_value(t, card.(json.Object)["id"].(string), expected.ids[i])
	}
}

@(test)
shared_board_cards_follow_manual_status_and_survive_removals :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-consistency-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	project := fmt.tprintf("--project=%s", root)
	boards := storage.child(root, "tasks/boards")
	if !testing.expect(t, os.mkdir_all(boards) == nil) do return
	mvp_path := storage.child(boards, "mvp.md")
	editor_path := storage.child(boards, "editor.md")
	shared_path := storage.child(root, "tasks/shared.md")
	anchor_path := storage.child(root, "tasks/anchor.md")
	mvp    :: "---\r\nkadai: board\r\ntitle: MVP\r\ncolumns: [todo, in_progress]\r\ntasks: [T-005, T-001]\r\n---\r\n# Release notes\r\n"
	editor :: "---\nkadai: board\ntitle: Editing team\ncolumns: [in_progress]\ntasks: [t-001, T-005]\n---\n# Editorial notes\n"
	head   :: "---\r\nkadai: task\r\nid: T-001\r\ntitle: Shared task\r\nstatus: "
	tail   :: " # keep\r\n---\r\n# Task notes\r\n"
	anchor :: "---\nkadai: task\nid: T-005\ntitle: Anchor task\nstatus: in_progress\n---\n"
	File   :: struct {
		path, source: string,
	}
	for file in ([]File{{mvp_path, mvp}, {editor_path, editor}, {shared_path, head + "todo" + tail}, {anchor_path, anchor}}) {
		if !testing.expect(t, os.write_entire_file(file.path, file.source) == nil, file.path) do return
	}

	Group            :: struct {
		status: string,
		ids   : []string,
	}
	check_projection :: proc(t: ^testing.T, project, selector: string, expected: []Group) {
		out := invoke_cli(t, {"board", "show", selector, project, "--json"})
		board := parse_result(t, out.stdout).(json.Object)
		testing.expect_value(t, len(board["unresolved"].(json.Array)), 0)
		groups := board["groups"].(json.Array)
		if !testing.expect_value(t, len(groups), len(expected)) do return
		for want, i in expected {
			group := groups[i].(json.Object)
			if want.status == "" {
				_, unplaced := group["status"].(json.Null)
				testing.expect(t, unplaced)
			} else {
				testing.expect_value(t, group["status"].(string), want.status)
			}
			cards := group["cards"].(json.Array)
			if !testing.expect_value(t, len(cards), len(want.ids)) do continue
			for card, j in cards do testing.expect_value(t, card.(json.Object)["id"].(string), want.ids[j])
		}
	}
	check_files      :: proc(t: ^testing.T, files: []File) {
		for file in files {
			contents, read_err := os.read_entire_file(file.path, context.temp_allocator)
			testing.expect(t, read_err == nil && string(contents) == file.source, file.path)
		}
	}

	check_projection(t, project, "mvp.md", {{"todo", {"T-001"}}, {"in_progress", {"T-005"}}})
	check_projection(t, project, "editor.md", {{"in_progress", {"T-005"}}, {"", {"T-001"}}})

	manual :: head + "in_progress" + tail
	if !testing.expect(t, os.write_entire_file(shared_path, manual) == nil) do return
	editor_after := []Group{{"in_progress", {"T-001", "T-005"}}}
	check_projection(t, project, "mvp.md", {{"todo", {}}, {"in_progress", {"T-005", "T-001"}}})
	check_projection(t, project, "editor.md", editor_after)
	check_files(t, {{mvp_path, mvp}, {editor_path, editor}})

	retained := []File{{shared_path, manual}, {anchor_path, anchor}, {editor_path, editor}}
	_ = invoke_cli(t, {"board", "remove-card", "mvp.md", "T-001", project})
	check_projection(t, project, "mvp.md", {{"todo", {}}, {"in_progress", {"T-005"}}})
	check_projection(t, project, "editor.md", editor_after)
	check_files(t, retained)

	_ = invoke_cli(t, {"board", "remove", "mvp.md", "--yes", project})
	testing.expect(t, !os.exists(mvp_path))
	check_projection(t, project, "editor.md", editor_after)
	check_files(t, retained)
}
