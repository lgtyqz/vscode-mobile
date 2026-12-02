#include "LinuxTerminalBridge.h"

#include <fcntl.h>
#include <netdb.h>
#include <pthread.h>
#include <resolv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "fs/dev.h"
#include "fs/devices.h"
#include "fs/fd.h"
#include "fs/path.h"
#include "fs/real.h"
#include "fs/sock.h"
#include "fs/tty.h"
#include "kernel/calls.h"
#include "kernel/fs.h"
#include "kernel/init.h"
#include "kernel/task.h"
#include "tools/fakefs.h"

// The host API is called on one serial queue. Guest output and exit callbacks
// run on guest threads and only acquire output_lock.
static struct task *guest_init;
static struct tty *terminal;
static char *mounted_project;
static bool boot_attempted;
static int boot_result;
static pthread_mutex_t output_lock = PTHREAD_MUTEX_INITIALIZER;
static pid_t_ terminal_pid;
static int terminal_exit = -1;
static uint8_t output_buffer[256 * 1024];
static size_t output_start;
static size_t output_count;
static bool output_overflow;
static uint64_t next_owner;
static uint64_t terminal_owner;
static uint64_t command_owner;
static int command_pipe = -1;
static pid_t_ command_pid;
static int command_exit = -1;

extern int do_wait(int idtype, pid_t_ id, struct siginfo_ *info, struct rusage_ *usage, int options);
enum { wait_all_children = 0, wait_nohang = 1, wait_exited = 4 };
static const char *workspace_path = "/workspace";
static const char shell_environment[] =
    "TERM=xterm-256color\0HOME=/root\0PWD=/workspace\0LANG=C.UTF-8\0"
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\0"
    "PYTHONMALLOC=malloc\0";

int mw_linux_import(const char *archive, const char *destination, char *error, size_t error_size) {
    struct fakefsify_error failure = {0};
    if (fakefs_import(archive, destination, &failure, (struct progress){0}))
        return 0;
    snprintf(error, error_size, "%s (code %d)", failure.message ?: "Import failed", failure.code);
    free(failure.message);
    return _EIO;
}

static int terminal_output(struct tty *tty, const void *bytes, size_t count, bool blocking) {
    (void) blocking;
    pthread_mutex_lock(&output_lock);
    if (tty == terminal) {
        size_t available = sizeof(output_buffer) - output_count;
        size_t written = count < available ? count : available;
        size_t end = (output_start + output_count) % sizeof(output_buffer);
        size_t first = written < sizeof(output_buffer) - end ? written : sizeof(output_buffer) - end;
        memcpy(output_buffer + end, bytes, first);
        memcpy(output_buffer, (const uint8_t *)bytes + first, written - first);
        output_count += written;
        output_overflow |= written < count;
    }
    pthread_mutex_unlock(&output_lock);
    return (int)count;
}

static const struct tty_driver_ops terminal_ops = { .write = terminal_output };
static struct tty_driver terminal_driver = { .ops = &terminal_ops };

static void record_exit(struct task *task, int status) {
    int exit_code = WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
    pthread_mutex_lock(&output_lock);
    if (task->tgid == terminal_pid)
        terminal_exit = exit_code;
    if (task->tgid == command_pid)
        command_exit = exit_code;
    pthread_mutex_unlock(&output_lock);
}

static void configure_dns(void) {
    struct __res_state resolver = {0};
    struct fd *file = generic_open("/etc/resolv.conf", O_WRONLY_ | O_CREAT_ | O_TRUNC_, 0644);
    if (IS_ERR(file))
        return;
    bool wrote_server = false;
    if (res_ninit(&resolver) == 0) {
        union res_sockaddr_union servers[NI_MAXSERV];
        int count = res_getservers(&resolver, servers, NI_MAXSERV);
        for (int i = 0; i < count; i++) {
            struct sockaddr *address = (struct sockaddr *)&servers[i];
            char ip[NI_MAXHOST];
            if (address->sa_len == 0 ||
                getnameinfo(address, address->sa_len, ip, sizeof(ip), NULL, 0, NI_NUMERICHOST) != 0)
                continue;
            char line[NI_MAXHOST + 16];
            snprintf(line, sizeof(line), "nameserver %s\n", ip);
            file->ops->write(file, line, strlen(line));
            wrote_server = true;
        }
        res_ndestroy(&resolver);
    }
    if (!wrote_server) {
        const char *fallback = "nameserver 1.1.1.1\nnameserver 8.8.8.8\n";
        file->ops->write(file, fallback, strlen(fallback));
    }
    fd_close(file);
}

