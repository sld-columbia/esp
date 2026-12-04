/* /init: supervised bit-47 DDR alias test for ESP PA48 on VCU118 (private initramfs only).
 * Build: riscv64-unknown-linux-gnu-gcc -static -O2 -Wall -Wextra -Werror -o init init.c */
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#include <endian.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <unistd.h>

#if !defined(__riscv) || __riscv_xlen != 64 || !defined(__linux__)
    #error "RV64 Linux only"
#endif
#define PA_LO 0x0000a0400000ULL /* inside accelerator_reserved buffer@a0200000 */
#define PA_HI 0x8000a0400000ULL /* inside buffer@800080000000 */
#define PAT_A 0xa5a5a5a55a5a5a5aULL
#define PAT_B 0x0123456789abcdefULL
#define PAT_C 0xc3c3c3c33c3c3c3cULL /* positive-control pattern */
#define DT    "/sys/firmware/devicetree/base"
#define RM    DT "/reserved-memory"
_Static_assert(sizeof(off_t) == 8 && sizeof(void *) == 8, "64-bit off_t and pointers");
_Static_assert((PA_LO ^ PA_HI) == (1ULL << 47), "addresses differ in exactly bit 47");
_Static_assert(!(PA_LO & 7) && !(PA_HI & 7), "8-byte aligned words");
_Static_assert(PA_LO >= 0xa0200000ULL && PA_LO + 8 <= 0xc0000000ULL, "low word in pool");
_Static_assert(PA_HI >= 0x800080000000ULL && PA_HI + 8 <= 0x8000c0000000ULL, "high word in pool");
_Static_assert(PAT_A != PAT_B && PAT_A != PAT_C && PAT_B != PAT_C, "distinct patterns");

static const unsigned char cells2[4] = {0, 0, 0, 2};
static const char compat[]           = "eth,ariane-bare-dev"; /* sizeof includes the NUL */

static int err(const char *what)
{
    dprintf(1, "init: ERROR %s: %s (errno %d)\n", what, strerror(errno), errno);
    return 0;
}
static inline void fence(void) { __asm__ __volatile__("fence iorw, iorw" ::: "memory"); }
static inline void wr(volatile uint64_t *p, uint64_t v)
{
    fence();
    *p = v;
    fence();
}
static inline uint64_t rd(volatile uint64_t *p)
{
    fence();
    uint64_t v = *p;
    fence();
    return v;
}

/* 1 only if the live-DT property holds exactly len bytes equal to want (len 0 = empty flag). */
static int prop_is(const char *path, const void *want, size_t len)
{
    unsigned char buf[64];
    size_t n  = 0;
    ssize_t r = 0;
    int fd    = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return err(path);
    while (n < sizeof buf && (r = read(fd, buf + n, sizeof buf - n)) > 0)
        n += (size_t)r;
    if (r < 0) err(path);
    if (close(fd) < 0) return err(path);
    if (r < 0 || n != len || memcmp(buf, want, len)) {
        dprintf(1, "init: DT gate mismatch: %s (%zu bytes, want %zu)\n", path, n, len);
        return 0;
    }
    return 1;
}
#ifdef ESP_TEST_TABLE_BASE
    #define POOL_BYTES 0x10000ULL
