/* Coherent PA48 qualification using the accelerator and cache registers. */
#include <time.h>

/* These page-aligned words are inside the two no-map regions validated by dt_gate(). */
#define ACC_ADDR     UINT64_C(0x60010000)
#define L2_ADDR      UINT64_C(0x6000d000)
#define LLC_ADDR     UINT64_C(0x6000e000)
#define ADDR47       (UINT64_C(1) << 47)
#define REG_CMD      0x00
#define REG_STATUS   0x04
#define REG_PT_LOW   0x0c
#define REG_PT_COUNT 0x10
#define REG_PT_SHIFT 0x14
#define REG_PT_MAX   0x18
#define REG_PT_HIGH  0x1c
#define REG_COH      0x20
#define REG_SRC      0x28
#define REG_DST      0x2c
#define REG_N        0x40
#define REG_CHUNK    0x44
enum { VEC_N = 4, WORDS = 3 * VEC_N + 1 };

static int device_gate(const char *node, const char *compatible, uint64_t base, uint32_t length)
{
    char path[192];
    uint32_t reg[4] = {0, __builtin_bswap32((uint32_t)base), 0, __builtin_bswap32(length)};
    snprintf(path, sizeof path, "%s/soc/%s/reg", DT, node);
    if (!prop_is(path, reg, sizeof reg)) return 0;
    snprintf(path, sizeof path, "%s/soc/%s/compatible", DT, node);
    return prop_is(path, compatible, strlen(compatible) + 1);
}

static void io_put(volatile uint32_t *dev, unsigned offset, uint32_t v)
{
    fence();
    dev[offset / 4] = v;
    fence();
}

static uint32_t io_get(volatile uint32_t *dev, unsigned offset)
{
    fence();
    uint32_t val = dev[offset / 4];
    fence();
    return val;
}

static int wait_bits(volatile uint32_t *dev, unsigned mask, unsigned expected, unsigned *last)
{
    struct timespec start, now;
    if (clock_gettime(CLOCK_MONOTONIC, &start)) return err("clock_gettime");
    do {
        *last = io_get(dev, REG_STATUS);
        if ((*last & mask) == expected) return 1;
        if (clock_gettime(CLOCK_MONOTONIC, &now)) return err("clock_gettime");
    } while (now.tv_sec - start.tv_sec < 15);
    dprintf(1, "VEC48 timeout mask=%x wanted=%x status=%x\n", mask, expected, *last);
    return 0;
}

static int soc_flush(volatile uint32_t *dev)
{
    unsigned status = 0;
    if (io_get(dev, REG_CMD) != 0 || !wait_bits(dev, 1, 0, &status)) return 0;
    io_put(dev, REG_CMD, 2);
    if (!wait_bits(dev, 1, 1, &status)) return 0;
    io_put(dev, REG_CMD, 0);
    return wait_bits(dev, 1, 0, &status);
}

static uint32_t input(unsigned low, unsigned mode, unsigned i)
{
    return low ? 0x9a300000U + 11 * i : 0x18500000U + (mode << 12) + 7 * i;
}