static int mount_filesystem(const struct fs_ops *fs, const char *source, const char *point) {
    lock(&mounts_lock);
    int result = do_mount(fs, source, point, "", 0);
    unlock(&mounts_lock);
    return result;
}

static int boot_guest(const char *root_data, const char *socket_prefix) {
    int result = mount_root(&fakefs, root_data);
    if (result < 0)
        return result;
    result = become_first_process();
    if (result < 0)
        return result;
    guest_init = current;
    sock_tmp_prefix = strdup(socket_prefix);
    if (sock_tmp_prefix == NULL)
        return _ENOMEM;
    const struct { const char *path; int major; int minor; } devices[] = {
        { "/dev/tty", TTY_ALTERNATE_MAJOR, DEV_TTY_MINOR },
        { "/dev/ptmx", TTY_ALTERNATE_MAJOR, DEV_PTMX_MINOR },
        { "/dev/null", MEM_MAJOR, DEV_NULL_MINOR },
        { "/dev/zero", MEM_MAJOR, DEV_ZERO_MINOR },
        { "/dev/full", MEM_MAJOR, DEV_FULL_MINOR },
        { "/dev/random", MEM_MAJOR, DEV_RANDOM_MINOR },
        { "/dev/urandom", MEM_MAJOR, DEV_URANDOM_MINOR },
    };
    for (size_t i = 0; i < sizeof(devices) / sizeof(*devices); i++) {
        result = generic_mknodat(AT_PWD, devices[i].path, S_IFCHR | 0666,
                                 dev_make(devices[i].major, devices[i].minor));
        if (result < 0 && result != _EEXIST)
            return result;
    }
    result = generic_mkdirat(AT_PWD, "/dev/pts", 0755);
    if (result < 0 && result != _EEXIST)
        return result;
    result = generic_mkdirat(AT_PWD, workspace_path, 0755);
    if (result < 0 && result != _EEXIST)
        return result;
    result = mount_filesystem(&procfs, "proc", "/proc");
    if (result < 0)
        return result;
    result = mount_filesystem(&devptsfs, "devpts", "/dev/pts");
    if (result < 0)
        return result;
    exit_hook = record_exit;
    return 0;
}

// Return true when PID 1 has no children left, including reparented background jobs.
static bool reap_guest_processes(void) {
    struct siginfo_ info = {0};
    int result;
    do {
        result = do_wait(wait_all_children, 0, &info, NULL, wait_nohang | wait_exited);
    } while (result == 0 && info.child.pid != 0);
    return result == _ECHILD;
}

static void stop_session(uint64_t owner) {
    current = guest_init;
    for (int attempt = 0; attempt < 75; attempt++) {
        bool running = false;
        lock(&pids_lock);
        for (int pid = 2; pid <= MAX_PID; pid++) {
            struct task *task = pid_get_task(pid);
            if (task && task->mobile_shell_owner == owner) {
                send_signal(task, SIGKILL_, SIGINFO_NIL);
                running = true;
            }
        }
        unlock(&pids_lock);
        reap_guest_processes();
        if (!running)
            break;
        usleep(20000);
    }
    current = NULL;
}

static int load_shell(int argc, const char *argv) {
    struct fd *directory = generic_open(workspace_path, O_RDONLY_, 0);
    if (IS_ERR(directory))
        return PTR_ERR(directory);
    fs_chdir(current->fs, directory);
    return do_execve("/bin/sh", argc, argv, shell_environment);
}

