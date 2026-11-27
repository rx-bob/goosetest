// Coverage report writer: validated project-relative or absolute path, temp file, fsync, rename.
#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { const uint8_t *data; int64_t len; } gt_coverage_slice;
enum { GT_COVERAGE_LIMIT = 8388608, GT_INTERRUPTS = 16, GT_TEMP_ATTEMPTS = 32 };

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