static int table_gate(void)
{
    const uint64_t base  = ESP_TEST_TABLE_BASE;
    const uint64_t guard = base ^ (1ULL << 47);
    char path[192];
    uint32_t reg[4]      = {htobe32(base >> 32), htobe32((uint32_t)base), 0, htobe32(POOL_BYTES)};
    uint32_t guard_reg[] = {htobe32(guard >> 32), htobe32((uint32_t)guard), 0, htobe32(POOL_BYTES)};
    snprintf(path, sizeof(path), RM "/sg-table-guard@%" PRIx64 "/reg", guard);
    if (!prop_is(path, guard_reg, sizeof(guard_reg))) return 0;
    snprintf(path, sizeof(path), RM "/sg-table-guard@%" PRIx64 "/no-map", guard);
    if (!prop_is(path, "", 0)) return 0;
    uint32_t phandle;
    snprintf(path, sizeof(path), RM "/sg-table@%" PRIx64 "/reg", base);
    if (!prop_is(path, reg, sizeof(reg))) return 0;
    snprintf(path, sizeof(path), RM "/sg-table@%" PRIx64 "/no-map", base);
    if (!prop_is(path, "", 0)) return 0;
    snprintf(path, sizeof(path), RM "/sg-table@%" PRIx64 "/compatible", base);
    if (!prop_is(path, "shared-dma-pool", sizeof("shared-dma-pool"))) return 0;
    snprintf(path, sizeof(path), RM "/sg-table@%" PRIx64 "/phandle", base);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return err(path);
    ssize_t len = read(fd, &phandle, sizeof(phandle));
    if (close(fd) || len != sizeof(phandle) || !phandle) return 0;
    return prop_is(DT "/soc/vecadd_rtl@60010000/memory-region", &phandle, sizeof(phandle)) &&
        prop_is(DT "/soc/vecadd_rtl@60010000/memory-region-names", "sg-table", sizeof("sg-table"));
}
#endif
static int dt_gate(void)
{
    uint32_t lo_size = 0x1fe00000, hi_size = 0x40000000;
#ifdef ESP_TEST_TABLE_BASE
    lo_size -= POOL_BYTES;
    hi_size -= POOL_BYTES;
    if (!table_gate()) return 0;
#endif
    uint32_t reg_lo[] = {0, htobe32(0xa0200000), 0, htobe32(lo_size)};
    uint32_t reg_hi[] = {htobe32(0x8000), htobe32(0x80000000), 0, htobe32(hi_size)};
    return prop_is(DT "/compatible", compat, sizeof compat) &
        prop_is(RM "/#address-cells", cells2, 4) & prop_is(RM "/#size-cells", cells2, 4) &
        prop_is(RM "/buffer@a0200000/no-map", "", 0) &
        prop_is(RM "/buffer@a0200000/reg", reg_lo, 16) &
        prop_is(RM "/buffer@800080000000/no-map", "", 0) &
        prop_is(RM "/buffer@800080000000/reg", reg_hi, 16);
}
static int mnt(const char *type, const char *dir)
{
    if (mkdir(dir, 0755) < 0 && errno != EEXIST) return err(dir);
    if (mount(type, dir, type, 0, NULL) < 0 && errno != EBUSY) return err(dir);
    return 1;
}
static volatile uint64_t *map_word(int fd, uint64_t pa, uint64_t pg)
{
    void *m = mmap(NULL, pg, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)(pa & ~(pg - 1)));
    if (m == MAP_FAILED) {
        err("mmap /dev/mem");
        return NULL;
    }
    return (volatile uint64_t *)((char *)m + (pa & (pg - 1)));
}
static int unmap_word(volatile uint64_t *p, uint64_t pg)
{
    if (p && munmap((void *)((uintptr_t)p & ~(uintptr_t)(pg - 1)), pg) < 0) return err("munmap");
    return 1;
}
/* Write both words (order selectable), read back low/high then high/low, compare full words. */
static int phase(const char *name, volatile uint64_t *lo, volatile uint64_t *hi, uint64_t vlo,
                 uint64_t vhi, int hi_first)
{
    if (hi_first) {
        wr(hi, vhi);
        wr(lo, vlo);
    }
    else {
        wr(lo, vlo);
        wr(hi, vhi);
    }
    uint64_t l1 = rd(lo), h1 = rd(hi), h2 = rd(hi), l2 = rd(lo);
    int ok = l1 == vlo && h1 == vhi && h2 == vhi && l2 == vlo;
    dprintf(
        1, "init: %s PA 0x%012" PRIx64 " wrote %016" PRIx64 " read %016" PRIx64 "/%016" PRIx64 "\n",
        name, (uint64_t)PA_LO, vlo, l1, l2);
    dprintf(1,
            "init: %s PA 0x%012" PRIx64 " wrote %016" PRIx64 " read %016" PRIx64 "/%016" PRIx64
            " %s\n",
            name, (uint64_t)PA_HI, vhi, h1, h2, ok ? "ok" : "MISMATCH");
    return ok;
}
static int run(void)
{
    uint64_t pg           = (uint64_t)sysconf(_SC_PAGESIZE);
    volatile uint64_t *lo = NULL, *hi = NULL, *lo2 = NULL;
    if (!pg || pg > 65536 || (pg & (pg - 1))) {
        dprintf(1, "Invalid Linux page size\n");
        return 0;
    }
    int ok = 0, fd = open("/dev/mem", O_RDWR | O_SYNC | O_CLOEXEC);
    if (fd < 0) return err("/dev/mem");
    lo  = map_word(fd, PA_LO, pg);
    hi  = map_word(fd, PA_HI, pg);
    lo2 = map_word(fd, PA_LO, pg); /* deliberate true alias: positive control */
    if (lo && hi && lo2) {
        uint64_t olo = rd(lo), ohi = rd(hi);
        dprintf(1,
                "init: saved PA 0x%012" PRIx64 "=%016" PRIx64 " PA 0x%012" PRIx64 "=%016" PRIx64
                "\n",
                (uint64_t)PA_LO, olo, (uint64_t)PA_HI, ohi);
        /* Positive control: a write through a known alias must be seen at the low word. */
        wr(lo, PAT_A);
        wr(lo2, PAT_C);
        uint64_t c = rd(lo);
        ok         = c == PAT_C;
        dprintf(1, "init: control known-alias PA 0x%012" PRIx64 " read %016" PRIx64 " %s\n",
                (uint64_t)PA_LO, c, ok ? "ok (alias detected)" : "MISMATCH");
        /* Negative control / test: bit-47 words must hold independent values, both ways. */
        ok &= phase("phase1 A/B", lo, hi, PAT_A, PAT_B, 0);
        ok &= phase("phase2 B/A", lo, hi, PAT_B, PAT_A, 1);
        wr(lo, olo);
        wr(hi, ohi);
        uint64_t rlo = rd(lo), rhi = rd(hi);
        int rok = rlo == olo && rhi == ohi;
        dprintf(1,
                "init: restore PA 0x%012" PRIx64 "=%016" PRIx64 " PA 0x%012" PRIx64 "=%016" PRIx64
                " %s\n",
                (uint64_t)PA_LO, rlo, (uint64_t)PA_HI, rhi, rok ? "ok" : "MISMATCH");
        ok &= rok;
    }
    ok &= unmap_word(lo, pg) & unmap_word(hi, pg) & unmap_word(lo2, pg);
    if (close(fd) < 0) ok = err("close /dev/mem");
    return ok;
}
#ifdef ESP_TEST_VECADD
    #include "vecadd_direct.h"
    #include "vecadd_ioctl.h"
