#+test
package project

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "kadai:document"
import "kadai:storage"

TEST_BOARD :: "---\nkadai: board\ntitle: MVP\ncolumns: [todo]\ntasks: []\n---\n"
TEST_TASK  :: "---\nkadai: task\nid: TASK\ntitle: Task\nstatus: todo\n---\n"

@(test)
boards_follow_the_effective_root_and_stay_out_of_task_discovery :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-boards-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	// Discover the board even though tasks.exclude matches its path.
	config       ::
		"tasks: {root: work, exclude: [planning/MVP.md]}\n" +
		"boards: {root: planning}\n" +
		"statuses: {review: in_progress}\n"
	custom_board ::
		"\uFEFF---\r\n'kadai': 'board'\r\nschema_version: null\r\ntitle: MVP\r\n" +
		"columns: [review, in_progress, todo]\r\ntasks: [0001, t-003]\r\n---\r\n# Notes\r\n"
	for fixture in ([]struct {
			path, source: string,
		}{{".kadai.yaml", config}, {"work/main.md", TEST_TASK}, {"work/outside.md", TEST_BOARD}, {"work/planning/MVP.md", custom_board}, {"work/planning/nested/Second.md", TEST_BOARD}, {"work/planning/nested/task.md", TEST_TASK}, {"work/planning/notes.txt", TEST_BOARD}, {"work/planning/broken.md", "---\nkadai: board\ncolumns: [\n---\n"}, {"work/planning/future.md", "---\nkadai: board\nschema_version: 2\n---\n"}, {"work/releases/MVP.md", TEST_BOARD}, {"work/releases/task.md", TEST_TASK}}) {
		path := storage.child(root, fixture.path)
		mkdir_err := os.mkdir_all(os.dir(path))
		if !testing.expect(t, mkdir_err == nil || mkdir_err == .Exist, os.error_string(mkdir_err)) do return
		if !testing.expect(t, os.write_entire_file(path, fixture.source) == nil, path) do return
	}

	cfg, issue := resolve(root)
	if !testing.expect_value(t, issue, "") do return
	boards := scan_boards(cfg)
	if !testing.expect(t, boards.complete, boards.problem) do return
	if !testing.expect_value(t, len(boards.candidates), 4) do return
	expected := []struct {
		path  : string,
		status: document.Decode_Status,
	} {
		{"MVP.md", .Decoded},
		{"broken.md", .YAML_Error},
		{"future.md", .Unsupported_Schema},
		{"nested/Second.md", .Decoded},
	}
	for c, i in boards.candidates {
		testing.expect_value(t, c.path, expected[i].path)
		testing.expect_value(t, c.status, expected[i].status)
	}
	board := boards.candidates[0].fields
	testing.expect_value(t, board.schema_version.digits, "1")
	testing.expect(t, slice.equal(board.columns, []string{"review", "in_progress", "todo"}))
	testing.expect(t, slice.equal(board.tasks, []string{"0001", "t-003"}))
	broken := boards.candidates[1]
	if testing.expect_value(t, len(broken.diagnostics), 1) {
		testing.expect_value(t, broken.diagnostics[0].path, broken.path)
	}
	tasks := scan(cfg)
	if !testing.expect(t, tasks.complete, tasks.problem) do return
	if !testing.expect_value(t, len(tasks.candidates), 2) do return
	testing.expect_value(t, tasks.candidates[0].path, "main.md")
	testing.expect_value(t, tasks.candidates[1].path, "releases/task.md")

	cfg, issue = resolve(root, {boards_root = "releases"})
	if !testing.expect_value(t, issue, "") do return
	boards = scan_boards(cfg)
	if !testing.expect(t, boards.complete, boards.problem) do return
	if !testing.expect_value(t, len(boards.candidates), 1) do return
	testing.expect_value(t, boards.candidates[0].path, "MVP.md")
	testing.expect_value(t, len(boards.candidates[0].fields.tasks), 0)
	tasks = scan(cfg)
	if !testing.expect(t, tasks.complete, tasks.problem) do return
	if !testing.expect_value(t, len(tasks.candidates), 2) do return
	testing.expect_value(t, tasks.candidates[0].path, "main.md")
	testing.expect_value(t, tasks.candidates[1].path, "planning/nested/task.md")
}

