"""Apply Mobile Workspace's patches to the pinned ios-linuxkit source."""
from pathlib import Path
import sys

source = Path(sys.argv[1])


def replace(path, old, new):
    file = source / path
    contents = file.read_text()
    if new in contents:
        return
    if contents.count(old) != 1:
        raise SystemExit(f"Unexpected ios-linuxkit source in {file}")
    file.write_text(contents.replace(old, new, 1))


# Only the host can mount a host directory. Guest mount(2) accepts guest filesystems.
replace("fs/mount.c", "    &realfs,\n    &procfs,", "    /* realfs is mounted by the host only. */\n    &procfs,")
# PID 1 is the host-managed process reaper. It has no guest thread to signal.
replace("kernel/signal.c", "    if (task->zombie || task->exiting)\n", "    if (task->pid == 1 || task->zombie || task->exiting)\n")
# Use the existing stub backend. This app runs all shell executables in the guest.
replace(
    "kernel/native_offload.c", "#if !defined(__APPLE__) && !defined(ISH_NATIVE_OFFLOAD_TEST_HANDLERS)",
    "#if 1 /* Mobile Workspace uses the guest-only backend on every host. */",
)
# Keep offset generation working in workspace paths with spaces and fail on compiler errors.
replace("tools/staticdefine.sh", "#!/bin/bash -e\n", "#!/bin/bash\nset -euo pipefail\n")
replace("tools/staticdefine.sh", '$(dirname $0)/staticdefine.h', '$(dirname "$0")/staticdefine.h')
# The kernel copies the parent task when forking. Track shell ownership even
# when a descendant changes its process group or gets reparented to init.
replace(
    "kernel/task.h", "    pid_t_ pid, tgid; // immutable",
    "    pid_t_ pid, tgid; // immutable\n    uint64_t mobile_shell_owner; // inherited by descendants",
)

# Accept both fresh downloads and checkouts with the page-summary patch applied.
mmap_path = "kernel/mmap.c"
page_summary_patch = """        err = pt_map_nothing(current->mem, page, pages, prot);
#ifdef GUEST_ARM64
        if (err == _ENOMEM && is_prot_none && (flags & MMAP_PRIVATE) &&
                !(flags & MMAP_FIXED) && !caller_hint_used && pages >= (64ULL << 20) / PAGE_SIZE) {
            page_t reservation = pt_find_hole_high(current->mem, pages);
            if (reservation != BAD_PAGE && pt_is_hole(current->mem, reservation, pages)) {
                err = pt_map_lazy(current->mem, reservation, pages, prot);
                page = reservation;
            }
        }
#endif
        if (err < 0)
            return err;"""
upstream_anon_map = """        if ((err = pt_map_nothing(current->mem, page, pages, prot)) < 0)
            return err;"""
old_anon_map = page_summary_patch if page_summary_patch in (source / mmap_path).read_text() else upstream_anon_map

# Go reserves page summaries as PROT_NONE and maps a sparse writable heap index.
# When a large private map cannot be backed at once, commit only pages the guest touches.
replace(
    mmap_path,
    old_anon_map,
    """        err = pt_map_nothing(current->mem, page, pages, prot);
#ifdef GUEST_ARM64
        if (err == _ENOMEM && (flags & MMAP_PRIVATE) && !(flags & MMAP_FIXED)) {
            bool large_guard = is_prot_none && !caller_hint_used && pages >= (64ULL << 20) / PAGE_SIZE;
            bool large_writable_map = prot == (P_READ | P_WRITE) && pages >= (32ULL << 20) / PAGE_SIZE;
            if (large_guard || large_writable_map) {
                page_t reservation = large_guard ? pt_find_hole_high(current->mem, pages) : page;
                if (reservation != BAD_PAGE && pt_is_hole(current->mem, reservation, pages)) {
                    err = pt_map_lazy(current->mem, reservation, pages, prot);
                    page = reservation;
                }
            }
        }
#endif
        if (err < 0)
            return err;""",
)