static int start_shell(uint16_t columns, uint16_t rows) {
    int result = become_new_init_child();
    if (result < 0)
        return result;
    struct task *shell = current;
    shell->mobile_shell_owner = ++next_owner;
    struct tty *tty = pty_open_fake(&terminal_driver);
    if (IS_ERR(tty)) {
        result = PTR_ERR(tty);
        goto discard;
    }
    char device[32];
    snprintf(device, sizeof(device), "/dev/pts/%d", tty->num);
    result = create_stdio(device, TTY_PSEUDO_SLAVE_MAJOR, tty->num);
    if (result < 0)
        goto release;
    result = load_shell(2, "/bin/sh\0-i\0");
    if (result < 0)
        goto release;
    tty->winsize = (struct winsize_){ .col = columns, .row = rows };
    pthread_mutex_lock(&output_lock);
    terminal = tty;
    terminal_pid = shell->pid;
    terminal_exit = -1;
    output_start = output_count = 0;
    output_overflow = false;
    pthread_mutex_unlock(&output_lock);
    terminal_owner = shell->mobile_shell_owner;
    result = task_start(shell);
    if (result == 0)
        return 0;
    pthread_mutex_lock(&output_lock);
    terminal = NULL;
    terminal_pid = 0;
    pthread_mutex_unlock(&output_lock);
release:
    tty_release(tty);
discard:
    task_discard_unstarted(shell);
    return result;
}

// Leaves current on guest init for the host caller to create a shell.
static int prepare_guest(const char *root_data, const char *project, const char *socket_prefix) {
    if (!boot_attempted) {
        boot_attempted = true;
        boot_result = boot_guest(root_data, socket_prefix);
    }
    current = guest_init;
    if (boot_result < 0)
        return boot_result;
    if ((terminal != NULL || command_pipe >= 0) &&
            mounted_project && strcmp(mounted_project, project) == 0) {
        reap_guest_processes();
        return 0;
    }
    if (terminal != NULL || command_pipe >= 0)
        return _EBUSY;
    for (int i = 0; !reap_guest_processes(); i++) {
        if (i == 75)
            return _EBUSY;
        sys_kill(-1, SIGKILL_);
        usleep(20000);
    }
    if (mounted_project) {
        lock(&mounts_lock);
        int result = do_umount(workspace_path);
        unlock(&mounts_lock);
        if (result < 0 && result != _EINVAL)
            return result;
        free(mounted_project);
        mounted_project = NULL;
    }
    char *path = strdup(project);
    if (path == NULL)
        return _ENOMEM;
    int result = mount_filesystem(&realfs, path, workspace_path);
    if (result < 0) {
        free(path);
        return result;
    }
    mounted_project = path;
    configure_dns();
    return 0;
}

int mw_linux_start(const char *root_data, const char *project, const char *socket_prefix,
                   uint16_t columns, uint16_t rows) {
    if (terminal != NULL)
        return _EBUSY;
    int result = prepare_guest(root_data, project, socket_prefix);
    if (result == 0)
        result = start_shell(columns, rows);
    current = NULL;
    return result;
}

size_t mw_linux_read(uint8_t *bytes, size_t capacity, int *exit_code) {
    pthread_mutex_lock(&output_lock);
    size_t count = capacity < output_count ? capacity : output_count;
    size_t first = count < sizeof(output_buffer) - output_start ? count : sizeof(output_buffer) - output_start;
    memcpy(bytes, output_buffer + output_start, first);
    memcpy(bytes + first, output_buffer, count - first);
    output_start = (output_start + count) % sizeof(output_buffer);
    output_count -= count;
    if (output_count == 0 && output_overflow) {
        const char notice[] = "\r\n[Terminal output exceeded the buffer.]\r\n";
        if (capacity - count >= sizeof(notice) - 1) {
            memcpy(bytes + count, notice, sizeof(notice) - 1);
            count += sizeof(notice) - 1;
            output_overflow = false;
        }
    }
    *exit_code = output_count == 0 && !output_overflow ? terminal_exit : -1;
    pthread_mutex_unlock(&output_lock);
    return count;
}

int mw_linux_write(const uint8_t *bytes, size_t count) {
    if (terminal == NULL)
        return _EBADF;
    ssize_t written = tty_input(terminal, (const char *)bytes, count, false);
    return written == _EAGAIN ? 0 : (int)written;
}