#endif

int main(void)
{
    struct utsname u;
    pid_t pid = getpid();
    int ok    = uname(&u) == 0 || err("uname");
    if (ok) dprintf(1, "init: %s %s %s %s\n", u.sysname, u.release, u.version, u.machine);
    if (pid != 1) {
        dprintf(1, "init: pid %d is not PID1, no writes\nESP_LINUX_PA48_FAIL\n", (int)pid);
        return 1;
    }
    dprintf(1, "init: PID1 ready\n");
    ok = ok && !strcmp(u.machine, "riscv64");
    ok = ok && (mnt("devtmpfs", "/dev") & mnt("sysfs", "/sys") & mnt("proc", "/proc"));
    ok = ok && dt_gate();
    if (ok) dprintf(1, "init: gates passed (PID1, riscv64, live DT), starting bit-47 test\n");
    ok = ok && run();
    dprintf(1, ok ? "ESP_LINUX_PA48_PASS\n" : "ESP_LINUX_PA48_FAIL\n");
#ifdef ESP_TEST_VECADD
    ok = ok && vec_test();
    dprintf(1, ok ? "ESP_LINUX_PA48_VECADD_PASS\n" : "ESP_LINUX_PA48_VECADD_FAIL\n");
    if (ok) {
        ok = ioctl_test();
        dprintf(1, ok ? "ESP_LINUX_PA48_IOCTL_PASS\n" : "ESP_LINUX_PA48_IOCTL_FAIL\n");
    }
    else
        dprintf(1, "ESP_LINUX_PA48_IOCTL_NOT_RUN\n");
#endif
    for (;;)
        pause();
}
