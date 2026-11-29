package project

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "kadai:document"
import "kadai:storage"
import "kadai:yaml"

Scan_Limits         :: struct {
	yaml                                         : yaml.Limits,
	source_bytes, entries, candidates            : int,
	total_bytes, total_nodes, exclude_match_steps: i64,
}
DEFAULT_SCAN_LIMITS :: Scan_Limits {
	yaml.DEFAULT_LIMITS,
	16 << 20,
	250_000,
	50_000,
	256 << 20,
	1_000_000,
	100_000_000,
}
MAX_SCAN_LIMITS     :: Scan_Limits {
	yaml.MAX_LIMITS,
	256 << 20,
	2_000_000,
	500_000,
	2 << 30,
	10_000_000,
	1_000_000_000,
}

valid_scan_limits :: proc(l: Scan_Limits) -> bool {
	m := MAX_SCAN_LIMITS
	return(
		yaml.valid_limits(l.yaml) &&
		0 < l.source_bytes &&
		l.source_bytes <= m.source_bytes &&
		0 < l.entries &&
		l.entries <= m.entries &&
		0 < l.candidates &&
		l.candidates <= m.candidates &&
		0 < l.total_bytes &&
		l.total_bytes <= m.total_bytes &&
		0 < l.total_nodes &&
		l.total_nodes <= m.total_nodes &&
		0 < l.exclude_match_steps &&
		l.exclude_match_steps <= m.exclude_match_steps \
	)
}

Candidate :: struct {
	path       : string, // Relative to the physical collection.
	status     : document.Decode_Status,
	fields     : document.Task_Fields,
	diagnostics: []yaml.Diagnostic,
	info       : os.File_Info,
	version    : string,
	body_start : int, // Markdown body offset in this version of the file.
	id_location: yaml.Location,
	references : []document.Task_Reference,
}

// Pass the first inventory's usage to the next scan when reading both kinds
// of documents in one invocation.
Scan_Usage :: struct {
	entries, markdown: int,
	bytes, nodes     : i64,
}

Inventory :: struct {
	candidates : [dynamic]Candidate,
	complete   : bool,
	problem    : string,
	using usage: Scan_Usage,
}

@(private)
scan_budget_problem :: proc(limits: Scan_Limits, usage: Scan_Usage) -> string {
	if !valid_scan_limits(limits) do return "invalid scan limits"
	if usage.entries > limits.entries do return "filesystem_entries limit exceeded"
	if usage.markdown > limits.candidates do return "markdown_candidates limit exceeded"
	if usage.bytes > limits.total_bytes do return "scan_yaml_bytes limit exceeded"
	if usage.nodes > limits.total_nodes do return "scan_yaml_nodes limit exceeded"
	return ""
}

@(private)
reserved_directory :: proc(path: string) -> bool {
	name := os.base(path)
	for reserved in ([]string{".git", ".kadai"}) {
		if name == reserved do return true
		if strings.equal_fold(name, reserved) {
			other, err := storage.physical(
				storage.child(storage.slash(os.dir(path)), reserved),
				.Directory,
			)
			actual, actual_err := storage.physical(path, .Directory)
			if err == nil && actual_err == nil && other == actual do return true
		}
	}
	return false
}

@(private)
excluded :: proc(
	cfg: Config,
	relative: string,
	dir: bool,
	budget: ^Glob_Budget,
) -> (
	excluded: bool,
	issue: string,
) {
	if dir {
		path := storage.child(cfg.tasks, relative)
		if storage.within(cfg.boards, path) || reserved_directory(path) do return true, ""
	}
	for p in cfg.exclude {
		matched, ok := matches(p, relative, dir, budget)
		if !ok do return false, glob_limit_issue(budget)
		if matched do return true, ""
	}
	return false, ""
}

@(private)
boundary :: proc(cfg: Config, path: string) -> (found: bool, err: os.Error) {
	if path == cfg.project do return
	for marker in ([]string{".git", ".kadai.yaml"}) {
		_, e := os.lstat(storage.child(path, marker), context.temp_allocator)
		if e == nil do return true, nil
		if e != os.General_Error.Not_Exist do return false, e
	}
	return
}

@(private)
same_identity :: proc(a, b: os.File_Info) -> bool {
	return a.type == b.type && a.inode != 0 && a.inode == b.inode && a.device == b.device
}

