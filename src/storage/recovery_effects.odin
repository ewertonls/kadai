package storage

import "core:os"

// Project the remaining content and membership changes before arming recovery.
// The application can validate ID uniqueness and inbound references against
// the current inventory without storage interpreting task Markdown.
Recovery_Effect :: struct {
	path           : string,
	remove, board  : bool,
	already_applied: bool, // Board replay can have only a path left to check.
	source         : string,
}
Recovery_Check  :: proc(effects: []Recovery_Effect, data: rawptr) -> string

@(private)
check_recovery_effects :: proc(
	root: string,
	images: ^Directory,
	steps: []Step,
	mode: Recovery_Mode,
	check: Recovery_Check,
	data: rawptr,
	l: Journal_Limits,
	budget: ^i64,
	version: Journal_Version,
) -> string {
	if check == nil {
		for s in steps {
			if s.board do return "board eligibility check required for recovery"
		}
		return ""
	}
	content_changes := false
	for s in steps {
		if s.kind == .Create || s.kind == .Delete || s.kind == .Replace do content_changes = true
	}
	if !content_changes do return ""
	effects := make([dynamic]Recovery_Effect, context.temp_allocator)
	for s, i in steps {
		if s.kind == .Move || s.kind == .Move_Directory do return "cannot verify a mixed move and membership recovery"
		from, to, image := s.before, s.after, image_name(i, "next")
		if mode == .Rollback {from, to, image = s.after, s.restored, image_name(i, "restore")}
		path := child(root, s.path)
		dir, err := open_dir(slash(os.dir(path)))
		if err != nil do return os.error_string(err)
		defer close_dir(&dir)
		current, e := entry_state(&dir, os.base(path), l.source, version = version)
		if e != nil do return os.error_string(e)
		applied := current == to || mode == .Rollback && current == s.before
		if applied && !s.board do continue
		if !applied && current != from do return "source changed during recovery preflight"
		effect := Recovery_Effect {
			path            = s.path,
			board           = s.board,
			remove          = to == "-",
			already_applied = applied,
		}
		stamp := "-"
		if s.board && current != "-" && (applied || effect.remove) {
			effect.source, err = control(&dir, os.base(path), l.source, budget)
			stamp = current
		} else if !applied && !effect.remove {
			effect.source, err = control(images, image, l.source, budget)
			stamp = to
		}
		if err != nil do return os.error_string(err)
		if s.board && stamp != "-" {
			signature := payload_signature(stamp)
			if len(signature) < 64 || signature[:64] != digest(transmute([]byte)effect.source) {
				return "board bytes changed during recovery preflight"
			}
		}
		if _, add_err := append(&effects, effect); add_err != nil do return "cannot allocate recovery plan"
	}
	if len(effects) == 0 do return ""
	return check(effects[:], data)
}
