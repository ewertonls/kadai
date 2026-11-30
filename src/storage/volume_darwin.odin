#+build darwin
package storage

import "core:encoding/hex"
import "core:os"
import p "core:sys/posix"

// Darwin's struct attrlist from <sys/attr.h>.
@(private)
Attr_List :: struct {
	bitmap_count, reserved               : u16,
	common, volume, directory, file, fork: u32,
}

foreign import system "system:System"
foreign system {
	@(private)
	fgetattrlist :: proc(fd: p.FD, attributes: ^Attr_List, buffer: rawptr, size: uint, options: u32) -> i32 ---
}

@(private)
volume_uuid :: proc(f: ^os.File) -> (uuid: string, err: os.Error) {
	ATTR_VOL_INFO :: 0x80000000
	ATTR_VOL_UUID :: 0x00040000
	request := Attr_List {
		bitmap_count = 5,
		volume       = ATTR_VOL_INFO | ATTR_VOL_UUID,
	}
	result: struct {
		length: u32,
		uuid  : [16]byte,
	}
	if fgetattrlist(p.FD(os.fd(f)), &request, &result, size_of(result), 0) != 0 do return "", native_error()
	if result.length != size_of(result) || result.uuid == {} do return "", .Unsupported
	return string(hex.encode(result.uuid[:], context.temp_allocator)), nil
}
