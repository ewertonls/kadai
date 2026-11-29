package storage

import "core:os"

// Inspect the final component of an absolute collection path.
path_info_no_follow :: proc(path: string) -> (info: os.File_Info, err: os.Error) {
	when ODIN_OS == .Windows {reject_reparse_point(path) or_return}
	return os.lstat(path, context.temp_allocator)
}

// Use the same volume/file ID representation for enumeration and open handles.
file_info :: proc(f: ^os.File) -> (info: os.File_Info, err: os.Error) {
	info = os.fstat(f, context.temp_allocator) or_return
	when ODIN_OS == .Windows {windows_file_id(f, &info) or_return}
	return
}
