#+test
#+build darwin
package storage

import "core:fmt"
import "core:os"
import "core:testing"

@(test)
journal_identity_survives_device_renumbering :: proc(t: ^testing.T) {
	f, err := os.create_temp_file("", "kadai-journal-volume-")
	if !testing.expect(t, err == nil) do return
	defer os.close(f)
	defer os.remove(os.name(f))
	info, stat_err := file_info(f)
	if !testing.expect(t, stat_err == nil) do return
	uuid, uuid_err := volume_uuid(f)
	if !testing.expect(t, uuid_err == nil && len(uuid) == 32) do return
	recorded, record_err := journal_identity(f, info, CURRENT_JOURNAL_VERSION)
	if !testing.expect(t, record_err == nil) do return
	testing.expect_value(t, recorded, fmt.tprintf("%s.%d", uuid, info.inode))
	info.device += 2 // The same open file with the device number from another mount.
	remounted, remount_err := journal_identity(f, info, CURRENT_JOURNAL_VERSION)
	testing.expect(t, remount_err == nil && remounted == recorded)
}
