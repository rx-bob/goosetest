// Coverage report writer, compile log, executable path, and compiler exec boundary.
#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE
#include "goose.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#endif

typedef struct { const uint8_t *data; int64_t len; } gt_coverage_slice;
enum { GT_COVERAGE_LIMIT = 8388608, GT_INTERRUPTS = 16, GT_TEMP_ATTEMPTS = 32 };
enum { GT_WRAPPER_ARGS = 256, GT_WRAPPER_BYTES = 65536, GT_WRAPPER_LOG_LIMIT = 67108864,
       GT_WRAPPER_PATH = 4096 };

static int copy_path(gt_coverage_slice source, char *out, size_t capacity, int allow_absolute) {
    if (source.len <= 0) return EINVAL;
    if ((uint64_t)source.len >= capacity) return ENAMETOOLONG;
    if (memchr(source.data, 0, (size_t)source.len)) return EINVAL;
    if (!allow_absolute && source.data[0] == '/') return EINVAL;
    memcpy(out, source.data, (size_t)source.len);
    out[source.len] = 0;
    return 0;
}

static int valid_component(const char *name) {
    size_t length = strlen(name);
    if (length == 0 || length > NAME_MAX) return ENAMETOOLONG;
    if (!strcmp(name, ".") || !strcmp(name, "..")) return EINVAL;
    return 0;
}

static int validate_path(const char *path, int absolute) {
    const char *cursor = path + (absolute ? 1 : 0);
    if (cursor[0] == 0) return EINVAL;
    while (cursor[0]) {
        while (cursor[0] == '/') cursor++;
        if (cursor[0] == 0) return EINVAL;
        const char *end = strchr(cursor, '/');
        size_t length = end ? (size_t)(end - cursor) : strlen(cursor);
        if (length > NAME_MAX) return ENAMETOOLONG;
        if (length == 1 && cursor[0] == '.') return EINVAL;
        if (length == 2 && cursor[0] == '.' && cursor[1] == '.') return EINVAL;
        if (!end) break;
        cursor = end + 1;
    }
    return 0;
}

static int open_root(gt_coverage_slice project, int absolute, int *fd) {
    char path[PATH_MAX];
    int error = copy_path(project, path, sizeof path, 1);
    if (error) return error;
    const char *name = absolute ? "/" : path;
    *fd = open(name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    return *fd < 0 ? errno : 0;
}

static int open_child(int parent, const char *name, int create, int follow, int *fd) {
    int flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (follow ? 0 : O_NOFOLLOW);
    *fd = openat(parent, name, flags);
    if (*fd >= 0) return 0;
    if (errno != ENOENT || !create) return errno;
    if (mkdirat(parent, name, 0700) < 0 && errno != EEXIST) return errno;
    *fd = openat(parent, name, flags);
    return *fd < 0 ? errno : 0;
}

// Opens every directory before the leaf, creating missing ones relative to the
// previous descriptor. The returned descriptor is the leaf's parent.
static int open_parent(gt_coverage_slice project, const char *relative, int absolute, int *fd) {
    int error = open_root(project, absolute, fd);
    if (error) return error;
    char *cursor = (char *)relative + (absolute ? 1 : 0);
    char *slash = strrchr(cursor, '/');
    if (!slash) return 0;
    *slash = 0;
    if (cursor[0] == 0) return EINVAL;
    char *part = cursor;
    while (part && part[0]) {
        while (*part == '/') part++;
        if (!part[0]) break;
        char *next = strchr(part, '/');
        if (next) *next = 0;
        error = valid_component(part);
        if (!error) {
            int child = -1;
            error = open_child(*fd, part, 1, absolute, &child);
            if (!error) {
                close(*fd);
                *fd = child;
            }
        }
        if (error) break;
        part = next ? next + 1 : 0;
    }
    return error;
}

static int leaf_mode(int parent, const char *name, mode_t *mode) {
    struct stat info;
    if (fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) < 0) {
        if (errno == ENOENT) {
            *mode = 0644;
            return 0;
        }
        return errno;
    }
    if (!S_ISREG(info.st_mode)) return EINVAL;
    *mode = info.st_mode & 0777;
    return 0;
}