static int vec_case(int mem, uint64_t pg, volatile uint32_t *acc, volatile uint32_t *l2,
                    volatile uint32_t *llc, unsigned mode, unsigned alias)
{
    uint64_t table            = UINT64_C(0xa0600000) + (mode << 20),
             data             = UINT64_C(0xa1000000) + (mode << 20);
    volatile uint64_t *tp[2]  = {NULL, NULL};
    volatile uint32_t *buf[2] = {NULL, NULL};
    uint64_t saved_pt[2];
    uint32_t saved[2][WORDS];
    uint32_t first[2] = {0, 0}, status = 0;
    int ok = 0, saved_ok = 0, quiescent = 1, restored = 0;
    for (unsigned b = 0; b < 2; ++b) {
        tp[b]  = map_word(mem, table | (b ? ADDR47 : 0), pg);
        buf[b] = (volatile uint32_t *)map_word(mem, data | (b ? ADDR47 : 0), pg);
        if (!tp[b] || !buf[b]) goto finish;
    }
    if (io_get(acc, REG_STATUS) != 0) goto finish;
    for (unsigned b = 0; b < 2; ++b) {
        saved_pt[b] = rd(tp[b]);
        for (unsigned i = 0; i < WORDS; ++i)
            saved[b][i] = io_get(buf[b], i * 4);
    }
    saved_ok = 1;
    for (unsigned b = 0; b < 2; ++b) {
        wr(tp[b], data | (b ? ADDR47 : 0));
        for (unsigned i = 0; i < WORDS; ++i)
            io_put(buf[b], i * 4, input(!b, mode, i));
    }
    for (unsigned b = 0; b < 2; ++b) {
        if (rd(tp[b]) != (data | (b ? ADDR47 : 0))) goto finish;
        for (unsigned i = 0; i < WORDS; ++i)
            if (io_get(buf[b], i * 4) != input(!b, mode, i)) goto finish;
    }
    io_put(acc, REG_PT_HIGH, alias ? 0 : 0x8000);
    io_put(acc, REG_PT_LOW, table);
    io_put(acc, REG_PT_COUNT, 1);
    io_put(acc, REG_PT_SHIFT, 20);
    io_put(acc, REG_COH, mode);
    io_put(acc, REG_SRC, 0);
    io_put(acc, REG_DST, 0);
    io_put(acc, REG_N, VEC_N);
    io_put(acc, REG_CHUNK, VEC_N);
    if ((mode < 2 && !soc_flush(l2)) || (mode == 0 && !soc_flush(llc))) goto finish;
    quiescent = 0;
    io_put(acc, REG_CMD, 1);
    if (!wait_bits(acc, 6, 2, &status) || status != 2) {
        dprintf(1, "VEC48 terminal failure mode=%u alias=%u status=%x\n", mode, alias, status);
        if ((status & 4) && !(status & 1)) {
            io_put(acc, REG_CMD, 0);
            quiescent = wait_bits(acc, 7, 0, &status);
        }
        goto finish;
    }
    ok = 1;
    for (unsigned b = 0; b < 2; ++b) {
        for (unsigned i = 0; i < WORDS; ++i) {
            uint32_t expected = input(!b, mode, i);
            if (b == !alias && i >= 2 * VEC_N && i < 3 * VEC_N)
                expected = input(!b, mode, i - 2 * VEC_N) + input(!b, mode, i - VEC_N);
            uint32_t actual = io_get(buf[b], i * 4);
            if (i == 2 * VEC_N) first[b] = actual;
            if (actual != expected) {
                dprintf(
                    1,
                    "VEC48 mismatch mode=%u alias=%u bank=%u word=%u actual=%08x expected=%08x\n",
                    mode, alias, b, i, actual, expected);
                ok = 0;
            }
        }
    }
    io_put(acc, REG_CMD, 0);
    quiescent = wait_bits(acc, 7, 0, &status);
    /* Preserve the first post-DONE CPU observation above. Then force private and shared
     * writeback/invalidation before checking both DDR windows again. */
    if (ok && quiescent) {
        ok = soc_flush(l2) && soc_flush(llc);
        for (unsigned b = 0; ok && b < 2; ++b) {
            if (rd(tp[b]) != (data | (b ? ADDR47 : 0))) ok = 0;
            for (unsigned i = 0; i < WORDS; ++i) {
                uint32_t expected = input(!b, mode, i);
                if (b == !alias && i >= 2 * VEC_N && i < 3 * VEC_N)
                    expected = input(!b, mode, i - 2 * VEC_N) + input(!b, mode, i - VEC_N);
                if (io_get(buf[b], i * 4) != expected) ok = 0;
            }
        }
        dprintf(1, "VEC48 refetch mode=%u alias=%u %s\n", mode, alias, ok ? "PASS" : "FAIL");
    }
finish:
    if (saved_ok && quiescent) {
        restored = 1;
        for (unsigned b = 0; b < 2; ++b) {
            wr(tp[b], saved_pt[b]);
            for (unsigned i = 0; i < WORDS; ++i)
                io_put(buf[b], i * 4, saved[b][i]);
        }
        for (unsigned b = 0; b < 2; ++b) {
            if (rd(tp[b]) != saved_pt[b]) restored = 0;
            for (unsigned i = 0; i < WORDS; ++i)
                if (io_get(buf[b], i * 4) != saved[b][i]) restored = 0;
        }
    }
    ok = ok && quiescent && restored;
    for (unsigned b = 0; b < 2; ++b) {
        if (!unmap_word(tp[b], pg)) ok = 0;
        if (!unmap_word((volatile uint64_t *)buf[b], pg)) ok = 0;
    }
    dprintf(1,
            "VEC48 mode=%u alias=%u pt=0x%" PRIx64 " data_high=0x%" PRIx64
            " low_out=%08x high_out=%08x restored=%d %s\n",
            mode, alias, table | (alias ? 0 : ADDR47), data | ADDR47, first[0], first[1], restored,
            ok ? "PASS" : "FAIL");
    return ok;
}

static int vec_test(void)
{
    uint32_t width = __builtin_bswap32(48), entry = __builtin_bswap32(8);
    if (!device_gate("vecadd_rtl@60010000", "sld,vecadd_rtl", ACC_ADDR, 0x200) ||
        !device_gate("l2cache0@6000d000", "sld,l2_cache", L2_ADDR, 0x100) ||
        !device_gate("llccache0@6000e000", "sld,llc_cache", LLC_ADDR, 0x100) ||
        !prop_is(DT "/soc/vecadd_rtl@60010000/sld,dma-address-bits", &width, 4) ||
        !prop_is(DT "/soc/vecadd_rtl@60010000/sld,sg-entry-bytes", &entry, 4))
        return 0;
    long page = sysconf(_SC_PAGESIZE);
    if (page < 4096 || (page & (page - 1)) || (ACC_ADDR % page) || (L2_ADDR % page) ||
        (LLC_ADDR % page))
        return 0;
    int mem = open("/dev/mem", O_RDWR | O_SYNC | O_CLOEXEC);
    if (mem < 0) return err("open /dev/mem");
    volatile uint32_t *acc = (volatile uint32_t *)map_word(mem, ACC_ADDR, page);
    volatile uint32_t *l2  = (volatile uint32_t *)map_word(mem, L2_ADDR, page);
    volatile uint32_t *llc = (volatile uint32_t *)map_word(mem, LLC_ADDR, page);
    int ok                 = acc && l2 && llc && io_get(acc, REG_PT_MAX) > 0;
    for (unsigned mode = 0; ok && mode <= 3; ++mode)
        ok = vec_case(mem, page, acc, l2, llc, mode, 0);
    if (ok) ok = vec_case(mem, page, acc, l2, llc, 0, 1);
    if (!unmap_word((volatile uint64_t *)acc, page)) ok = 0;
    if (!unmap_word((volatile uint64_t *)l2, page)) ok = 0;
    if (!unmap_word((volatile uint64_t *)llc, page)) ok = 0;
    if (close(mem)) ok = 0;
    return ok;
}