void mw_linux_resize(uint16_t columns, uint16_t rows) {
    if (terminal == NULL)
        return;
    // Like the guest ioctl path, release the tty lock before signaling the group.
    lock(&terminal->lock);
    bool changed = terminal->winsize.col != columns || terminal->winsize.row != rows;
    terminal->winsize = (struct winsize_){ .col = columns, .row = rows };
    pid_t_ foreground = terminal->fg_group;
    unlock(&terminal->lock);
    if (changed && foreground != 0)
        send_group_signal(foreground, SIGWINCH_, SIGINFO_NIL);
}

void mw_linux_close(void) {
    struct tty *tty = terminal;
    if (tty == NULL)
        return;
    pthread_mutex_lock(&output_lock);
    terminal = NULL;
    terminal_pid = 0;
    output_count = 0;
    pthread_mutex_unlock(&output_lock);
    lock(&tty->lock);
    tty_hangup(tty);
    unlock(&tty->lock);
    tty_release(tty);
    stop_session(terminal_owner);
}

static int start_command(const char *command) {
    int ends[2];
    if (pipe(ends) == -1)
        return errno_map();
    int result;
    if (fcntl(ends[0], F_SETFL, O_NONBLOCK) == -1) {
        result = errno_map();
        goto close_pipe;
    }
    result = become_new_init_child();
    if (result < 0)
        goto close_pipe;
    struct task *shell = current;
    shell->mobile_shell_owner = ++next_owner;
    struct fd *input = generic_open("/dev/null", O_RDONLY_, 0);
    if (IS_ERR(input)) {
        result = PTR_ERR(input);
        goto discard;
    }
    shell->files->files[0] = input;
    struct fd *output = adhoc_fd_create(&realfs_fdops);
    if (output == NULL) {
        result = _ENOMEM;
        goto discard;
    }
    output->real_fd = ends[1];
    ends[1] = -1;
    output->stat.mode = S_IFIFO | 0600;
    output->flags = O_WRONLY_;
    shell->files->files[1] = output;
    shell->files->files[2] = fd_retain(output);

    const char prefix[] = "/bin/sh\0-c";
    size_t length = strlen(command);
    char *argv = calloc(sizeof(prefix) + length + 2, 1);
    if (argv == NULL) {
        result = _ENOMEM;
        goto discard;
    }
    memcpy(argv, prefix, sizeof(prefix));
    memcpy(argv + sizeof(prefix), command, length);
    result = load_shell(3, argv);
    free(argv);
    if (result < 0)
        goto discard;

    pthread_mutex_lock(&output_lock);
    command_pid = shell->pid;
    command_exit = -1;
    pthread_mutex_unlock(&output_lock);
    command_owner = shell->mobile_shell_owner;
    result = task_start(shell);
    if (result == 0) {
        command_pipe = ends[0];
        return result;
    }
    pthread_mutex_lock(&output_lock);
    command_pid = 0;
    pthread_mutex_unlock(&output_lock);
discard:
    task_discard_unstarted(shell);
close_pipe:
    close(ends[0]);
    if (ends[1] != -1)
        close(ends[1]);
    return result;
}

int mw_linux_command_start(const char *root_data, const char *project, const char *socket_prefix,
                           const char *command) {
    if (command_pipe >= 0)
        return _EBUSY;
    int result = prepare_guest(root_data, project, socket_prefix);
    if (result == 0)
        result = start_command(command);
    current = NULL;
    return result;
}

int mw_linux_command_read(uint8_t *bytes, size_t capacity, int *exit_code) {
    if (command_pipe < 0)
        return _EBADF;
    pthread_mutex_lock(&output_lock);
    int status = command_exit;
    pthread_mutex_unlock(&output_lock);
    ssize_t count = read(command_pipe, bytes, capacity);
    if (count < 0 && errno != EAGAIN && errno != EINTR)
        return errno_map();
    *exit_code = (count >= 0 || errno == EAGAIN) && count < (ssize_t)capacity ? status : -1;
    return count < 0 ? 0 : (int)count;
}

void mw_linux_command_close(void) {
    if (command_pipe < 0)
        return;
    pthread_mutex_lock(&output_lock);
    command_pid = 0;
    pthread_mutex_unlock(&output_lock);
    close(command_pipe);
    command_pipe = -1;
    stop_session(command_owner);
}