static int write_all(int fd, gt_coverage_slice source) {
    const uint8_t *cursor = source.data;
    int64_t remaining = source.len;
    int interrupts = 0;
    while (remaining > 0) {
        ssize_t count = write(fd, cursor, (size_t)remaining);
        if (count < 0) {
            if (errno == EINTR && ++interrupts <= GT_INTERRUPTS) continue;
            return errno;
        }
        if (count == 0) return EIO;
        cursor += count;
        remaining -= count;
    }
    return 0;
}

static int make_temp(int parent, char *name, size_t capacity, int *fd) {
    for (int attempt = 0; attempt < GT_TEMP_ATTEMPTS; ++attempt) {
        snprintf(name, capacity, ".goose-coverage-%ld-%d.tmp", (long)getpid(), attempt);
        *fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (*fd >= 0) return 0;
        if (errno != EEXIST) return errno;
    }
    return EEXIST;
}

static int write_report(gt_coverage_slice project, const char *relative, int absolute,
                        gt_coverage_slice data) {
    char *leaf = strrchr(relative, '/');
    char *name = leaf ? leaf + 1 : (char *)relative;
    int error = valid_component(name);
    if (error) return error;
    int parent = -1;
    error = open_parent(project, relative, absolute, &parent);
    if (error) {
        if (parent >= 0) close(parent);
        return error;
    }
    mode_t mode = 0;
    if (!error) error = leaf_mode(parent, name, &mode);
    if (error) {
        close(parent);
        return error;
    }
    char temp[64];
    int fd = -1;
    int created = 0;
    error = make_temp(parent, temp, sizeof temp, &fd);
    if (!error) created = 1;
    if (!error) error = write_all(fd, data);
    if (!error) error = fchmod(fd, mode) < 0 ? errno : 0;
    if (!error && fsync(fd) < 0) error = errno;
    if (fd >= 0 && close(fd) < 0 && !error) error = errno;
    if (!error && renameat(parent, temp, parent, name) < 0) error = errno;
    if (error && created) unlinkat(parent, temp, 0);
    close(parent);
    return error;
}

int32_t gt_coverage_write(gt_coverage_slice project, gt_coverage_slice path, gt_coverage_slice data) {
    if (data.len < 0 || (uint64_t)data.len > GT_COVERAGE_LIMIT) return -EFBIG;
    char relative[PATH_MAX];
    int absolute = path.len > 0 && path.data[0] == '/';
    int error = copy_path(path, relative, sizeof relative, 1);
    if (!error) error = validate_path(relative, absolute);
    if (!error) error = write_report(project, relative, absolute, data);
    return error ? -error : 0;
}

static int executable_path(char *path, size_t capacity) {
#if defined(__APPLE__)
    uint32_t size = (uint32_t)capacity;
    if (_NSGetExecutablePath(path, &size) != 0) return ENAMETOOLONG;
#else
    ssize_t count = readlink("/proc/self/exe", path, capacity - 1);
    if (count < 0) return errno;
    if ((size_t)count >= capacity - 1) return ENAMETOOLONG;
    path[count] = 0;
#endif
    char resolved[GT_WRAPPER_PATH];
    if (!realpath(path, resolved)) return errno;
    size_t length = strlen(resolved);
    if (length >= capacity) return ENAMETOOLONG;
    memcpy(path, resolved, length + 1);
    return 0;
}

static int is_self_executable(const char *candidate) {
    struct stat candidate_info;
    if (stat(candidate, &candidate_info) < 0) return 0;
    char own[GT_WRAPPER_PATH];
    if (executable_path(own, sizeof own)) return 0;
    struct stat own_info;
    if (stat(own, &own_info) < 0) return 0;
    return candidate_info.st_dev == own_info.st_dev && candidate_info.st_ino == own_info.st_ino;
}

int32_t gt_self_path(gs_rref out) {
    char path[GT_WRAPPER_PATH];
    int error = executable_path(path, sizeof path);
    if (error) return -error;
    gs_bld_append(out, path, (int64_t)strlen(path));
    return 0;
}

