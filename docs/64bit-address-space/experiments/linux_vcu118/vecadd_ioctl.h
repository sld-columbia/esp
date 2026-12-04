/* Included by the private RV64 qualification init after the register tests. */
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <contig.h>
#include <vecadd_rtl.h>

static int load_module(const char *file, const char *parameters)
{
    int fd = open(file, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return err(file);
    int loaded = syscall(SYS_finit_module, fd, parameters, 0) == 0;
    if (!loaded) err(file);
    if (close(fd)) return err("close module");
    return loaded;
}

static uint32_t pattern(unsigned bank, unsigned mode, unsigned i)
{
    return bank ? 0x23650000U + (mode << 12) + 5 * i : 0x81070000U + 3 * i;
}

static int check_output(volatile uint32_t *const buf[], unsigned selected, unsigned mode)
{
    for (unsigned b = 0; b < 2; b++) {
        for (unsigned i = 0; i < WORDS; i++) {
            uint32_t want = pattern(b, mode, i);
            if (b == selected && i >= 2 * VEC_N && i < 3 * VEC_N)
                want = pattern(b, mode, i - 2 * VEC_N) + pattern(b, mode, i - VEC_N);
            uint32_t got = io_get(buf[b], 4 * i);
            if (got != want) {
                dprintf(1, "VEC48 ioctl mismatch bank=%u word=%u got=%08x want=%08x\n", b, i, got,
                        want);
                return 0;
            }
        }
    }
    return 1;
}

#ifdef ESP_TEST_TABLE_BASE
/* A fresh /dev/kmsg cursor for each ioctl associates the actual driver DMA
 * handle and first device entry with exactly one submitted job. */
static int table_witness(int kmsg, uint64_t data, int probe)
{
    char record[8192];
    unsigned count = 0;
    ssize_t len;
    while ((len = read(kmsg, record, sizeof(record) - 1)) > 0) {
        record[len]       = '\0';
        const char *match = strstr(record, probe ? "ESP_DMA_TABLE_ALLOC " : "ESP_DMA_TABLE ");
        if (!match) continue;
        uint64_t table, entry;
        unsigned entries;
        if (probe) {
            if (sscanf(match, "ESP_DMA_TABLE_ALLOC base=%" SCNx64 " entries=%u", &table,
                       &entries) != 2 ||
                table != ESP_TEST_TABLE_BASE || !entries || entries > POOL_BYTES / sizeof(uint64_t))
                return 0;
        }
        else {
            if (sscanf(match, "ESP_DMA_TABLE base=%" SCNx64 " entry0=%" SCNx64 " entries=%u",
                       &table, &entry, &entries) != 3 ||
                table != ESP_TEST_TABLE_BASE || entry != data || entries != 1) {
                dprintf(1, "VEC48 unexpected driver table witness: %s", match);
                return 0;
            }
            dprintf(1, "VEC48 table=0x%012" PRIx64 " entry0=0x%012" PRIx64 " entries=%u\n", table,
                    entry, entries);
        }
        count++;
    }
    if (len < 0 && errno != EAGAIN) return err("read /dev/kmsg");
    if (count != 1) dprintf(1, "VEC48 expected one driver table witness, got %u\n", count);
    return count == 1;
}
#endif

static int flush_driver_caches(int acc)
{
    struct vecadd_rtl_access job = {0};
    job.esp.coherence            = ACC_COH_NONE;
    return ioctl(acc, ESP_IOC_FLUSH, &job) == 0 || err("ESP_IOC_FLUSH");
}

static int ioctl_jobs(int acc, int mem, int kmsg, long page)
{
    const uint64_t data[]        = {UINT64_C(0xa2000000), UINT64_C(0x8000a2000000)};
    contig_handle_t handles[2]   = {NULL, NULL};
    volatile uint32_t *mapped[2] = {NULL, NULL}, *physical[2] = {NULL, NULL};
    uint32_t saved[2][WORDS];
    int ok = 0;
#ifdef ESP_TEST_TABLE_BASE
    /* The driver owns the active table from probe to remove. Only inspect its bytes.
     * Its bit-47 twin belongs exclusively to PID 1 for this qualification boot. */
    const uint64_t guard_pa  = ESP_TEST_TABLE_BASE ^ ADDR47;
    volatile uint64_t *table = mmap(NULL, page, PROT_READ, MAP_SHARED, mem, ESP_TEST_TABLE_BASE);
    volatile uint64_t *guard = map_word(mem, guard_pa, page);
    uint64_t saved_guard     = 0;
    if (table == MAP_FAILED || !guard) goto cleanup;
    saved_guard = rd(guard);
#endif
    for (unsigned b = 0; b < 2; b++) {
        /* Exactly one chunk exists in each pool and both handles stay live. */
        struct contig_alloc_params policy = {.policy             = CONTIG_ALLOC_PREFERRED,
                                             .pol.first.ddr_node = (int)b};
        mapped[b]                         = contig_alloc_policy(policy, WORDS * 4, &handles[b]);
        if (!mapped[b] || contig_to_most_allocated(handles[b]) != (int)b) goto cleanup;
        physical[b] = (volatile uint32_t *)map_word(mem, data[b], page);
        if (!physical[b]) goto cleanup;
        for (unsigned i = 0; i < WORDS; i++)
            saved[b][i] = io_get(physical[b], i * 4);
    }
    ok = 1;
    for (unsigned mode = 0; ok && mode <= ACC_COH_FULL; mode++) {
        /* High first exercises the transition back to a low data address. */
        for (int bank = 1; ok && bank >= 0; bank--) {
            for (unsigned b = 0; b < 2; b++)
                for (unsigned i = 0; i < WORDS; i++)
                    io_put(mapped[b], i * 4, pattern(b, mode, i));
            struct vecadd_rtl_access job = {0};
            job.esp.contig               = contig_to_khandle(handles[bank]);
            job.esp.run                  = 1;
            job.esp.coherence            = mode;
            job.esp.footprint            = WORDS * 4;
            job.esp.alloc_policy         = CONTIG_ALLOC_PREFERRED;
            job.esp.ddr_node             = bank;
            job.vector_size = job.chunk_size = VEC_N;
#ifdef ESP_TEST_TABLE_BASE
            wr(guard, data[1 - bank]);
            if (!flush_driver_caches(acc) || rd(guard) != data[1 - bank]) {
                ok = 0;
                break;
            }
            if (lseek(kmsg, 0, SEEK_END) == -1) {
                ok = err("seek /dev/kmsg");
                break;
            }
#else
            (void)kmsg;
#endif
            if (ioctl(acc, VECADD_RTL_IOC_ACCESS, &job) < 0) {
                err("VECADD_RTL_IOC_ACCESS");
                /* Hardware quiescence is unknown. Keep both allocations live. */
                dprintf(1, "ESP_LINUX_PA48_IOCTL_FAIL\n");
                for (;;)
                    pause();
            }
            ok = check_output(mapped, bank, mode);
#ifdef ESP_TEST_TABLE_BASE
            ok = table_witness(kmsg, data[bank], 0) && ok;
#endif
            if (ok) ok = flush_driver_caches(acc) && check_output(physical, bank, mode);
#ifdef ESP_TEST_TABLE_BASE
            if (ok) {
                uint64_t actual_pte = le64toh(rd(table));
                uint64_t twin_pte   = le64toh(rd(guard));
                ok                  = actual_pte == data[bank] && twin_pte == data[1 - bank];
                dprintf(1,
                        "VEC48 PTE mode=%u data=0x%012" PRIx64 " actual=0x%012" PRIx64
                        " twin=0x%012" PRIx64 " %s\n",
                        mode, data[bank], actual_pte, twin_pte, ok ? "PASS" : "FAIL");
            }
#endif
            dprintf(1, "VEC48 ioctl mode=%u data=0x%012" PRIx64 " sum=%08x %s\n", mode, data[bank],
                    io_get(mapped[bank], 2 * VEC_N * 4), ok ? "PASS" : "FAIL");
        }
    }
    for (unsigned b = 0; b < 2; b++)
        for (unsigned i = 0; i < WORDS; i++)
            io_put(physical[b], i * 4, saved[b][i]);
#ifdef ESP_TEST_TABLE_BASE
    wr(guard, saved_guard);
#endif
    if (!flush_driver_caches(acc)) ok = 0;
#ifdef ESP_TEST_TABLE_BASE
    if (rd(guard) != saved_guard) ok = 0;
#endif
    for (unsigned b = 0; b < 2; b++)
        for (unsigned i = 0; i < WORDS; i++)
            if (io_get(physical[b], i * 4) != saved[b][i]) ok = 0;
cleanup:
#ifdef ESP_TEST_TABLE_BASE
    if (table != MAP_FAILED && munmap((void *)table, page)) ok = 0;
    if (!unmap_word(guard, page)) ok = 0;
#endif
    for (unsigned b = 0; b < 2; b++) {
        if (!unmap_word((volatile uint64_t *)physical[b], page)) ok = 0;
        if (handles[b]) contig_free(handles[b]);
    }

    return ok;
}

static int ioctl_test(void)
{
    const char settings[] =
        "line_bytes=16 l2_sets=512 l2_ways=4 llc_sets=1024 llc_ways=16 llc_banks=1 rtl_cache=1"
#ifdef ESP_TEST_TABLE_BASE
        " dyndbg=+p"
#endif
        ;
    int kmsg = -1;
#ifdef ESP_TEST_TABLE_BASE
    kmsg = open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (kmsg < 0 || lseek(kmsg, 0, SEEK_END) < 0) return err("open /dev/kmsg cursor");
#endif
    if (!load_module(
            "/board/contig_alloc.ko",
            "nddr=2 start=0xa2000000,0x8000a2000000 size=0x100000,0x100000 chunk_log=20") ||
        !load_module("/board/esp_cache.ko", "") ||
        !load_module("/board/esp_private_cache.ko", "") ||
        !load_module("/board/esp.ko", settings) || !load_module("/board/vecadd_rtl.ko", ""))
        return 0;
#ifdef ESP_TEST_TABLE_BASE
    if (!table_witness(kmsg, 0, 1)) return 0;
#endif
    int mem = open("/dev/mem", O_RDWR | O_SYNC | O_CLOEXEC);
    int acc = open("/dev/vecadd_rtl.0", O_RDWR | O_CLOEXEC);
    int ok  = acc >= 0 && mem >= 0 && ioctl_jobs(acc, mem, kmsg, sysconf(_SC_PAGESIZE));
    if (acc >= 0 && close(acc)) ok = 0;
    if (mem >= 0 && close(mem)) ok = 0;
    if (kmsg >= 0 && close(kmsg)) ok = 0;
    return ok;
}