@(test)
board_discovery_respects_boundaries_above_and_below_its_root :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-boundaries-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	boards := storage.child(root, "tasks/boards")
	for fixture in ([]struct {
			dir, marker: string,
		}{{".kadai", ""}, {"maintenance/.git", ""}, {"project", ".kadai.yaml"}, {"repository", ".git"}}) {
		parent := storage.child(boards, fixture.dir)
		child := storage.child(parent, "child")
		if !testing.expect(t, os.mkdir_all(child) == nil, child) do return
		if !testing.expect(t, os.write_entire_file(storage.child(child, "hidden.md"), TEST_BOARD) == nil) do return
		if fixture.marker != "" {
			if !testing.expect(t, os.write_entire_file(storage.child(parent, fixture.marker), "") == nil) do return
		}
		cfg, issue := resolve(root, {boards_root = storage.slash(child)})
		if !testing.expect_value(t, issue, "") do return
		inv := scan_boards(cfg)
		testing.expect(t, inv.complete, inv.problem)
		testing.expect_value(t, len(inv.candidates), 0)
		_, path_issue := board_path(cfg, "hidden.md")
		testing.expect(t, path_issue != "")
	}

	real := storage.child(boards, "real")
	if !testing.expect(t, os.mkdir(real) == nil) do return
	board := storage.child(real, "Visible.md")
	if !testing.expect(t, os.write_entire_file(board, TEST_BOARD) == nil) do return
	for link in ([]struct {
			name, target: string,
			directory   : bool,
		}{{"alias.md", board, false}, {"alias", real, true}}) {
		path := storage.child(boards, link.name)
		when ODIN_OS == .Windows {
			if !create_windows_test_symlink(t, path, link.target, link.directory) do return
		} else {
			if link_err := os.symlink(link.target, path); !testing.expect(t, link_err == nil, os.error_string(link_err)) do return
		}
	}
	cfg, issue := resolve(root)
	if !testing.expect_value(t, issue, "") do return
	inv := scan_boards(cfg)
	if !testing.expect(t, inv.complete, inv.problem) do return
	if !testing.expect_value(t, len(inv.candidates), 1) do return
	testing.expect_value(t, inv.candidates[0].path, "real/Visible.md")
	for selector in ([]string{"alias.md", "alias/Visible.md"}) {
		_, path_issue := board_path(cfg, selector)
		testing.expect(t, path_issue != "", selector)
	}

	// An explicitly selected root still follows the existing root-resolution
	// contract even though links encountered below that root are skipped.
	cfg, issue = resolve(root, {boards_root = "boards/alias"})
	if !testing.expect_value(t, issue, "") do return
	inv = scan_boards(cfg)
	if !testing.expect(t, inv.complete, inv.problem) do return
	if !testing.expect_value(t, len(inv.candidates), 1) do return
	testing.expect_value(t, inv.candidates[0].path, "Visible.md")
}

@(test)
boards_share_scan_budgets_with_tasks :: proc(t: ^testing.T) {
	root, err := os.mkdir_temp("", "kadai-board-limits-", context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	defer os.remove_all(root)
	cfg, issue := resolve(root)
	if !testing.expect_value(t, issue, "") do return
	inv := scan_boards(cfg)
	testing.expect(t, inv.complete, inv.problem)
	testing.expect_value(t, len(inv.candidates), 0)

	if !testing.expect(t, os.mkdir(cfg.tasks) == nil) do return
	if !testing.expect(t, os.write_entire_file(cfg.boards, "a file, not a directory") == nil) do return
	inv = scan_boards(cfg)
	testing.expect(
		t,
		!inv.complete && strings.contains(inv.problem, "expected a directory"),
		inv.problem,
	)
	if !testing.expect(t, os.remove(cfg.boards) == nil && os.mkdir(cfg.boards) == nil) do return
	if !testing.expect(t, os.write_entire_file(storage.child(cfg.boards, "MVP.md"), TEST_BOARD) == nil) do return
	if !testing.expect(t, os.write_entire_file(storage.child(cfg.tasks, "task.md"), TEST_TASK) == nil) do return

	tasks := scan(cfg)
	if !testing.expect(t, tasks.complete, tasks.problem) do return
	inv = scan_boards(cfg, prior_usage = tasks.usage)
	if !testing.expect(t, inv.complete, inv.problem) do return
	limits := DEFAULT_SCAN_LIMITS
	limits.entries, limits.candidates = inv.entries, inv.markdown
	limits.total_bytes, limits.total_nodes = inv.bytes, inv.nodes
	inv = scan_boards(cfg, limits, prior_usage = tasks.usage)
	testing.expect(t, inv.complete, inv.problem)
	limits.total_nodes -= 1
	inv = scan_boards(cfg, limits, prior_usage = tasks.usage)
	testing.expect(
		t,
		!inv.complete && strings.contains(inv.problem, "scan_yaml_nodes"),
		inv.problem,
	)
}
