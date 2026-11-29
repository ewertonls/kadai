package project

import "core:fmt"
import "core:os"
import "core:strings"
import "kadai:storage"

Board_Path_Use :: enum {
	Read,
	Create,
	Recover,
}

// Validate a selector beneath the effective board root, or a collection-relative
// journal path that must still name a slot in that root.
board_path :: proc(
	cfg: Config,
	selector: string,
	use := Board_Path_Use.Read,
) -> (
	path, issue: string,
) {
	if !strings.has_suffix(selector, ".md") || os.is_absolute_path(selector) {
		return "", "expected a board-root-relative .md path"
	}
	parts := selector
	for name in strings.split_iterator(&parts, "/") {
		if !storage.component(name) do return "", "unsafe board path component"
	}

	path = storage.child(cfg.boards, selector)
	parent := storage.slash(os.dir(path))
	dir, dir_issue := board_directory(cfg, parent, use == .Create)
	if dir_issue != "" do return "", dir_issue
	if dir.excluded do return "", fmt.tprintf("board path crosses a discovery boundary: %s", selector)
	if !dir.exists && use != .Create do return "", fmt.tprintf("board not found: %s", selector)
	if !storage.within(cfg.boards, dir.path) do return "", fmt.tprintf("board directory changed: %s", selector)
	path = storage.child(dir.path, os.base(path))
	info, err := os.lstat(path, context.temp_allocator)
	if err != nil && err != .Not_Exist {
		return "", fmt.tprintf("%s: %s", selector, os.error_string(err))
	}
	switch use {
	case .Create:
		if err == nil do return "", fmt.tprintf("occupied board destination: %s", selector)
	case .Read:
		if err != nil do return "", fmt.tprintf("board not found: %s", selector)
		if info.type != .Regular do return "", fmt.tprintf("expected a regular board file: %s", selector)
	case .Recover:
		if err == nil && info.type != .Regular do return "", fmt.tprintf("expected a regular board file: %s", selector)
	}
	return
}

board_journal_path :: proc(cfg: Config, relative: string, use: Board_Path_Use) -> string {
	path := storage.child(cfg.tasks, relative)
	prefix := storage.child(cfg.boards, "")
	if !strings.has_prefix(path, prefix) {
		return fmt.tprintf("recorded board path is outside the effective board root: %s", relative)
	}
	checked, issue := board_path(cfg, path[len(prefix):], use)
	if issue != "" do return issue
	if checked != path do return fmt.tprintf("board path changed: %s", relative)
	return ""
}

@(private)
Board_Directory :: struct {
	path            : string,
	info            : os.File_Info,
	exists, excluded: bool,
}

// Check from the collection root, even when the board root starts deeper.
@(private)
board_directory :: proc(
	cfg: Config,
	directory: string,
	creating := false,
) -> (
	dir: Board_Directory,
	issue: string,
) {
	prefix := storage.child(cfg.tasks, "")
	if cfg.tasks == "" ||
	   !strings.has_prefix(cfg.boards, prefix) ||
	   len(cfg.boards) == len(prefix) ||
	   !storage.within(cfg.boards, directory) {
		return {}, "expected a board root beneath the effective task root"
	}
	relative := directory[len(prefix):]
	dir.path = cfg.tasks
	missing := false
	for {
		info, err := os.lstat(dir.path, context.temp_allocator)
		dir.exists, dir.info = err == nil, info
		if err != nil && err != .Not_Exist {
			return dir, fmt.tprintf("cannot scan %s: %s", dir.path, os.error_string(err))
		}
		if dir.exists {
			if missing do return dir, fmt.tprintf("board directory changed: %s", dir.path)
			if info.type != .Directory do return dir, fmt.tprintf("expected a directory: %s", dir.path)
			if creating && dir.path != cfg.tasks {
				d, open_err := storage.open_dir(dir.path)
				if open_err != nil do return dir, fmt.tprintf("%s: %s", dir.path, os.error_string(open_err))
				physical, spelling_err := storage.opened_path(d.file)
				storage.close_dir(&d)
				if spelling_err != nil do return dir, fmt.tprintf("%s: %s", dir.path, os.error_string(spelling_err))
				dir.path = physical
			}
			dir.excluded, err = boundary(cfg, dir.path)
			if err != nil do return dir, fmt.tprintf("checking %s: %s", dir.path, os.error_string(err))
			if dir.excluded do return
		} else {
			if !creating do return
			missing = true
			name := os.base(dir.path)
			for reserved in ([]string{".git", ".kadai", ".kadai.yaml"}) {
				if strings.equal_fold(name, reserved) do return dir, fmt.tprintf("reserved directory: %s", dir.path)
			}
		}
		if relative == "" do return
		name, ok := strings.split_iterator(&relative, "/")
		if !ok || !storage.component(name) do return dir, fmt.tprintf("unsafe board directory: %s", directory)
		dir.path = storage.child(dir.path, name)
		if reserved_directory(dir.path) {
			dir.excluded = true
			return
		}
	}
}
