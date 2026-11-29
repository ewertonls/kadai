package project

import "core:slice"
import "kadai:document"
import "kadai:yaml"

Board_Candidate :: struct {
	path          : string, // Relative to the effective board root, including .md.
	status        : document.Decode_Status,
	fields        : document.Board_Fields,
	diagnostics   : []yaml.Diagnostic,
	task_locations: []yaml.Location, // In fields.tasks order.
}

Board_Inventory :: struct {
	candidates : [dynamic]Board_Candidate,
	complete   : bool,
	problem    : string,
	using usage: Scan_Usage,
}

// Candidates and diagnostics live in the invocation's temporary allocator.
// An incomplete inventory may contain observed candidates for diagnostics.
scan_boards :: proc(
	cfg: Config,
	limits := DEFAULT_SCAN_LIMITS,
	prior_usage := Scan_Usage{},
) -> (
	inv: Board_Inventory,
) {
	inv.candidates = make([dynamic]Board_Candidate, context.temp_allocator)
	inv.usage = prior_usage
	inv.problem = scan_budget_problem(limits, inv.usage)
	if inv.problem != "" do return

	dir, issue := board_directory(cfg, cfg.boards)
	inv.problem = issue
	if issue == "" && dir.exists && !dir.excluded {
		inv.problem = walk(cfg, &inv, "", dir.info, limits, nil, false)
	}
	inv.complete = inv.problem == ""
	slice.sort_by(inv.candidates[:], proc(a, b: Board_Candidate) -> bool {return a.path < b.path})
	return
}
