package storage

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"

// Internal state has independent counters but inherits the invocation limits.
Journal_Limits         :: struct {
	source, record, nodes, depth, entries: int,
	total_bytes, total_nodes             : i64,
}
DEFAULT_JOURNAL_LIMITS :: Journal_Limits {
	16 << 20,
	256 << 10,
	10_000,
	32,
	250_000,
	256 << 20,
	1_000_000,
}

Journal_Version         :: enum {
	V1,
	V2,
	V3,
}
CURRENT_JOURNAL_VERSION :: Journal_Version.V3 when ODIN_OS == .Darwin else Journal_Version.V1

Transaction   :: struct {
	id     : string,
	steps  : []Step,
	version: Journal_Version,
}
Recovery_Mode :: enum {
	Resume,
	Rollback,
}

@(private)
encode_path :: proc(path: string) -> string {
	if path == "" do return "-"
	return string(hex.encode(transmute([]byte)path, context.temp_allocator))
}

@(private)
decode_path :: proc(value: string, directory := false) -> (path: string, valid: bool) {
	if value == "-" do return "", true
	bytes := hex.decode(transmute([]byte)value, context.temp_allocator) or_return
	return string(bytes), relative_file(string(bytes), directory)
}

// Board records have the same images and stamps as ordinary file changes.
// Distinct kind codes keep recovery from guessing the document type by path.
@(private)
BOARD_CREATE_RECORD :: 5
@(private)
BOARD_DELETE_RECORD :: 6
@(private)
BOARD_REPLACE_RECORD :: 7

// Flat, versioned, length-bounded ASCII records. Hex paths also support
// whitespace/newlines. The pointer includes a checksum of the entire manifest.
@(private)
manifest :: proc(steps: []Step, limit: int, version := CURRENT_JOURNAL_VERSION) -> (string, bool) {
	b := strings.builder_make(context.temp_allocator)
	headers := [Journal_Version]string {
		.V1 = "kadai-transaction-v1\n",
		.V2 = "kadai-transaction-v2\n",
		.V3 = "kadai-transaction-v3\n",
	}
	strings.write_string(&b, headers[version])
	for s in steps {
		kind := int(s.kind)
		if s.board {
			switch s.kind {
			case .Create:
				kind = BOARD_CREATE_RECORD
			case .Delete:
				kind = BOARD_DELETE_RECORD
			case .Replace:
				kind = BOARD_REPLACE_RECORD
			case .Move, .Move_Directory:
				return "", false
			}
		}
		fmt.sbprintf(
			&b,
			"%d %s %s %s %s %s %s\n",
			kind,
			encode_path(s.path),
			encode_path(s.destination),
			s.before,
			s.after,
			s.backup,
			s.restored,
		)
		if strings.builder_len(b) > limit do return "", false
	}
	return strings.to_string(b), true
}

@(private)
fits_plan :: proc(count: int, l: Journal_Limits) -> bool {
	nodes := i64(count) * 8 + 1
	return(
		count > 0 &&
		count <= l.entries &&
		l.depth >= 3 &&
		nodes <= i64(l.nodes) &&
		nodes <= l.total_nodes \
	)
}

@(private)
file_stamp :: proc(s: string, version: Journal_Version) -> bool {
	parts := strings.split_n(s, ".", 4, context.temp_allocator)
	if len(parts) != 3 ||
	   parts[0] == "" ||
	   parts[1] == "" ||
	   strings.trim_left(parts[1], "0123456789") != "" {return false}
	if version == .V3 {
		if len(parts[0]) != 32 || strings.trim_left(parts[0], "0123456789abcdef") != "" do return false
	} else if strings.trim_left(parts[0], "0123456789") != "" {return false}
	hashes := parts[2]
	return(
		len(hashes) == 129 &&
		hashes[64] == ':' &&
		hex_digest(hashes[:64]) &&
		hex_digest(hashes[65:]) \
	)
}

