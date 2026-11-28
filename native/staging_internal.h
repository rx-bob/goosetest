// Internal bounded path helpers shared by the staging adapter.
#ifndef GT_STAGING_INTERNAL_H
#define GT_STAGING_INTERNAL_H
#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { const uint8_t *data; int64_t len; } gt_stage_slice;
enum { GT_INTERRUPTS = 16 };
#endif