int32_t gt_coverage_append_log(gt_coverage_slice log, gt_coverage_slice path) {
    char log_path[GT_WRAPPER_PATH];
    char source_path[GT_WRAPPER_PATH];
    int error = copy_path(log, log_path, sizeof log_path, 1);
    if (error) return -error;
    int log_absolute = log_path[0] == '/';
    error = validate_path(log_path, log_absolute);
    if (error) return -error;
    error = copy_path(path, source_path, sizeof source_path, 1);
    if (error) return -error;
    char resolved[GT_WRAPPER_PATH];
    if (!realpath(source_path, resolved)) return -errno;
    size_t length = strlen(resolved);
    if (length + 1 >= GT_WRAPPER_PATH) return -ENAMETOOLONG;
    char line[GT_WRAPPER_PATH + 1];
    memcpy(line, resolved, length);
    line[length] = '\n';
    int fd = open(log_path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return -errno;
    struct stat info;
    if (fstat(fd, &info) < 0) {
        error = errno;
    } else if (!S_ISREG(info.st_mode)) {
        error = EINVAL;
    } else if (info.st_size < 0 || (uint64_t)info.st_size > GT_WRAPPER_LOG_LIMIT - (length + 1)) {
        error = EFBIG;
    } else {
        error = write_all(fd, (gt_coverage_slice){ (const uint8_t *)line, (int64_t)(length + 1) });
        if (!error && fsync(fd) < 0) error = errno;
    }
    if (close(fd) < 0 && !error) error = errno;
    return error ? -error : 0;
}

int64_t gt_coverage_read_chunk(gt_coverage_slice path, int64_t offset, gs_rref out, int64_t budget) {
    if (offset < 0 || budget <= 0 || budget > 1048576) return -EINVAL;
    char name[GT_WRAPPER_PATH];
    int error = copy_path(path, name, sizeof name, 1);
    if (error) return -error;
    int fd = open(name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -errno;
    struct stat info;
    if (fstat(fd, &info) < 0) {
        error = errno;
        close(fd);
        return -error;
    }
    if (!S_ISREG(info.st_mode)) {
        close(fd);
        return -EINVAL;
    }
    if (lseek(fd, (off_t)offset, SEEK_SET) < 0) {
        error = errno;
        close(fd);
        return -error;
    }
    uint8_t buffer[4096];
    int64_t total = 0;
    int interrupts = 0;
    while (total < budget) {
        int64_t remaining = budget - total;
        size_t request = remaining >= (int64_t)sizeof buffer ? sizeof buffer : (size_t)remaining;
        ssize_t count = read(fd, buffer, request);
        if (count < 0) {
            if (errno == EINTR && ++interrupts <= GT_INTERRUPTS) continue;
            error = errno;
            close(fd);
            return -error;
        }
        if (count == 0) break;
        gs_bld_append(out, buffer, count);
        total += count;
    }
    if (close(fd) < 0) return -errno;
    return total;
}

int32_t gt_coverage_exec(gt_coverage_slice args) {
    if (args.len <= 0 || (uint64_t)args.len > GT_WRAPPER_BYTES) return -E2BIG;
    if (!args.data) return -EINVAL;
    char bytes[GT_WRAPPER_BYTES];
    memcpy(bytes, args.data, (size_t)args.len);
    if (bytes[args.len - 1] != 0) return -EINVAL;
    char *argv[GT_WRAPPER_ARGS + 1];
    size_t offset = 0;
    int count = 0;
    while (offset < (size_t)args.len) {
        if (count >= GT_WRAPPER_ARGS) return -E2BIG;
        size_t end = offset;
        while (end < (size_t)args.len && bytes[end] != 0) end++;
        if (end == (size_t)args.len) return -EINVAL;
        argv[count++] = bytes + offset;
        offset = end + 1;
    }
    if (count == 0 || argv[0][0] == 0) return -EINVAL;
    argv[count] = NULL;
    if (is_self_executable(argv[0])) return -ELOOP;
    execv(argv[0], argv);
    return -errno;
}