@(private)
valid_stamps :: proc(s: Step, version: Journal_Version) -> bool {
	switch s.kind {
	case .Create:
		return(
			s.before == "-" &&
			s.backup == "-" &&
			s.restored == "-" &&
			file_stamp(s.after, version) \
		)
	case .Move_Directory:
		valid_backup :=
			hex_digest(s.backup) ||
			len(s.backup) == 129 &&
				s.backup[64] == '.' &&
				hex_digest(s.backup[:64]) &&
				hex_digest(s.backup[65:])
		return hex_digest(s.before) && s.before == s.after && valid_backup && s.restored == "-"
	case .Replace, .Delete, .Move:
		if !file_stamp(s.before, version) || !file_stamp(s.backup, version) || payload_signature(s.before) != payload_signature(s.backup) do return false
		if s.kind == .Move do return s.after == s.before && s.restored == "-"
		if !file_stamp(s.restored, version) || payload_signature(s.before) != payload_signature(s.restored) do return false
		return s.after == "-" if s.kind == .Delete else file_stamp(s.after, version)
	}
	unreachable()
}

@(private)
parse_manifest :: proc(src: string, l: Journal_Limits) -> ([]Step, Journal_Version, bool) {
	input := src
	line, _ := strings.split_iterator(&input, "\n")
	version: Journal_Version
	switch line {
	case "kadai-transaction-v1":
		version = .V1
	case "kadai-transaction-v2":
		version = .V2
	case "kadai-transaction-v3":
		when ODIN_OS == .Darwin {version = .V3} else {return nil, {}, false}
	case:
		return nil, {}, false
	}
	if !strings.has_suffix(src, "\n") do return nil, {}, false
	steps := make([dynamic]Step, context.temp_allocator)
	for row in strings.split_iterator(&input, "\n") {
		if !fits_plan(len(steps) + 1, l) do return nil, {}, false
		v := strings.split_n(row, " ", 8, context.temp_allocator)
		if len(v) != 7 || len(v[0]) != 1 || v[0][0] < '0' || v[0][0] > '0' + BOARD_REPLACE_RECORD do return nil, {}, false
		kind := v[0][0] - '0'
		s := Step {
			before   = v[3],
			after    = v[4],
			backup   = v[5],
			restored = v[6],
		}
		switch kind {
		case BOARD_CREATE_RECORD:
			s.kind, s.board = .Create, true
		case BOARD_DELETE_RECORD:
			s.kind, s.board = .Delete, true
		case BOARD_REPLACE_RECORD:
			s.kind, s.board = .Replace, true
		case:
			s.kind = Change_Kind(kind)
		}
		if !valid_stamps(s, version) do return nil, {}, false
		directory := s.kind == .Move_Directory
		path, ok := decode_path(v[1], directory)
		dest, valid := decode_path(v[2], directory)
		if !ok || !valid || path == "" || (dest != "") != (s.kind == .Move || directory) do return nil, {}, false
		if directory && (len(steps) != 0 || input != "" || within(path, dest) || within(dest, path)) do return nil, {}, false
		s.path, s.destination = path, dest
		if _, err := append(&steps, s); err != nil do return nil, {}, false
	}
	return steps[:], version, len(steps) != 0
}

@(private)
control :: proc(
	dir: ^Directory,
	name: string,
	max_bytes: int,
	budget: ^i64,
) -> (
	text: string,
	err: os.Error,
) {
	f := regular(dir, name, mutation = true) or_return
	defer os.close(f)
	data := read_bounded(f, int(min(i64(max_bytes), budget^))) or_return
	budget^ -= i64(len(data))
	return string(data), nil
}

@(private)
valid_token :: proc(id: string) -> bool {
	if len(id) != 32 do return false
	for c in id {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') do return false
	}
	return true
}

@(private)
op_directory :: proc(root, id: string, create: bool) -> (dir: Directory, err: os.Error) {
	if !valid_token(id) do return {}, .Invalid_Path
	vault := open_dir(child(root, ".kadai/recovery"), create, true) or_return
	defer close_dir(&vault)
	return open_dir(child(vault.path, id), create, true)
}

@(private)
pointer :: proc(id, plan: string) -> string {
	return fmt.tprintf("%s %s", id, digest(transmute([]byte)plan))
}

// Publish redundant, independent intent records before the first visible
// change. Either record is sufficient to block a writer and find the journal.
@(private)
arm :: proc(state: ^Directory, ptr: string, started: ^bool = nil) -> (err: os.Error) {
	for name in ([]string{"intent", "pending"}) {
		create_file(state, name, transmute([]byte)ptr, published = started) or_return
	}
	return
}

