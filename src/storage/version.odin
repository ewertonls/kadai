package storage

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"

digest :: proc(data: []byte) -> string {
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, data)
	sum: [32]byte
	sha2.final(&h, sum[:])
	return string(hex.encode(sum[:], context.temp_allocator))
}

file_version :: proc(info: os.File_Info, data: []byte) -> string {
	return version_from_digest(info, digest(data))
}

// The planner compares these versions within one invocation.
@(private)
version_from_digest :: proc(info: os.File_Info, checksum: string) -> string {
	return fmt.tprintf("%d.%d.%s", info.device, info.inode, checksum)
}

@(private)
journal_identity :: proc(
	f: ^os.File,
	info: os.File_Info,
	version: Journal_Version,
) -> (
	id: string,
	err: os.Error,
) {
	when ODIN_OS == .Darwin {
		if version == .V3 {
			uuid := volume_uuid(f) or_return
			return fmt.tprintf("%s.%d", uuid, info.inode), nil
		}
	}
	return fmt.tprintf("%d.%d", info.device, info.inode), nil
}

// Hash from the open descriptor in bounded chunks and restore its cursor.
@(private)
stream_digest :: proc(
	f: ^os.File,
	info: os.File_Info,
	limit: int,
) -> (
	checksum: string,
	err: os.Error,
) {
	if info.size < 0 || info.size > i64(limit) do return "", .Short_Buffer
	offset := os.seek(f, 0, .Current) or_return
	defer os.seek(f, offset, .Start)
	_ = os.seek(f, 0, .Start) or_return
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	buf: [32 << 10]byte
	for pos := i64(0); pos < info.size; {
		chunk := buf[:int(min(i64(len(buf)), info.size - pos))]
		n, read_err := os.read_full(f, chunk)
		if n != len(chunk) || read_err != nil && read_err != .EOF do return "", .Invalid_File
		sha2.update(&ctx, chunk)
		pos += i64(n)
	}
	after := file_info(f) or_return
	if after.size != info.size || after.modification_time != info.modification_time do return "", .Invalid_File
	sum: [32]byte
	sha2.final(&ctx, sum[:])
	return string(hex.encode(sum[:], context.temp_allocator)), nil
}
