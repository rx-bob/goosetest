// Locked, descriptor-relative artifact ownership. No recursive removal or authored-root writes.
#include "goose.h"
#include "staging_internal.h"
#include <signal.h>
#include <sys/file.h>

static int write_bytes(int fd, gt_stage_slice source);

int gt_stage_path(gt_stage_slice source, char *out, size_t capacity, int child) {
    if (source.len <= 0) return EINVAL;
    if ((uint64_t)source.len >= capacity) return ENAMETOOLONG;
    if (memchr(source.data, 0, (size_t)source.len)) return EINVAL;
    memcpy(out, source.data, (size_t)source.len);
    out[source.len] = 0;
    if (child) {
        char *slash = strchr(out, '/');
        if (!slash) {
            if (!strcmp(out, ".") || !strcmp(out, "..") || out[0] == '.') return EINVAL;
        } else {
            if (slash == out || !slash[1] || strchr(slash + 1, '/') || out[0] == '.' || slash[1] == '.')
                return EINVAL;
            *slash = 0;
            size_t prefix = strlen(out), leaf = strlen(slash + 1);
            if (!prefix || !leaf || prefix > NAME_MAX || leaf > NAME_MAX) return EINVAL;
            *slash = '/';
        }
    }
    return 0;
}

static int target_marker(int target, int created) {
    if (created) {
        int fd = openat(target, ".owner", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) return errno;
        gt_stage_slice marker = {(const uint8_t *)GT_TARGET_MARKER, sizeof(GT_TARGET_MARKER) - 1};
        int error = write_bytes(fd, marker);
        if (!error && fsync(fd) < 0) error = errno;
        if (close(fd) < 0 && !error) error = errno;
        if (error) return error;
    }
    uint8_t *bytes = NULL;
    size_t length = 0;
    int error = gt_stage_read(target, ".owner", &bytes, &length, sizeof(GT_TARGET_MARKER));
    if (!error && (length != sizeof(GT_TARGET_MARKER) - 1 ||
            memcmp(bytes, GT_TARGET_MARKER, length))) error = EINVAL;
    free(bytes);
    if (!created && error == ENOENT) error = EEXIST;
    if (!error) error = gt_stage_remove(target, ".write-tmp");
    return error;
}

int gt_stage_target_open(int directory, const char *name, int create, int *target,
                         char *leaf, size_t leaf_size) {
    char path[PATH_MAX];
    gt_stage_slice value = {(const uint8_t *)name, (int64_t)strlen(name)};
    int error = gt_stage_path(value, path, sizeof path, 1);
    if (error) return error;
    char *slash = strchr(path, '/');
    if (!slash) {
        if (strlen(path) + 1 > leaf_size) return ENAMETOOLONG;
        strcpy(leaf, path);
        *target = directory;
        return 0;
    }
    *slash = 0;
    const char *base = slash + 1;
    if (strlen(base) + 1 > leaf_size) return ENAMETOOLONG;
    int made = 0;
    int fd = openat(directory, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0 && errno == ENOENT && create) {
        if (mkdirat(directory, path, 0700) == 0) made = 1;
        else if (errno != EEXIST) return errno;
        fd = openat(directory, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    }
    if (fd < 0) return errno;
    error = target_marker(fd, made);
    if (error) {
        close(fd);
        return error;
    }
    strcpy(leaf, base);
    *target = fd;
    return 0;
}

int gt_stage_regular(int directory, const char *name, int missing) {
    struct stat info;
    if (fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) < 0)
        return missing && errno == ENOENT ? 0 : errno;
    return S_ISREG(info.st_mode) && info.st_nlink == 1 ? 0 : EINVAL;
}

int gt_stage_remove(int directory, const char *name) {
    int error = gt_stage_regular(directory, name, 1);
    if (!error && unlinkat(directory, name, 0) < 0 && errno != ENOENT) error = errno;
    return error;
}

int gt_stage_nested_regular(int directory, const char *name, int missing) {
    int target = -1;
    char leaf[NAME_MAX + 1];
    int error = gt_stage_target_open(directory, name, 0, &target, leaf, sizeof leaf);
    if (error) return missing && error == ENOENT ? 0 : error;
    error = gt_stage_regular(target, leaf, missing);
    if (target != directory && close(target) < 0 && !error) error = errno;
    return error;
}

int gt_stage_nested_remove(int directory, const char *name) {
    int target = -1;
    char leaf[NAME_MAX + 1];
    int error = gt_stage_target_open(directory, name, 0, &target, leaf, sizeof leaf);
    if (error) return error;
    error = gt_stage_remove(target, leaf);
    if (target != directory && close(target) < 0 && !error) error = errno;
    return error;
}