@(private)
finish :: proc(state, op: ^Directory, mode: Recovery_Mode, ptr: string) -> (err: os.Error) {
	receipt := "rolled-back" if mode == .Rollback else "committed"
	e := create_file(op, receipt, transmute([]byte)ptr)
	if e == .Exist {
		budget := i64(len(ptr))
		existing := control(op, receipt, len(ptr), &budget) or_return
		if existing != ptr do return .Invalid_File
	} else if e != nil {return e}
	for name in ([]string{"pending", "intent"}) {
		e = remove_entry(state, name)
		if e != nil && e != .Not_Exist do return e
	}
	return sync_dir(state)
}

@(private)
run_steps :: proc(
	root: string,
	dir: ^Directory,
	tx: Transaction,
	mode: Recovery_Mode,
	limits: Journal_Limits,
	dry_run: bool,
	budget: ^i64,
	replay := true,
) -> string {
	for _, n in tx.steps {
		i := len(tx.steps) - 1 - n if mode == .Rollback else n
		step := tx.steps[i]
		err: os.Error
		if step.kind == .Move_Directory {
			err = apply_tree_move(
				root,
				dir,
				step,
				mode == .Rollback,
				dry_run,
				replay,
				limits,
				budget,
				version = tx.version,
			)
		} else {
			err = apply_step(
				root,
				dir,
				i,
				step,
				mode == .Rollback,
				limits.source,
				dry_run,
				budget,
				replay,
				version = tx.version,
			)
		}
		if err != nil {
			reason := os.error_string(err)
			if err == .Invalid_File do reason = "file identity, contents, metadata or expected presence changed"
			return fmt.tprintf(
				"operation %s, step %d (%s): %s",
				tx.id,
				i + 1,
				tx.steps[i].path,
				reason,
			)
		}
	}
	return ""
}

@(private)
preflight :: proc(root: string, changes: []Change, l: Journal_Limits) -> string {
	if !fits_plan(len(changes), l) || l.record < 97 do return "transaction exceeds journal limits"
	seen := make(map[string]bool, context.temp_allocator)
	for c in changes {
		if c.board && (c.kind == .Move || c.kind == .Move_Directory) do return "invalid board change"
		if c.kind == .Move_Directory {
			if len(changes) != 1 ||
			   !relative_file(c.path, true) ||
			   !relative_file(c.destination, true) ||
			   within(c.path, c.destination) ||
			   within(c.destination, c.path) {return "invalid directory move"}
			_, e := os.lstat(child(root, c.destination), context.temp_allocator)
			if e != os.General_Error.Not_Exist do return "directory destination occupied or inaccessible"
			continue
		}
		if !relative_file(c.path) || len(c.data) > l.source || (c.destination != "") != (c.kind == .Move) do return "invalid change"
		for path in ([2]string{c.path, c.destination}) {
			if path == "" do continue
			if !relative_file(path) || path in seen do return "conflicting or unsafe transaction paths"
			seen[path] = true
			target := child(root, path)
			dir, e := open_dir(slash(os.dir(target)))
			missing := c.kind == .Create || path == c.destination
			if e == os.General_Error.Not_Exist && missing do continue
			if e != nil do return os.error_string(e)
			{
				defer close_dir(&dir)
				observed: string
				state, err := entry_state(
					&dir,
					os.base(path),
					l.source,
					decision_version = &observed,
				)
				if err != nil do return os.error_string(err)
				if missing {
					if state != "-" do return fmt.tprintf("occupied destination: %s", path)
				} else if c.expected == "" || observed != c.expected {
					return fmt.tprintf("source conflict: %s", path)
				}
			}
		}
	}
	return ""
}