@(private)
read_candidate :: proc(
	cfg: Config,
	inv: ^$Inventory_Type,
	info: os.File_Info,
	directory, relative: string,
	limits: Scan_Limits,
	validate_logs: bool,
) -> string {
	inv.markdown += 1
	if inv.markdown > limits.candidates do return "markdown_candidates limit exceeded"
	f, err := storage.read_file(storage.child(directory, info.name))
	if err != nil do return os.error_string(err)
	defer os.close(f)
	now, stat_err := storage.file_info(f)
	if stat_err != nil || !same_identity(info, now) do return "candidate identity changed"
	prefix: [10]byte
	n, read_err := os.read(f, prefix[:])
	if read_err != nil && read_err != .EOF do return os.error_string(read_err)
	if n != int(min(now.size, i64(len(prefix)))) do return "candidate size changed"
	if !document.potential_header(string(prefix[:n])) do return ""
	if now.size > i64(limits.source_bytes) do return "task_source_bytes limit exceeded"
	if _, seek_err := os.seek(f, 0, .Start); seek_err != nil do return os.error_string(seek_err)
	source_allocator := context.allocator
	source, e := storage.read_bounded(f, limits.source_bytes, source_allocator)
	if e != nil do return os.error_string(e)
	defer delete(source, source_allocator)
	after, after_err := storage.file_info(f)
	if after_err != nil ||
	   after.size != now.size ||
	   after.modification_time != now.modification_time {
		return "candidate changed during read"
	}

	// The parser copies scalar values. The inventory retains fields and
	// diagnostics in command scratch storage, never complete Markdown bodies.
	parse_limits := limits.yaml
	bytes_left := limits.total_bytes - inv.bytes
	nodes_left := limits.total_nodes - inv.nodes
	parse_limits.bytes = max(1, int(min(bytes_left, i64(parse_limits.bytes))))
	parse_limits.nodes = max(1, int(min(nodes_left, i64(parse_limits.nodes))))
	context.allocator = context.temp_allocator
	when Inventory_Type == Board_Inventory {
		doc := document.decode_board(
			string(source),
			cfg.vocabulary,
			limits.source_bytes,
			parse_limits,
			relative,
		)
	} else {
		doc := document.decode_task(
			string(source),
			cfg.vocabulary,
			limits.source_bytes,
			parse_limits,
			relative,
		)
	}
	recognized, header_bytes, issue := document.recognize_candidate(&doc, parse_limits)
	inv.bytes += i64(header_bytes)
	inv.nodes += i64(doc.probe.nodes)
	if inv.bytes > limits.total_bytes || doc.boundary_status == .YAML_Document_Too_Large && bytes_left < i64(limits.yaml.bytes) do return "scan_yaml_bytes limit exceeded"
	if inv.nodes > limits.total_nodes do return "scan_yaml_nodes limit exceeded"
	if issue != "" || !recognized do return issue

	when Inventory_Type == Board_Inventory {
		locations, location_err := document.board_task_locations(&doc)
		if location_err != nil do return "cannot allocate board task locations"
		candidate := Board_Candidate {
			path           = relative,
			status         = doc.status,
			fields         = doc.fields,
			diagnostics    = doc.diagnostics[:],
			task_locations = locations,
		}
		if _, add_err := append(&inv.candidates, candidate); add_err != nil do return "candidate allocation failed"
		return ""
	} else {
		return record_task(inv, &doc, now, source, validate_logs)
	}
}

@(private)
record_task :: proc(
	inv: ^Inventory,
	doc: ^document.Task_Document,
	info: os.File_Info,
	source: []byte,
	validate_logs: bool,
) -> string {
	if validate_logs && doc.fields.schema_version.digits == "1" {
		_, log_err := document.parse_log(doc.source, doc.parts.body, doc.path, collect = false)
		switch problem in log_err {
		case yaml.Diagnostic:
			if _, err := append(&doc.diagnostics, problem); err != nil do return "cannot allocate log diagnostic"
		case runtime.Allocator_Error:
			return "cannot validate task log"
		}
	}
	id_loc, refs, loc_err := document.reference_locations(doc)
	if loc_err != nil do return "cannot allocate reference locations"
	candidate := Candidate {
		path        = doc.path,
		status      = doc.status,
		fields      = doc.fields,
		diagnostics = doc.diagnostics[:],
		info        = info,
		version     = storage.file_version(info, source),
		body_start  = doc.parts.body.start,
		id_location = id_loc,
		references  = refs[:],
	}
	if _, add_err := append(&inv.candidates, candidate); add_err != nil {
		return "candidate allocation failed"
	}
	return ""
}