static int read_bytes(int fd, uint8_t *bytes, size_t size) {
    size_t used = 0;
    int interrupts = 0;
    while (used < size) {
        ssize_t count = read(fd, bytes + used, size - used);
        if (count < 0) {
            if (errno == EINTR && ++interrupts <= GT_INTERRUPTS) continue;
            return errno;
        }
        if (!count) return EIO;
        used += (size_t)count;
    }
    uint8_t tail;
    ssize_t count = read(fd, &tail, 1);
    return count == 0 ? 0 : count < 0 ? errno : EFBIG;
}

int gt_stage_read(int directory, const char *name, uint8_t **out, size_t *length, size_t limit) {
    *out = NULL;
    *length = 0;
    int fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return errno;
    struct stat info;
    int error = 0;
    if (fstat(fd, &info) < 0) error = errno;
    else if (!S_ISREG(info.st_mode) || info.st_nlink != 1) error = EINVAL;
    else if (info.st_size < 0 || (uint64_t)info.st_size > limit) error = EFBIG;
    if (!error) {
        *out = malloc((size_t)info.st_size + 1);
        if (!*out) error = ENOMEM;
        else {
            *length = (size_t)info.st_size;
            error = read_bytes(fd, *out, *length);
            (*out)[*length] = 0;
        }
    }
    if (close(fd) < 0 && !error) error = errno;
    if (error) { free(*out); *out = NULL; *length = 0; }
    return error;
}

int gt_stage_nested_read(int directory, const char *name, uint8_t **out, size_t *length, size_t limit) {
    int target = -1;
    char leaf[NAME_MAX + 1];
    int error = gt_stage_target_open(directory, name, 0, &target, leaf, sizeof leaf);
    if (error) return error;
    error = gt_stage_read(target, leaf, out, length, limit);
    if (target != directory && close(target) < 0 && !error) error = errno;
    return error;
}

static int write_bytes(int fd, gt_stage_slice source) {
    int64_t offset = 0;
    int interrupts = 0;
    while (offset < source.len) {
        ssize_t count = write(fd, source.data + offset, (size_t)(source.len - offset));
        if (count < 0) {
            if (errno == EINTR && ++interrupts <= GT_INTERRUPTS) continue;
            return errno;
        }
        if (!count) return EIO;
        offset += count;
    }
    return 0;
}