commit :: proc(
	w: ^Writer,
	changes: []Change,
	l := DEFAULT_JOURNAL_LIMITS,
	before_intent: proc(_: rawptr) -> string = nil,
	data: rawptr = nil,
	started: ^bool = nil,
	preparation_failed: ^bool = nil,
) -> (
	id, issue: string,
) {
	if w.collection == nil || !domain_held(w.domain) do return "", "writer coordination required"
	if issue = check_pending(w, w.root, l.entries); issue != "" do return
	if issue = preflight(w.root, changes, l); issue != "" do return
	intent_published := false
	defer if preparation_failed != nil && issue != "" && !intent_published {
		preparation_failed^ = true
	}
	state, e := open_dir(child(w.root, ".kadai"))
	if e != nil do return "", os.error_string(e)
	defer close_dir(&state)
	vault, err := open_dir(
		child(state.path, "recovery"),
		create = true,
		private_leaf = true,
		created = started,
	)
	if err != nil do return "", os.error_string(err)
	defer close_dir(&vault)
	id = random_name("")
	created := false
	dir: Directory
	dir, err = create_private_dir(&vault, id, &created)
	if !created do return "", os.error_string(err)
	defer close_dir(&dir)
	if started != nil do started^ = true
	prep := Preparation {
		images = make([dynamic]Prepared_File, context.temp_allocator),
	}
	defer {when ODIN_OS != .Windows {release_preparation_pins(&prep)}}
	dir.preparation = &prep
	if err == nil do err = sync_dir(&vault)
	if err == nil {
		issue = commit_prepared(
			w,
			&state,
			&dir,
			id,
			changes,
			l,
			before_intent,
			data,
			&intent_published,
		)
	} else {
		issue = os.error_string(err)
	}
	if issue != "" && !intent_published {
		if cleanup_err := discard_preparation(&vault, &dir, id); cleanup_err != nil {
			reason := os.error_string(cleanup_err)
			if prep.skip_image_pins && cleanup_err == .Invalid_File {
				reason = "could not verify file ownership after releasing preparation mappings"
			}
			issue = fmt.tprintf("%s. Preparation cleanup failed: %s", issue, reason)
		} else {
			issue = fmt.tprintf("%s. Discarded the unpublished preparation.", issue)
		}
	}
	return
}

// Before removing a required image, retire its unpublished plan durably.
// An interruption then leaves a recognizable preparation rather than a broken plan.
@(private)
discard_preparation :: proc(vault, dir: ^Directory, id: string) -> (err: os.Error) {
	dir_id: File_Identity
	if dir.file != nil {
		dir_id = file_identity(dir.file) or_return
		when ODIN_OS != .Windows {
			// Unix allows a directory to be moved while this handle remains open.
			verify_owned_entry(vault, id, dir_id, true) or_return
		}
		prep := dir.preparation
		// A zero identity requires verified absence, including a publication collision.
		remove_owned_entry(dir, "plan", prep.plan, false) or_return
		sync_dir(dir) or_return
		for image in prep.images do remove_owned_entry(dir, image.name, image.identity, false) or_return
		sync_dir(dir) or_return
	}
	// On POSIX the open directory pins its inode through removal. Windows
	// requires us to close this handle because it does not share delete access.
	when ODIN_OS == .Windows {close_dir(dir)}
	remove_owned_entry(vault, id, dir_id, true) or_return
	return sync_dir(vault)
}

@(private)
commit_prepared :: proc(
	w: ^Writer,
	state, dir: ^Directory,
	id: string,
	changes: []Change,
	l: Journal_Limits,
	before_intent: proc(_: rawptr) -> string,
	data: rawptr,
	intent_published: ^bool,
) -> (
	issue: string,
) {
	err: os.Error
	tx := Transaction {
		id,
		make([]Step, len(changes), context.temp_allocator),
		CURRENT_JOURNAL_VERSION,
	}
	for c, i in changes {
		if c.kind == .Move_Directory {
			tree: Tree
			tree, err = inspect_tree(child(w.root, c.path), l, dir, capture = true)
			if err == nil && tree.version != c.expected do err = .Invalid_File
			tx.steps[i] = {
				kind        = c.kind,
				path        = c.path,
				destination = c.destination,
				before      = tree.version,
				after       = tree.version,
				backup      = fmt.tprintf("%s.%s", tree.backup, tree.image_digest),
				restored    = "-",
			}
			if err == nil do err = sync_dir(dir)
		} else {
			tx.steps[i], err = prepare_step(w.root, dir, i, c, l.source)
		}
		if err != nil {
			reason := dir.preparation.metadata_issue
			if reason == "" do reason = os.error_string(err)
			return fmt.tprintf("preparing %s: %s", c.path, reason)
		}
	}
	plan, ok := manifest(tx.steps, l.record)
	if !ok || i64(len(plan)) + 4 * 97 > l.total_bytes do return "journal exceeds byte limit"
	if err = create_file(dir, "plan", transmute([]byte)plan, prepared_plan = dir.preparation); err != nil do return os.error_string(err)
	ptr := pointer(id, plan)
	image_budget := l.total_bytes
	if issue = run_steps(w.root, dir, tx, .Resume, l, true, &image_budget, false); issue != "" do return
	if image_budget < l.total_bytes - image_budget do return "verification exceeds recovery byte limit"
	if before_intent != nil {
		if issue = before_intent(data); issue != "" do return
	}
	if err = arm(state, ptr, intent_published); err != nil do return fmt.tprintf("recording operation intent: %s", os.error_string(err))
	when ODIN_OS != .Windows {release_preparation_pins(dir.preparation)}
	if issue = run_steps(w.root, dir, tx, .Resume, l, false, &image_budget, false); issue != "" do return
	return os.error_string(finish(state, dir, .Resume, ptr))
}