@(private)
walk :: proc(
	cfg: Config,
	inv: ^$Inventory_Type,
	relative: string,
	expected: os.File_Info,
	limits: Scan_Limits,
	budget: ^Glob_Budget,
	validate_logs: bool,
) -> string {
	root := cfg.boards if Inventory_Type == Board_Inventory else cfg.tasks
	path := root if relative == "" else storage.child(root, relative)
	dir, err := storage.open_dir(path)
	if err != nil do return fmt.tprintf("%s: %s", path, os.error_string(err))
	defer storage.close_dir(&dir)
	f := dir.file
	actual, stat_err := storage.file_info(f)
	if stat_err != nil ||
	   actual.type != .Directory ||
	   actual.inode == 0 ||
	   (relative != "" || expected.inode != 0) && !same_identity(expected, actual) {
		return fmt.tprintf("%s: directory changed", path)
	}
	skip, boundary_err := boundary(cfg, path)
	if boundary_err != nil do return fmt.tprintf("%s: %s", path, os.error_string(boundary_err))
	if skip do return ""
	entries := make([dynamic]os.File_Info, context.temp_allocator)
	it := os.read_directory_iterator_create(f)
	defer os.read_directory_iterator_destroy(&it)
	for fi in os.read_directory_iterator(&it) {
		if _, e := os.read_directory_iterator_error(&it); e != nil do break
		inv.entries += 1
		if inv.entries > limits.entries do return fmt.tprintf("%s: filesystem_entries limit exceeded", path)
		entry, copy_err := os.file_info_clone(fi, context.temp_allocator)
		if copy_err != nil do return "directory allocation failed"
		if _, append_err := append(&entries, entry); append_err != nil do return "directory allocation failed"
	}
	if bad, e := os.read_directory_iterator_error(&it); e != nil do return fmt.tprintf("%s: %s", bad, os.error_string(e))
	slice.sort_by(entries[:], proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	for fi in entries {
		rel := fi.name if relative == "" else storage.child(relative, fi.name)
		if fi.type == .Symlink do continue
		when Inventory_Type == Board_Inventory {
			if fi.type == .Directory && reserved_directory(storage.child(path, fi.name)) do continue
		} else {
			skip_entry, exclusion_issue := excluded(cfg, rel, fi.type == .Directory, budget)
			if exclusion_issue != "" do return fmt.tprintf("%s: %s", rel, exclusion_issue)
			if skip_entry do continue
		}
		if fi.type == .Directory {
			if issue := walk(cfg, inv, rel, fi, limits, budget, validate_logs); issue != "" do return issue
		} else if strings.has_suffix(rel, ".md") && fi.type == .Regular {
			if issue := read_candidate(cfg, inv, fi, path, rel, limits, validate_logs); issue != "" do return fmt.tprintf("%s: %s", rel, issue)
		}
	}
	return ""
}

scan :: proc(
	cfg: Config,
	limits := DEFAULT_SCAN_LIMITS,
	shared_budget: ^Glob_Budget = nil,
	validate_logs := false,
	prior_usage := Scan_Usage{},
) -> (
	inv: Inventory,
) {
	inv.candidates = make([dynamic]Candidate, context.temp_allocator)
	inv.usage = prior_usage
	inv.problem = scan_budget_problem(limits, inv.usage)
	if inv.problem != "" do return
	local_budget := Glob_Budget {
		limit = limits.exclude_match_steps,
	}
	budget := shared_budget if shared_budget != nil else &local_budget
	info, err := os.lstat(cfg.tasks, context.temp_allocator)
	if err == os.General_Error.Not_Exist {inv.complete = true; return}
	if err != nil || info.type != .Directory {
		inv.problem = fmt.tprintf("cannot scan %s: %s", cfg.tasks, os.error_string(err))
		return
	}
	inv.problem = walk(cfg, &inv, "", info, limits, budget, validate_logs)
	inv.complete = inv.problem == ""
	slice.sort_by(inv.candidates[:], proc(a, b: Candidate) -> bool {return a.path < b.path})
	return
}