int gt_stage_atomic(int directory, const char *name, gt_stage_slice source) {
    uint8_t *old = NULL;
    size_t length = 0;
    int error = gt_stage_read(directory, name, &old, &length, GT_MANIFEST_LIMIT);
    if (!error && length == (size_t)source.len && !memcmp(old, source.data, length)) {
        free(old);
        return 0;
    }
    free(old);
    if (error && error != ENOENT) return error;
    int fd = openat(directory, ".write-tmp", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return errno;
    error = write_bytes(fd, source);
    if (!error && fsync(fd) < 0) error = errno;
    if (close(fd) < 0 && !error) error = errno;
    if (!error && renameat(directory, ".write-tmp", directory, name) < 0) error = errno;
    if (error) gt_stage_remove(directory, ".write-tmp");
    return error;
}

static int initialize(int output, int fresh) {
    if (flock(output, LOCK_EX | LOCK_NB) < 0) return errno;
    if (fresh) {
        int fd = openat(output, ".owner", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) return errno;
        gt_stage_slice marker = {(const uint8_t *)GT_MARKER, sizeof(GT_MARKER) - 1};
        int error = write_bytes(fd, marker);
        if (!error && fsync(fd) < 0) error = errno;
        if (close(fd) < 0 && !error) error = errno;
        if (error) return error;
    }
    uint8_t *marker = NULL;
    size_t length = 0;
    int error = gt_stage_read(output, ".owner", &marker, &length, sizeof(GT_MARKER));
    if (!error && (length != sizeof(GT_MARKER) - 1 || memcmp(marker, GT_MARKER, length))) error = EINVAL;
    free(marker);
    if (!error) error = gt_stage_remove(output, ".write-tmp");
    return error;
}

static int verify_entry(int project, gt_stage_slice entry) {
    char path[PATH_MAX];
    int error = gt_stage_path(entry, path, sizeof path, 0);
    if (error || path[0] == '/' || path[strlen(path) - 1] == '/') return error ? error : EINVAL;
    int parent = project;
    int opened = -1;
    char *segment = path;
    for (;;) {
        char *slash = strchr(segment, '/');
        if (slash) *slash = 0;
        size_t length = strlen(segment);
        if (!length || !strcmp(segment, ".") || !strcmp(segment, "..") ||
            memchr(segment, '\\', length)) {
            error = EINVAL;
            break;
        }
        if (!slash) {
            int fd = openat(parent, segment, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
            if (fd < 0) error = errno;
            else {
                struct stat info;
                if (fstat(fd, &info) < 0) error = errno;
                else if (!S_ISREG(info.st_mode) || info.st_nlink != 1) error = EINVAL;
                if (close(fd) < 0 && !error) error = errno;
            }
            break;
        }
        int next = openat(parent, segment, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (next < 0) {
            error = errno;
            break;
        }
        if (opened >= 0 && close(opened) < 0) {
            error = errno;
            close(next);
            break;
        }
        opened = next;
        parent = opened;
        segment = slash + 1;
    }
    if (opened >= 0 && close(opened) < 0 && !error) error = errno;
    return error;
}

int32_t gt_stage_verify_entry(int32_t directory, gt_stage_slice entry) {
    int project = openat(directory, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (project < 0) return -errno;
    int error = verify_entry(project, entry);
    if (close(project) < 0 && !error) error = errno;
    return error ? -error : 0;
}

int32_t gt_stage_create(gt_stage_slice path, gt_stage_slice entry) {
    char name[PATH_MAX];
    int error = gt_stage_path(path, name, sizeof name, 0);
    if (error) return -error;
    int project = open(name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (project < 0) return -errno;
    error = flock(project, LOCK_EX | LOCK_NB) < 0 ? errno : 0;
    if (!error) error = verify_entry(project, entry);
    int fresh = 0, output = -1;
    if (!error) {
        if (mkdirat(project, "goosetest_generated", 0700) == 0) fresh = 1;
        else if (errno != EEXIST) error = errno;
    }
    if (!error) {
        output = openat(project, "goosetest_generated", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (output < 0) error = errno;
        else error = initialize(output, fresh);
    }
    if (close(project) < 0 && !error) error = errno;
    if (error && output >= 0) close(output);
    return error ? -error : output;
}

// A second nonblocking lock attempt reports contention as EWOULDBLOCK so callers can leave
// the active run's report alone instead of treating the failure as a staging defect.
int32_t gt_stage_contended(int32_t error) {
    return error == -EWOULDBLOCK ? 1 : 0;
}

// User-selected cache paths may be outside the project. Walk from the project or
// filesystem root, creating only missing directories. Symlinked directory
// components are allowed because paths such as /tmp commonly resolve through one.
int32_t gt_stage_cache_prepare(gt_stage_slice project_slice, gt_stage_slice cache_slice) {
    char project[PATH_MAX], path[PATH_MAX];
    int error = gt_stage_path(project_slice, project, sizeof project, 0);
    if (!error) error = gt_stage_path(cache_slice, path, sizeof path, 0);
    if (error) return -error;
    int absolute = path[0] == '/';
    int directory = open(absolute ? "/" : project, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (directory < 0) return -errno;
    char *segment = path + (absolute ? 1 : 0);
    while (*segment) {
        while (*segment == '/') ++segment;
        if (!*segment) break;
        char *slash = strchr(segment, '/');
        if (slash) *slash = 0;
        if (strcmp(segment, ".")) {
            if (strcmp(segment, "..")) {
                if (mkdirat(directory, segment, 0700) < 0 && errno != EEXIST) {
                    error = errno;
                    break;
                }
            }
            int next = openat(directory, segment, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
            if (next < 0) {
                error = errno;
                break;
            }
            if (close(directory) < 0) {
                error = errno;
                close(next);
                break;
            }
            directory = next;
        }
        if (!slash) break;
        segment = slash + 1;
    }
    if (close(directory) < 0 && !error) error = errno;
    return error ? -error : 0;
}

// The generated runner is one source file, so the owned write bound is the generator's
// max_source_bytes budget rather than the retired per-module cap.
int32_t gt_stage_write(int32_t directory, gt_stage_slice name, gt_stage_slice source) {
    char path[PATH_MAX];
    int error = gt_stage_path(name, path, sizeof path, 1);
    if (error) return -error;
    if (source.len < 0 || source.len > GT_SOURCE_LIMIT) return -EINVAL;
    error = gt_stage_writable(directory, path);
    int target = -1;
    char leaf[NAME_MAX + 1];
    if (!error) error = gt_stage_target_open(directory, path, 0, &target, leaf, sizeof leaf);
    if (!error) error = gt_stage_atomic(target, leaf, source);
    if (target >= 0 && target != directory && close(target) < 0 && !error) error = errno;
    return -error;
}

int32_t gt_stage_reset(int32_t directory, gt_stage_slice binary, gt_stage_slice completion) {
    char binary_path[PATH_MAX], completion_path[PATH_MAX];
    int error = gt_stage_path(binary, binary_path, sizeof binary_path, 1);
    if (!error) error = gt_stage_path(completion, completion_path, sizeof completion_path, 1);
    if (!error) error = gt_stage_owned(directory, binary_path);
    if (!error) error = gt_stage_owned(directory, completion_path);
    if (!error) error = gt_stage_nested_regular(directory, binary_path, 1);
    if (!error) error = gt_stage_nested_regular(directory, completion_path, 1);
    if (!error) error = gt_stage_nested_remove(directory, binary_path);
    if (!error) error = gt_stage_nested_remove(directory, completion_path);
    return -error;
}

int32_t gt_stage_completion(int32_t directory, gt_stage_slice path, int32_t expected) {
    if (expected < 0 || expected > 2) return -EINVAL;
    uint8_t *bytes = NULL;
    size_t length = 0;
    char name[PATH_MAX];
    int error = gt_stage_path(path, name, sizeof name, 1);
    if (!error) error = gt_stage_nested_read(directory, name, &bytes, &length, 2);
    if (!error && (length != 2 || bytes[0] != '0' + expected || bytes[1] != '\n')) error = EINVAL;
    free(bytes);
    return -error;
}

// ---------------------------------------------------------------------------
// Workspace cache and sentinel-owned ephemeral roots.
//
// Every persistent artifact (lock, compiler home, compiled binary, completion
// record, coverage scratch) lives under a deterministic directory keyed by the
// canonical project path. Only .goosetest_runner.goose/.build touch the repo,
// and only while goose build runs.

enum {
    GT_WORKSPACE_PATH = 4096,
    GT_EPHEMERAL_SLOTS = 4,
    GT_EPHEMERAL_NAME = 32,
    GT_HASH_HEX = 65,
};
#define GT_EPHEMERAL_SENTINEL "// goosetest:ephemeral-v1\n"
#define GT_EPHEMERAL_TMP ".goosetest_runner.tmp"

typedef struct {
    uint32_t state[8];
    uint64_t bits;
    uint8_t buffer[64];
    size_t used;
} gt_sha256;

static uint32_t gt_rotr(uint32_t value, unsigned shift) {
    return (value >> shift) | (value << (32 - shift));
}

static const uint32_t gt_sha_k[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static void gt_sha_block(gt_sha256 *ctx, const uint8_t *data) {
    uint32_t words[64];
    for (int index = 0; index < 16; ++index) {
        words[index] = ((uint32_t)data[index * 4] << 24) | ((uint32_t)data[index * 4 + 1] << 16)
            | ((uint32_t)data[index * 4 + 2] << 8) | data[index * 4 + 3];
    }
    for (int index = 16; index < 64; ++index) {
        uint32_t first = gt_rotr(words[index - 15], 7) ^ gt_rotr(words[index - 15], 18)
            ^ (words[index - 15] >> 3);
        uint32_t second = gt_rotr(words[index - 2], 17) ^ gt_rotr(words[index - 2], 19)
            ^ (words[index - 2] >> 10);
        words[index] = words[index - 16] + first + words[index - 7] + second;
    }
    uint32_t a = ctx->state[0], b = ctx->state[1], c = ctx->state[2], d = ctx->state[3];
    uint32_t e = ctx->state[4], f = ctx->state[5], g = ctx->state[6], h = ctx->state[7];
    for (int index = 0; index < 64; ++index) {
        uint32_t sum1 = gt_rotr(e, 6) ^ gt_rotr(e, 11) ^ gt_rotr(e, 25);
        uint32_t choose = (e & f) ^ ((~e) & g);
        uint32_t temp1 = h + sum1 + choose + gt_sha_k[index] + words[index];
        uint32_t sum0 = gt_rotr(a, 2) ^ gt_rotr(a, 13) ^ gt_rotr(a, 22);
        uint32_t majority = (a & b) ^ (a & c) ^ (b & c);
        uint32_t temp2 = sum0 + majority;
        h = g;
        g = f;
        f = e;
        e = d + temp1;
        d = c;
        c = b;
        b = a;
        a = temp1 + temp2;
    }
    ctx->state[0] += a;
    ctx->state[1] += b;
    ctx->state[2] += c;
    ctx->state[3] += d;
    ctx->state[4] += e;
    ctx->state[5] += f;
    ctx->state[6] += g;
    ctx->state[7] += h;
}

static void gt_sha_init(gt_sha256 *ctx) {
    static const uint32_t seed[8] = {
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    };
    memcpy(ctx->state, seed, sizeof seed);
    ctx->bits = 0;
    ctx->used = 0;
}

static void gt_sha_update(gt_sha256 *ctx, const uint8_t *data, size_t length) {
    ctx->bits += (uint64_t)length * 8;
    while (length > 0) {
        size_t room = sizeof ctx->buffer - ctx->used;
        size_t take = length < room ? length : room;
        memcpy(ctx->buffer + ctx->used, data, take);
        ctx->used += take;
        data += take;
        length -= take;
        if (ctx->used == sizeof ctx->buffer) {
            gt_sha_block(ctx, ctx->buffer);
            ctx->used = 0;
        }
    }
}

static void gt_sha_final(gt_sha256 *ctx, uint8_t digest[32]) {
    uint64_t bits = ctx->bits;
    uint8_t pad = 0x80;
    gt_sha_update(ctx, &pad, 1);
    uint8_t zero = 0;
    while (ctx->used != 56) gt_sha_update(ctx, &zero, 1);
    uint8_t length[8];
    for (int index = 0; index < 8; ++index) length[index] = (uint8_t)(bits >> (56 - index * 8));
    gt_sha_update(ctx, length, sizeof length);
    for (int index = 0; index < 8; ++index) {
        digest[index * 4] = (uint8_t)(ctx->state[index] >> 24);
        digest[index * 4 + 1] = (uint8_t)(ctx->state[index] >> 16);
        digest[index * 4 + 2] = (uint8_t)(ctx->state[index] >> 8);
        digest[index * 4 + 3] = (uint8_t)ctx->state[index];
    }
}

static void gt_sha_hex(const uint8_t *data, size_t length, char out[GT_HASH_HEX]) {
    static const char digits[] = "0123456789abcdef";
    gt_sha256 ctx;
    uint8_t digest[32];
    gt_sha_init(&ctx);
    gt_sha_update(&ctx, data, length);
    gt_sha_final(&ctx, digest);
    for (int index = 0; index < 32; ++index) {
        out[index * 2] = digits[digest[index] >> 4];
        out[index * 2 + 1] = digits[digest[index] & 15];
    }
    out[64] = 0;
}

static int copy_absolute(gt_stage_slice source, char *out, size_t capacity) {
    if (source.len <= 0 || (uint64_t)source.len >= capacity) return ENAMETOOLONG;
    if (memchr(source.data, 0, (size_t)source.len)) return EINVAL;
    if (source.data[0] != '/') return EINVAL;
    memcpy(out, source.data, (size_t)source.len);
    out[source.len] = 0;
    return 0;
}

static int copy_environment(const char *value, char *out, size_t capacity) {
    if (!value || !*value) return ENOENT;
    size_t length = strlen(value);
    if (length + 1 >= capacity || value[0] != '/') return EINVAL;
    memcpy(out, value, length + 1);
    return 0;
}

// Base resolution is exactly: --cache-root, GOOSETEST_CACHE, XDG_CACHE_HOME/goosetest,
// HOME/.cache/goosetest. Relative or empty bases are rejected, never silently rebased.
static int workspace_base(gt_stage_slice override, char *out, size_t capacity) {
    if (override.len > 0) return copy_absolute(override, out, capacity);
    const char *value = getenv("GOOSETEST_CACHE");
    if (value && *value) return copy_environment(value, out, capacity);
    value = getenv("XDG_CACHE_HOME");
    if (value && *value) {
        char joined[GT_WORKSPACE_PATH];
        size_t length = strlen(value);
        if (length == 0 || value[0] != '/') return EINVAL;
        if (length + sizeof "/goosetest" >= sizeof joined) return ENAMETOOLONG;
        memcpy(joined, value, length);
        memcpy(joined + length, "/goosetest", sizeof "/goosetest");
        memcpy(out, joined, length + sizeof "/goosetest");
        return 0;
    }
    value = getenv("HOME");
    if (value && *value) {
        char joined[GT_WORKSPACE_PATH];
        size_t length = strlen(value);
        if (length == 0 || value[0] != '/') return EINVAL;
        if (length + sizeof "/.cache/goosetest" >= sizeof joined) return ENAMETOOLONG;
        memcpy(joined, value, length);
        memcpy(joined + length, "/.cache/goosetest", sizeof "/.cache/goosetest");
        memcpy(out, joined, length + sizeof "/.cache/goosetest");
        return 0;
    }
    return ENOENT;
}

// Create base components without shelling out. System ancestors such as /tmp may be
// symlinks; the hash directory itself is always opened with O_NOFOLLOW.
static int ensure_base(const char *path) {
    char buffer[GT_WORKSPACE_PATH];
    size_t length = strlen(path);
    if (length + 1 > sizeof buffer) return ENAMETOOLONG;
    memcpy(buffer, path, length + 1);
    while (length > 1 && buffer[length - 1] == '/') buffer[--length] = 0;
    int directory = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (directory < 0) return errno;
    char *segment = buffer + 1;
    for (;;) {
        char *slash = strchr(segment, '/');
        if (slash) *slash = 0;
        if (*segment && strcmp(segment, ".")) {
            if (mkdirat(directory, segment, 0700) < 0 && errno != EEXIST) {
                int error = errno;
                close(directory);
                return error;
            }
            int next = openat(directory, segment, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
            if (next < 0) {
                int error = errno;
                close(directory);
                return error;
            }
            close(directory);
            directory = next;
        }
        if (!slash) break;
        segment = slash + 1;
    }
    close(directory);
    return 0;
}

static int open_owned_directory(int parent, const char *name, int create) {
    if (create && mkdirat(parent, name, 0700) < 0 && errno != EEXIST) return -errno;
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -errno;
    struct stat info;
    if (fstat(fd, &info) < 0) {
        int error = errno;
        close(fd);
        return -error;
    }
    if (!S_ISDIR(info.st_mode)) {
        close(fd);
        return -EINVAL;
    }
    return fd;
}

int32_t gt_stage_workspace(gt_stage_slice project_slice, gt_stage_slice base_slice, gs_rref out) {
    char project[GT_WORKSPACE_PATH], canonical[GT_WORKSPACE_PATH], base[GT_WORKSPACE_PATH];
    int error = gt_stage_path(project_slice, project, sizeof project, 0);
    if (error) return -error;
    if (!realpath(project, canonical)) return -errno;
    error = workspace_base(base_slice, base, sizeof base);
    if (error) return -error;
    size_t base_length = strlen(base);
    while (base_length > 1 && base[base_length - 1] == '/') base[--base_length] = 0;
    error = ensure_base(base);
    if (error) return -error;
    char hash[GT_HASH_HEX];
    gt_sha_hex((const uint8_t *)canonical, strlen(canonical), hash);
    char workspace[GT_WORKSPACE_PATH];
    int written = snprintf(workspace, sizeof workspace, "%s/%s", base, hash);
    if (written < 0 || (size_t)written >= sizeof workspace) return -ENAMETOOLONG;
    int parent = open(base, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (parent < 0) return -errno;
    int directory = open_owned_directory(parent, hash, 1);
    close(parent);
    if (directory < 0) return directory;
    int lock = openat(directory, "lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (lock < 0) {
        error = errno;
    } else {
        struct stat info;
        if (fstat(lock, &info) < 0) {
            error = errno;
        } else if (!S_ISREG(info.st_mode) || info.st_nlink != 1) {
            error = EINVAL;
        } else if (flock(lock, LOCK_EX | LOCK_NB) < 0) {
            error = errno;
        }
    }
    close(directory);
    if (error) {
        if (lock >= 0) close(lock);
        return -error;
    }
    gs_bld_append(out, workspace, (int64_t)strlen(workspace));
    return lock;
}

int32_t gt_stage_prepare_dirs(gt_stage_slice workspace_slice, gt_stage_slice target_slice,
    gt_stage_slice profile_slice, int32_t coverage) {
    char workspace[GT_WORKSPACE_PATH], target[NAME_MAX + 1], profile[64];
    int error = gt_stage_path(workspace_slice, workspace, sizeof workspace, 0);
    if (!error) error = gt_stage_path(target_slice, target, sizeof target, 1);
    if (!error) error = gt_stage_path(profile_slice, profile, sizeof profile, 1);
    if (error) return -error;
    size_t profile_length = strlen(profile);
    if (coverage) {
        if (profile_length + sizeof "-coverage" >= sizeof profile) return -ENAMETOOLONG;
        memcpy(profile + profile_length, "-coverage", sizeof "-coverage");
    }
    int root = open(workspace, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (root < 0) return -errno;
    int target_dir = open_owned_directory(root, target, 1);
    if (target_dir >= 0) close(target_dir);
    else error = target_dir;
    int home = root;
    if (!error) {
        home = open_owned_directory(root, "goose_home", 1);
        if (home < 0) {
            error = home;
            home = root;
        }
    }
    if (!error) {
        int target_home = open_owned_directory(home, target, 1);
        if (target_home < 0) {
            error = target_home;
        } else {
            int profile_home = open_owned_directory(target_home, profile, 1);
            if (profile_home >= 0) close(profile_home);
            else error = profile_home;
            close(target_home);
        }
    }
    if (home != root) close(home);
    close(root);
    return error;
}

static int ephemeral_leaf(gt_stage_slice name, char out[GT_EPHEMERAL_NAME]) {
    if (name.len <= 0 || name.len >= GT_EPHEMERAL_NAME || memchr(name.data, 0, (size_t)name.len))
        return EINVAL;
    memcpy(out, name.data, (size_t)name.len);
    out[name.len] = 0;
    if (!strcmp(out, ".goosetest_runner.goose") || !strcmp(out, ".goosetest_runner.build")) return 0;
    return EINVAL;
}

static int read_head(int fd, uint8_t *out, size_t size) {
    size_t offset = 0;
    int interrupts = 0;
    while (offset < size) {
        ssize_t count = read(fd, out + offset, size - offset);
        if (count < 0) {
            if (errno == EINTR && ++interrupts <= GT_INTERRUPTS) continue;
            return errno;
        }
        if (!count) break;
        offset += (size_t)count;
    }
    return offset == size ? 0 : EINVAL;
}

// Inspect a candidate path without following links. A missing file is acceptable; a symlink,
// hardlink, directory, or regular file without the sentinel is not ours and is never touched.
static int ephemeral_owned(int directory, const char *name) {
    int fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return errno == ENOENT ? 0 : errno;
    struct stat info;
    int error = 0;
    if (fstat(fd, &info) < 0) {
        error = errno;
    } else if (!S_ISREG(info.st_mode) || info.st_nlink != 1) {
        error = EINVAL;
    } else {
        uint8_t head[sizeof(GT_EPHEMERAL_SENTINEL) - 1];
        memset(head, 0, sizeof head);
        error = read_head(fd, head, sizeof head);
        // A short file cannot carry the sentinel; report it as a foreign file rather than a
        // hardlink/special-file cause so the CLI diagnostic stays accurate.
        if (error == EINVAL) error = EEXIST;
        else if (!error && memcmp(head, GT_EPHEMERAL_SENTINEL, sizeof head)) error = EEXIST;
    }
    if (close(fd) < 0 && !error) error = errno;
    return error;
}

// A crash can leave a partial temp file before the sentinel is complete. The name is
// reserved for this writer, so a regular single-link leftover is always reclaimed; a link or
// special file is not ours to remove.
static int ephemeral_reclaim_tmp(int directory) {
    struct stat info;
    if (fstatat(directory, GT_EPHEMERAL_TMP, &info, AT_SYMLINK_NOFOLLOW) < 0) {
        return errno == ENOENT ? 0 : errno;
    }
    if (!S_ISREG(info.st_mode) || info.st_nlink != 1) return EEXIST;
    if (unlinkat(directory, GT_EPHEMERAL_TMP, 0) < 0 && errno != ENOENT) return errno;
    return 0;
}

static struct {
    int fd;
    char name[GT_EPHEMERAL_NAME];
} ephemeral_active[GT_EPHEMERAL_SLOTS] = {
    {-1, {0}}, {-1, {0}}, {-1, {0}}, {-1, {0}},
};

// --keep-generated owns the files after the build, so neither the signal path nor an
// explicit cleanup may remove them while the flag is in effect for this run.
static int ephemeral_keep;

static void ephemeral_cleanup_all(void) {
    if (ephemeral_keep) return;
    int saved = errno;
    for (int index = 0; index < GT_EPHEMERAL_SLOTS; ++index) {
        if (ephemeral_active[index].fd >= 0) {
            unlinkat(ephemeral_active[index].fd, ephemeral_active[index].name, 0);
        }
    }
    errno = saved;
}

static int ephemeral_handler_installed;
static struct sigaction ephemeral_previous_int;
static struct sigaction ephemeral_previous_term;

// The handler is async-signal-safe: unlinkat and sigaction/raise only. It restores the prior
// disposition and re-raises so the CLI's normal cancellation status still reaches the shell.
static void ephemeral_signal(int number) {
    int saved = errno;
    ephemeral_cleanup_all();
    if (number == SIGINT) {
        sigaction(SIGINT, &ephemeral_previous_int, NULL);
    } else if (number == SIGTERM) {
        sigaction(SIGTERM, &ephemeral_previous_term, NULL);
    }
    raise(number);
    errno = saved;
}

static void ephemeral_install_handlers(void) {
    if (ephemeral_handler_installed) return;
    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_handler = ephemeral_signal;
    sigemptyset(&action.sa_mask);
    action.sa_flags = 0;
    if (sigaction(SIGINT, &action, &ephemeral_previous_int) == 0
        && sigaction(SIGTERM, &action, &ephemeral_previous_term) == 0) {
        ephemeral_handler_installed = 1;
    }
}

// Consecutive targets rewrite the same ephemeral names, so a new registration replaces every
// existing entry for that name instead of consuming another slot.
static int ephemeral_register(int directory, const char *name) {
    int copy = dup(directory);
    if (copy < 0) return errno;
    fcntl(copy, F_SETFD, FD_CLOEXEC);
    int slot = -1;
    for (int index = 0; index < GT_EPHEMERAL_SLOTS; ++index) {
        if (ephemeral_active[index].fd >= 0 && !strcmp(ephemeral_active[index].name, name)) {
            close(ephemeral_active[index].fd);
            ephemeral_active[index].fd = -1;
            ephemeral_active[index].name[0] = 0;
            if (slot < 0) slot = index;
        } else if (ephemeral_active[index].fd < 0 && slot < 0) {
            slot = index;
        }
    }
    if (slot < 0) {
        close(copy);
        return EMFILE;
    }
    ephemeral_active[slot].fd = copy;
    strcpy(ephemeral_active[slot].name, name);
    return 0;
}

static void ephemeral_unregister(const char *name) {
    for (int index = 0; index < GT_EPHEMERAL_SLOTS; ++index) {
        if (ephemeral_active[index].fd >= 0 && !strcmp(ephemeral_active[index].name, name)) {
            close(ephemeral_active[index].fd);
            ephemeral_active[index].fd = -1;
            ephemeral_active[index].name[0] = 0;
        }
    }
}

void gt_stage_ephemeral_cleanup(void) {
    ephemeral_cleanup_all();
}

// The CLI calls this once it knows the run retains its ephemeral pair.
void gt_stage_ephemeral_keep(void) {
    ephemeral_keep = 1;
}

int32_t gt_stage_write_ephemeral(int32_t project, gt_stage_slice name_slice, gt_stage_slice source) {
    char name[GT_EPHEMERAL_NAME];
    int error = ephemeral_leaf(name_slice, name);
    if (error) return -error;
    if (source.len < (int64_t)(sizeof(GT_EPHEMERAL_SENTINEL) - 1)
        || memcmp(source.data, GT_EPHEMERAL_SENTINEL, sizeof(GT_EPHEMERAL_SENTINEL) - 1)) {
        return -EINVAL;
    }
    error = ephemeral_owned(project, name);
    if (!error) {
        // A crash may leave our own temp file behind; reclaim it before the exclusive create.
        error = ephemeral_reclaim_tmp(project);
    }
    if (!error) {
        int fd = openat(project, GT_EPHEMERAL_TMP,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) {
            error = errno;
        } else {
            error = write_bytes(fd, source);
            if (!error && fsync(fd) < 0) error = errno;
            if (close(fd) < 0 && !error) error = errno;
            if (!error && renameat(project, GT_EPHEMERAL_TMP, project, name) < 0) error = errno;
            if (error) unlinkat(project, GT_EPHEMERAL_TMP, 0);
        }
    }
    if (!error) {
        ephemeral_install_handlers();
        error = ephemeral_register(project, name);
    }
    return error ? -error : 0;
}

int32_t gt_stage_unlink_ephemeral(int32_t project, gt_stage_slice name_slice) {
    char name[GT_EPHEMERAL_NAME];
    int error = ephemeral_leaf(name_slice, name);
    if (error) return -error;
    error = ephemeral_owned(project, name);
    if (error) return -error;
    struct stat info;
    if (fstatat(project, name, &info, AT_SYMLINK_NOFOLLOW) < 0) {
        if (errno != ENOENT) return -errno;
        ephemeral_unregister(name);
        return 0;
    }
    if (unlinkat(project, name, 0) < 0) return -errno;
    ephemeral_unregister(name);
    return 0;
}

int32_t gt_stage_reset_file(int32_t directory, gt_stage_slice name_slice) {
    char name[NAME_MAX + 1];
    int error = gt_stage_path(name_slice, name, sizeof name, 1);
    if (error) return -error;
    struct stat info;
    if (fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) < 0) {
        return errno == ENOENT ? 0 : -errno;
    }
    if (!S_ISREG(info.st_mode) || info.st_nlink != 1) return -EINVAL;
    return unlinkat(directory, name, 0) < 0 ? -errno : 0;
}

int32_t gt_stage_completion_file(gt_stage_slice path_slice, int32_t expected) {
    if (expected < 0 || expected > 2) return -EINVAL;
    char path[GT_WORKSPACE_PATH];
    if (path_slice.len <= 0 || (uint64_t)path_slice.len >= sizeof path) return -ENAMETOOLONG;
    if (memchr(path_slice.data, 0, (size_t)path_slice.len)) return -EINVAL;
    memcpy(path, path_slice.data, (size_t)path_slice.len);
    path[path_slice.len] = 0;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return -errno;
    struct stat info;
    int error = 0;
    if (fstat(fd, &info) < 0) {
        error = errno;
    } else if (!S_ISREG(info.st_mode) || info.st_nlink != 1) {
        error = EINVAL;
    } else {
        uint8_t bytes[3];
        size_t offset = 0;
        int interrupts = 0;
        for (;;) {
            ssize_t count = read(fd, bytes + offset, sizeof bytes - offset);
            if (count < 0) {
                if (errno == EINTR && ++interrupts <= GT_INTERRUPTS) continue;
                error = errno;
                break;
            }
            if (!count) break;
            offset += (size_t)count;
            if (offset == sizeof bytes) break;
        }
        if (!error && (offset != 2 || bytes[0] != '0' + expected || bytes[1] != '\n')) error = EINVAL;
    }
    if (close(fd) < 0 && !error) error = errno;
    return error ? -error : 0;
}