recover :: proc(
	w: ^Writer,
	mode: Recovery_Mode,
	operation := "",
	l := DEFAULT_JOURNAL_LIMITS,
	check: Recovery_Check = nil,
	data: rawptr = nil,
	started: ^bool = nil,
) -> (
	id, issue: string,
) {
	if w.collection == nil || !domain_held(w.domain) do return "", "writer coordination required"
	if issue = check_pending(w, w.root, l.entries, allow_own = true); issue != "" do return
	state, e := open_dir(child(w.root, ".kadai"))
	if e != nil do return "", os.error_string(e)
	defer close_dir(&state)
	budget := l.total_bytes
	ptr := ""
	for name in ([]string{"intent", "pending"}) {
		text, err := control(&state, name, l.record, &budget)
		if err == os.General_Error.Not_Exist do continue
		if err != nil || len(text) != 97 || text[32] != ' ' || ptr != "" && ptr != text do return "", "inconsistent pending record"
		ptr = text
	}
	id = operation
	if ptr != "" {
		if id != "" && id != ptr[:32] do return "", "another operation is pending"
		id = ptr[:32]
	} else if mode != .Rollback || id == "" {return "", "no pending operation"}
	dir, err := op_directory(w.root, id, false)
	if err != nil do return id, os.error_string(err)
	defer close_dir(&dir)
	plan, plan_err := control(&dir, "plan", l.record, &budget)
	if plan_err != nil do return id, os.error_string(plan_err)
	expected := pointer(id, plan)
	if ptr != "" && ptr != expected do return id, "journal checksum mismatch"
	steps, version, ok := parse_manifest(plan, l)
	if !ok do return id, "invalid or oversized journal"
	image_budget := l.total_bytes
	tx := Transaction{id, steps, version}
	if issue = run_steps(w.root, &dir, tx, mode, l, true, &image_budget); issue != "" do return
	apply_bytes := l.total_bytes - image_budget
	if issue = check_recovery_effects(w.root, &dir, steps, mode, check, data, l, &image_budget, version); issue != "" do return
	if image_budget < apply_bytes do return id, "verification exceeds recovery byte limit"
	if ptr == "" {
		receipt, receipt_err := control(&dir, "committed", l.record, &budget)
		if receipt_err != nil || receipt != expected do return id, "missing commit receipt"
		if err = arm(&state, expected, started); err != nil do return id, os.error_string(err)
	}
	// Once rollback starts, a restart can only continue it.
	direction, direction_err := control(&dir, "rollback", l.record, &budget)
	if direction_err == nil {
		if direction != expected || mode != .Rollback do return id, "rollback already in progress"
	} else if direction_err !=
	   os.General_Error.Not_Exist {return id, os.error_string(direction_err)}
	if mode == .Rollback && direction_err != nil {
		if err = create_file(&dir, "rollback", transmute([]byte)expected, published = started); err != nil do return id, os.error_string(err)
	}
	if started != nil do started^ = true // Replay can now change live files.
	if issue = run_steps(w.root, &dir, tx, mode, l, false, &image_budget); issue != "" do return
	return id, os.error_string(finish(&state, &dir, mode, expected))
}
