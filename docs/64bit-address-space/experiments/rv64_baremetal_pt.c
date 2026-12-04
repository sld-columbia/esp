/* Copyright (c) 2026 Columbia University, System Level Design Group
 * SPDX-License-Identifier: Apache-2.0
 *
 * Linux/RV64 software test of the linked bare-metal page-table publisher.
 * Map test-owned pages at addresses differing in bit 32 and capture MMIO in
 * an array. The accelerator itself is exercised by the separate RTL tests.
 */
#include <unistd.h>
#include <stdio.h>
#include <sys/mman.h>
#include <stdint.h>
#include <string.h>
#include <esp_probe.h>

static unsigned regs[32];
static unsigned checks;
static uintptr_t *table_at(uintptr_t addr)
{
    void *p = mmap((void *)addr, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    return p == (void *)addr ? p : NULL;
}
static int check(struct esp_device *dev, uintptr_t *p, unsigned n, unsigned shift, int rc,
                 uint32_t lo, uint32_t hi)
{
    int result;
    memset(regs, 0xa5, sizeof(regs));
    result = esp_set_ptable(dev, p, n, shift);
    ++checks;
    if (result != rc || regs[PT_ADDRESS_REG / 4] != lo || regs[PT_ADDRESS_EXTENDED_REG / 4] != hi) {
        printf("FAIL case %u rc=%d pt=%x/%x\n", checks, result, regs[PT_ADDRESS_EXTENDED_REG / 4],
               regs[PT_ADDRESS_REG / 4]);
        return 1;
    }
    return 0;
}
int main(void)
{
    static const uint32_t init = 0xa5a5a5a5;
    uintptr_t *lo              = table_at(0x21000000UL);
    uintptr_t *hi              = table_at(0x121000000UL);
    struct esp_device dev = {.addr = (uintptr_t)regs, .dma_address_bits = 48, .sg_entry_bytes = 8};
    unsigned failures     = 0;
    if (!lo || !hi) return 2;
    hi[0] = lo[0] = 0x8000a2403000ULL;
    failures += check(&dev, hi, 1, 12, 0, 0x21000000, 1);
    failures += check(&dev, lo, 1, 12, 0, 0x21000000, 0);
    hi[0] = (1ULL << 48) - 4096;
    failures += check(&dev, hi, 1, 12, 0, 0x21000000, 1);
    hi[0] += 8;
    failures += check(&dev, hi, 1, 12, -1, init, init);
    hi[0] = 1ULL << 48;
    failures += check(&dev, hi, 1, 12, -1, init, init);
    hi[0] = 0x800000000001ULL;
    failures += check(&dev, hi, 1, 12, -1, init, init);
    failures += check(&dev, NULL, 1, 12, -1, init, init);
    failures += check(&dev, hi, 0, 12, -1, init, init);
    failures += check(&dev, hi, 1, 32, -1, init, init);
    dev.sg_entry_bytes = 4;
    failures += check(&dev, lo, 1, 12, -1, init, init);
    dev.sg_entry_bytes = dev.dma_address_bits = 0;
    lo[0]                                     = 0x10000;
    failures += check(&dev, lo, 1, 12, 0, 0x21000000, init);
    failures += check(&dev, hi, 1, 12, -1, init, init);
    lo[1] = 1ULL << 32;
    failures += check(&dev, lo, 2, 12, -1, init, init);
    printf("RV64 bare-metal SG register and address-range checks: %u cases, %u failures\n", checks,
           failures);
    return failures != 0;
}
