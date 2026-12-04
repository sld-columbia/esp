/*
 * Copyright (c) 2011-2026 Columbia University, System Level Design Group
 * SPDX-License-Identifier: Apache-2.0
 */

#include <sys/ioctl.h>
#include <sys/types.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <stdbool.h>
#include <assert.h>
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>

#include <pthread.h>

#include <contig_alloc.h>
#include <contig.h>

#define CONTIG_ALLOC_DEV "/dev/contig_alloc"
#define PFX              "libcontig: "

#define likely(cond)   __builtin_expect(!!(cond), 1)
#define unlikely(cond) __builtin_expect(!!(cond), 0)

#define min(x, y)                      \
    ({                                 \
        typeof(x) _min1 = (x);         \
        typeof(y) _min2 = (y);         \
        (void)(&_min1 == &_min2);      \
        _min1 < _min2 ? _min1 : _min2; \
    })

static int fd = -1;
static unsigned long chunk_log;
static unsigned long chunk_size;
static unsigned long chunk_mask;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static int contig_init(void)
{
    int rc = 0;

    pthread_mutex_lock(&lock);
    if (fd < 0) {
        int new_fd = open(CONTIG_ALLOC_DEV, O_RDWR);
        if (new_fd < 0) { rc = -1; }
        else if (ioctl(new_fd, CONTIG_IOC_CHUNK_LOG, &chunk_log) < 0 ||
                 chunk_log >= sizeof(chunk_size) * CHAR_BIT) {
            close(new_fd);
            rc = -1;
        }
        else {
            chunk_size = 1UL << chunk_log;
            chunk_mask = ~(chunk_size - 1);
            fd         = new_fd;
        }
    }
    pthread_mutex_unlock(&lock);
    return rc;
}

/* Length of the mapping of a buffer: all its chunks */
static size_t contig_map_len(const struct contig_alloc_req *req)
{
    return (size_t)req->n * chunk_size;
}

static void *contig_do_alloc(const struct contig_alloc_params *params, unsigned long size,
                             contig_handle_t *handle)
{
    struct contig_alloc_req *req;
    int flags = PROT_READ | PROT_WRITE;
    int err;

    if (unlikely(contig_init())) return NULL;
    req = calloc(1, sizeof(*req));
    if (unlikely(req == NULL)) return NULL;
    if (!size || (size - 1) / chunk_size >= UINT_MAX || size > SIZE_MAX - (chunk_size - 1)) {
        errno = EINVAL;
        goto err_arr;
    }
    req->n_max = 1 + (size - 1) / chunk_size;

    req->arr = calloc(req->n_max, sizeof(*req->arr));
    if (unlikely(req->arr == NULL)) goto err_arr;

    req->size   = size;
    req->params = *params;

    if (ioctl(fd, CONTIG_IOC_ALLOC, req) < 0) goto err_ioctl;

    req->mm = mmap(NULL, contig_map_len(req), flags, MAP_SHARED, fd, req->arr[0]);
    if (req->mm == MAP_FAILED) goto err_mmap;

    *handle = (contig_handle_t)req;
    return req->mm;

err_mmap:
    /* Nothing is mapped: only the allocation made by the kernel is released */
    err = errno;
    if (ioctl(fd, CONTIG_IOC_FREE, &req->khandle))
        fprintf(stderr, PFX "error: %s: cannot free unmapped buffer\n", __func__);
    errno = err;
err_ioctl:
    free(req->arr);
err_arr:
    free(req);
    return NULL;
}

void *contig_alloc(unsigned long size, contig_handle_t *handle)
{
    /* Default policy is get chunks in order */
    struct contig_alloc_params params = {
        .policy             = CONTIG_ALLOC_PREFERRED,
        .pol.first.ddr_node = 0,
    };

    return contig_do_alloc(&params, size, handle);
}

void *contig_alloc_policy(struct contig_alloc_params params, unsigned long size,
                          contig_handle_t *handle)
{
    return contig_do_alloc(&params, size, handle);
}

void contig_free(contig_handle_t handle)
{
    struct contig_alloc_req *req = (struct contig_alloc_req *)handle;

    assert(req);
    if (unlikely(contig_init())) {
        fprintf(stderr, PFX "error: %s: cannot init contig\n", __func__);
        abort();
    }
    /*
     * Unmap all the chunks first: the mapping pins the buffer in the kernel,
     * which recycles the chunks only when they are both unmapped and freed.
     */
    if (munmap(req->mm, contig_map_len(req))) {
        fprintf(stderr, PFX "error: %s: munmap failed for %p\n", __func__, req->mm);
        perror(NULL);
    }
    if (ioctl(fd, CONTIG_IOC_FREE, &req->khandle)) {
        fprintf(stderr, PFX "error: %s: cannot free handle %p\n", __func__, handle);
        perror(NULL);
        abort();
    }
    free(req->arr);
    free(req);
}

contig_khandle_t contig_to_khandle(contig_handle_t handle)
{
    struct contig_alloc_req *req = (struct contig_alloc_req *)handle;

    assert(req);
    return req->khandle;
}

int contig_to_most_allocated(contig_handle_t handle)
{
    struct contig_alloc_req *req = (struct contig_alloc_req *)handle;

    assert(req);
    return req->most_allocated;
}

static inline unsigned long chunk_nr(unsigned long offset)
{
    return (offset & chunk_mask) >> chunk_log;
}

static void contig_copy(contig_handle_t handle, unsigned long offset, void *vaddr,
                        unsigned long size, bool to_contig)
{
    struct contig_alloc_req *req = (struct contig_alloc_req *)handle;
    uint8_t *curr;
    uint8_t *fr;

    assert(req);
    if (unlikely(contig_init())) {
        fprintf(stderr, PFX "error: %s: cannot init contig\n", __func__);
        abort();
    }

    if (offset + size > req->n * chunk_size) {
        fprintf(stderr, PFX "error: %s: out of bounds (offset 0x%lx + size %ld)\n", __func__,
                offset, size);
        abort();
    }

    curr = req->mm;
    curr += offset;
    fr = vaddr;

    if (to_contig) memcpy(curr, fr, size);
    else
        memcpy(fr, curr, size);
}

void contig_copy_to(contig_handle_t handle, unsigned long offset, void *from, unsigned long size)
{
    contig_copy(handle, offset, from, size, true);
}

void contig_copy_from(void *to, contig_handle_t handle, unsigned long offset, unsigned long size)
{
    contig_copy(handle, offset, to, size, false);
}
