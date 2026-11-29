package app

import "core:fmt"
import "core:os"
import "kadai:identity"
import "kadai:project"
import "kadai:storage"

// The planner runs under writer coordination. Task writers get an index and
// ID history. Board writers can read the task inventory when resolving IDs.
Plan_Changes :: proc(view: ^Collection, data: rawptr) -> ([]storage.Change, string)

@(private)
journal_limits :: proc(l: project.Scan_Limits) -> storage.Journal_Limits {
	return {
		l.source_bytes,
		l.yaml.bytes,
		l.yaml.nodes,
		l.yaml.depth,
		l.entries,
		l.total_bytes,
		l.total_nodes,
	}
}

mutate_collection :: proc(
	cwd: string,
	options: Project_Options,
	plan: Plan_Changes,
	data: rawptr = nil,
	limits := project.DEFAULT_SCAN_LIMITS,
	boards_only := false,
	prepare_scan: proc(view: ^Collection, data: rawptr) -> (project.Scan_Usage, string) = nil,
) -> (
	operation, issue: string,
) {
	if plan == nil || !project.valid_scan_limits(limits) do return "", "invalid writer options"
	w, e := storage.begin_writer()
	if e != nil do return "", fmt.tprintf("writer lock: %s", os.error_string(e))
	defer storage.end_writer(&w)
	view: Collection
	view.limits, view.report = limits, options.report
	view.glob_budget.limit = limits.exclude_match_steps
	view.config, issue = project.resolve(cwd, options, limits.yaml)
	if issue != "" do return
	root := view.config.tasks
	if issue = storage.check_pending(&w, root, limits.entries); issue != "" do return
	if e = storage.lock_collection(&w, root); e != nil do return "", os.error_string(e)
	if !boards_only {
		// Include documents read during preparation in the task scan's budget.
		usage: project.Scan_Usage
		if prepare_scan != nil {
			usage, issue = prepare_scan(&view, data)
			if issue != "" do return
		}
		view.index = project.build_index(
			project.scan(view.config, limits, &view.glob_budget, prior_usage = usage),
		)
		if !view.index.complete do return "", view.index.problem
		view.history, issue = identity.load(
			root,
			limits.yaml.bytes,
			limits.entries,
			limits.total_bytes,
		)
		if issue != "" do return
		for key in view.index.by_id {
			if issue = identity.observe(&view.history, key); issue != "" do return
		}
	}
	changes: []storage.Change
	changes, issue = plan(&view, data)
	if issue != "" || len(changes) == 0 do return
	if issue = validate_paths(&view, view.config, changes); issue != "" do return
	// A newly created directory can make a previously absent board root
	// resolve to this spelling on a case- or normalization-insensitive volume.
	started := project.write_progress(options)
	created_parent := false
	for c in changes {
		if c.kind == .Replace || c.kind == .Delete do continue
		path := c.path if c.kind == .Create else c.destination
		parent := storage.slash(os.dir(storage.child(root, path)))
		_, stat_err := os.lstat(parent, context.temp_allocator)
		if stat_err == os.General_Error.Not_Exist {
			dir, open_err := storage.open_dir(parent, create = true, created = started)
			if open_err != nil do return "", os.error_string(open_err)
			storage.close_dir(&dir)
			created_parent = true
		} else if stat_err != nil {return "", os.error_string(stat_err)}
	}
	if created_parent {
		cfg, problem := project.resolve(cwd, options, limits.yaml)
		if problem != "" do return "", problem
		if cfg.tasks != root do return "", "collection changed during destination preparation"
		if issue = validate_paths(&view, cfg, changes); issue != "" do return
	}
	record_ids :: proc(data: rawptr) -> string {return identity.persist((^identity.History)(data))}
	preparation_failed: ^bool
	if options.report != nil do preparation_failed = &options.report.preparation_failed
	return storage.commit(
		&w,
		changes,
		journal_limits(limits),
		nil if boards_only else record_ids,
		&view.history,
		started,
		preparation_failed,
	)
}

Recovery_Mode :: storage.Recovery_Mode

recover_collection :: proc(
	cwd: string,
	options: Project_Options,
	mode: Recovery_Mode,
	operation := "",
	limits := project.DEFAULT_SCAN_LIMITS,
) -> (
	id, issue: string,
) {
	if !project.valid_scan_limits(limits) do return "", "invalid recovery limits"
	w, e := storage.begin_writer()
	if e != nil do return "", os.error_string(e)
	defer storage.end_writer(&w)
	cfg, problem := project.resolve(cwd, options, limits.yaml)
	if problem != "" do return "", problem
	if e = storage.lock_collection(&w, cfg.tasks); e != nil do return "", os.error_string(e)
	view := Collection {
		config = cfg,
		limits = limits,
		report = options.report,
		glob_budget = {limit = limits.exclude_match_steps},
	}
	return storage.recover(
		&w,
		mode,
		operation,
		journal_limits(limits),
		check_recovery_membership,
		&view,
		project.write_progress(options),
	)
}

@(private)
validate_paths :: proc(
	view: ^Collection,
	cfg: project.Config,
	changes: []storage.Change,
) -> string {
	for c in changes {
		if c.board {
			use := project.Board_Path_Use.Create if c.kind == .Create else .Read
			if issue := project.board_journal_path(cfg, c.path, use); issue != "" do return issue
			continue
		}
		directory := c.kind == .Move_Directory
		if _, issue := project.task_path(cfg, c.path, c.kind == .Create, directory, &view.glob_budget); issue != "" do return issue
		if c.kind == .Move || directory {
			if _, issue := project.task_path(cfg, c.destination, true, directory, &view.glob_budget); issue != "" do return issue
		}
		if directory {
			if issue := project.tree_destination(cfg, c.path, c.destination, c.members, &view.glob_budget); issue != "" do return issue
		}
	}
	return ""
}
