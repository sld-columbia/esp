/*
 * Copyright (c) 2011-2026 Columbia University, System Level Design Group
 * SPDX-License-Identifier: Apache-2.0
 */

/*
 * esp.c
 * Accelerator-independent Linux module to manage an ESP accelerator.
 * The module requires these flags when it is installed:
 * - line_bytes
 * - l2_sets
 * - l2_ways
 * - llc_sets
 * - llc_ways
 * - llc_banks
 */

#include <linux/platform_device.h>
#include <linux/of_device.h>
#include <linux/of_platform.h>
#include <linux/of_irq.h>
#include <linux/of_reserved_mem.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/pagemap.h>
#include <linux/fs.h>
#include <linux/mm.h>
#include <linux/ioctl.h>
#include <linux/string.h>
#include <linux/delay.h>
#include <linux/of.h>

#include <asm/uaccess.h>

#include <esp.h>

/*
 * PA48 engines are only supported on RV64. Chunks must come from a reserved
 * region that the device sees at the same address as the CPU (identity map).
 */
#if defined(CONFIG_RISCV) && defined(CONFIG_64BIT)
    #include <linux/dma-direct.h>
    #define ESP_PA48_SUPPORTED 1
#else
    #define ESP_PA48_SUPPORTED 0
#endif

#define PFX             "esp: "
#define ESP_MAX_DEVICES 64
static DEFINE_MUTEX(esp_devices_lock);
static LIST_HEAD(esp_devices);

/* These are overwritten whith insmod flags */
static unsigned long cache_line_bytes = 16;
module_param_named(line_bytes, cache_line_bytes, ulong, S_IRUGO);
static unsigned long cache_l2_sets = 512;
module_param_named(l2_sets, cache_l2_sets, ulong, S_IRUGO);
static unsigned long cache_l2_ways = 4;
module_param_named(l2_ways, cache_l2_ways, ulong, S_IRUGO);
static unsigned long cache_llc_sets = 1024;
module_param_named(llc_sets, cache_llc_sets, ulong, S_IRUGO);
static unsigned long cache_llc_ways = 16;
module_param_named(llc_ways, cache_llc_ways, ulong, S_IRUGO);
static unsigned long cache_llc_banks = 1;
module_param_named(llc_banks, cache_llc_banks, ulong, S_IRUGO);
static unsigned long rtl_cache = 1;
module_param(rtl_cache, ulong, S_IRUGO);

/* These are overwritten when the module initializes based on input flags */
static size_t cache_l2_size       = 32768;
static size_t cache_llc_bank_size = 262144;
static size_t cache_llc_size      = 262144;

struct esp_status esp_status;

/* True if [addr, addr + size) is not empty, does not wrap and fits in @bits address bits */
static bool esp_dma_range_ok(u64 addr, u64 size, unsigned int bits)
{
    u64 last = addr + size - 1;

    if (!size || last < addr) return false;
    return !(last >> bits);
}

#if ESP_PA48_SUPPORTED
/* Reserved data chunks are described by CPU PFN in the existing allocator ABI.
 * This profile supports an identity DMA bus with no IOMMU or restricted
 * DMA window. Only the coherent table comes from the device's DMA API.
 */
static bool esp_dma_direct(struct esp_device *esp)
{
    struct device_node *np;
    if (esp->pdev->iommu_group) return false;

    for (np = of_get_parent(esp->pdev->of_node); np; np = of_get_next_parent(np)) {
        int len = 0;
        if (of_find_property(np, "dma-ranges", &len) && len) {
            of_node_put(np);
            return false;
        }
    }
    return true;
}

/*
 * The whole chunk must fit the engine and the DMA mask of the device, be
 * aligned to an RV64 DMA word and visible at its CPU physical address.
 */
static bool esp_chunk_dma_ok(struct esp_device *esp, u64 addr, u64 size)
{
    u64 last = addr + size - 1;

    if (!esp_dma_range_ok(addr, size, ESP_DMA_BITS_PA48)) return false;
    if (addr & (ESP_SG_ENTRY_BYTES_PA48 - 1)) return false;
    if (last & ~dma_get_mask(esp->pdev)) return false;

    return (u64)phys_to_dma(esp->pdev, (phys_addr_t)addr) == addr &&
        (u64)phys_to_dma(esp->pdev, (phys_addr_t)last) == last;
}
#else
static bool esp_dma_direct(struct esp_device *esp) { return false; }
static bool esp_chunk_dma_ok(struct esp_device *esp, u64 addr, u64 size) { return false; }
#endif

/*
 * Validate the chunks of @contig against the address width of a PA48 engine and
 * copy them to the device-owned page table. Called with esp->lock held, after
 * esp_disarm(): the table is never rewritten while a job may be in flight.
 */
static int esp_pt_load(struct esp_device *esp, const struct contig_desc *contig)
{
    unsigned long shift = contig_chunk_size_log;
    unsigned int n      = contig->n;
    unsigned int i;

    if (!esp->pt) return 0;

    if (!n || n > esp->pt_entries || shift < 3 || shift > 31) return -EINVAL;

    for (i = 0; i < n; i++) {
        u64 addr = contig->arr[i];

        if (!esp_chunk_dma_ok(esp, addr, 1ULL << shift)) {
            dev_dbg(esp->pdev, "chunk %u at 0x%llx is not addressable\n", i, addr);
            return -EINVAL;
        }
    }

    for (i = 0; i < n; i++)
        esp->pt[i] = cpu_to_le64((u64)contig->arr[i]);
    for (; i < esp->pt_entries; i++)
        esp->pt[i] = 0;
    dma_wmb();

    return 0;
}

/*
 * Invalidate both kinds of staged configuration before reprogramming.
 * A running job may still use the shared per-device table.
 */
static int esp_disarm(struct esp_device *esp)
{
    struct contig_desc *staged;
    unsigned long flags;

    spin_lock_irqsave(&esp->job_lock, flags);
    if (esp->busy) {
        spin_unlock_irqrestore(&esp->job_lock, flags);
        return -EBUSY;
    }
    esp->armed       = false;
    esp->last_handle = NULL;
    staged           = esp->cfg_contig;
    esp->cfg_contig  = NULL;
    spin_unlock_irqrestore(&esp->job_lock, flags);

    if (staged) contig_desc_put(staged);
    return 0;
}

/*
 * The registers and page table now describe @contig. The device mutex
 * serializes configuration and RUN. An async job takes its own reference.
 */
static void esp_arm(struct esp_device *esp, struct contig_desc *contig)
{
    esp->cfg_contig = contig;
    esp->armed      = true;
}

/*
 * Read an optional single-cell DMA capability. A property that is present but
 * malformed is an error: it must not be mistaken for a legacy engine.
 */
static int esp_dt_read_cap(struct esp_device *esp, struct device_node *np, const char *name,
                           u32 *val, bool *present)
{
    struct property *prop = of_find_property(np, name, NULL);

    *present = prop != NULL;
    if (!prop) return 0;

    if (prop->length != sizeof(u32) || of_property_read_u32(np, name, val)) {
        dev_err(esp->pdev, "malformed property %s\n", name);
        return -EINVAL;
    }
    return 0;
}

/* Read the DMA capabilities from the device tree and allocate the page table */
static int esp_pt_init(struct esp_device *esp, struct device_node *np)
{
    u32 bits = 0, bytes = 0;
    bool has_bits, has_bytes;
    size_t size;
    int rc;

    rc = esp_dt_read_cap(esp, np, ESP_DMA_PROP_ADDRESS_BITS, &bits, &has_bits);
    if (rc) return rc;
    rc = esp_dt_read_cap(esp, np, ESP_DMA_PROP_SG_ENTRY_BYTES, &bytes, &has_bytes);
    if (rc) return rc;

    /* Legacy engine: 32-bit page table address, page table owned by contig_alloc */
    if (!has_bits && !has_bytes) return 0;

    if (has_bits != has_bytes) {
        dev_err(esp->pdev, "incomplete DMA capabilities: %s and %s go together\n",
                ESP_DMA_PROP_ADDRESS_BITS, ESP_DMA_PROP_SG_ENTRY_BYTES);
        return -EINVAL;
    }

    if (!ESP_PA48_SUPPORTED || bits != ESP_DMA_BITS_PA48 || bytes != ESP_SG_ENTRY_BYTES_PA48) {
        dev_err(esp->pdev, "unsupported DMA capabilities: %u address bits, %u-byte entries\n", bits,
                bytes);
        return -EINVAL;
    }

    /*
     * PA48 relies on the job tracking of native engines: the device-owned page
     * table must not be rewritten under a running job. Third-party accelerators
     * keep the legacy flow, which cannot guarantee that.
     */
    if (esp->third_party) {
        dev_err(esp->pdev, "PA48 DMA is not supported for third-party accelerators\n");
        return -EOPNOTSUPP;
    }

    if (!esp_dma_direct(esp)) {
        dev_err(esp->pdev, "PA48 DMA needs a direct bus: an IOMMU is not supported\n");
        return -EOPNOTSUPP;
    }

    rc = dma_set_mask_and_coherent(esp->pdev, DMA_BIT_MASK(ESP_DMA_BITS_PA48));
    if (rc) {
        dev_err(esp->pdev, "cannot set %d-bit DMA mask\n", ESP_DMA_BITS_PA48);
        return rc;
    }

    esp->pa48       = true;
    esp->pt_entries = ioread32be(esp->iomem + PT_NCHUNK_MAX_REG);

    /* No page table needed if memory is not accessed (PT_NCHUNK_MAX == 0) */
    if (!esp->pt_entries) return 0;

    size = (size_t)esp->pt_entries * sizeof(*esp->pt);
    if (of_find_property(np, "memory-region", NULL) ||
        of_find_property(np, "memory-region-names", NULL)) {
        rc = of_property_match_string(np, "memory-region-names", "sg-table");
        if (rc < 0) return -EINVAL;
        rc = of_reserved_mem_device_init_by_idx(esp->pdev, np, rc);
        if (rc) return rc;
        esp->pt_pool = true;
    }
    esp->pt = dma_alloc_coherent(esp->pdev, size, &esp->pt_dma, GFP_KERNEL);
    if (!esp->pt) {
        dev_err(esp->pdev, "cannot allocate page table (%u entries)\n", esp->pt_entries);
        rc = -ENOMEM;
        goto out_pool;
    }

    /* dma_alloc_coherent supplies a device address, including for no-map pools
     * whose CPU mapping cannot be passed to virt_to_phys().
     */
    if (!esp_dma_range_ok(esp->pt_dma, size, ESP_DMA_BITS_PA48) ||
        !IS_ALIGNED(esp->pt_dma, sizeof(*esp->pt))) {
        dev_err(esp->pdev, "DMA page table exceeds engine range or alignment\n");
        dma_free_coherent(esp->pdev, size, esp->pt, esp->pt_dma);
        esp->pt = NULL;
        rc      = -ERANGE;
        goto out_pool;
    }
    dev_dbg(esp->pdev, "ESP_DMA_TABLE_ALLOC base=%pad entries=%u\n", &esp->pt_dma, esp->pt_entries);
    return 0;

out_pool:
    if (esp->pt_pool) {
        of_reserved_mem_device_release(esp->pdev);
        esp->pt_pool = false;
    }
    return rc;
}

/* Release the page table. Only when no job can be reading it. */
static void esp_pt_free(struct esp_device *esp)
{
    if (!esp->pt) return;

    dma_free_coherent(esp->pdev, (size_t)esp->pt_entries * sizeof(*esp->pt), esp->pt, esp->pt_dma);
    esp->pt = NULL;
    if (esp->pt_pool) {
        of_reserved_mem_device_release(esp->pdev);
        esp->pt_pool = false;
    }
}

/*
 * Native engines. Check whether the job in flight has terminated (done or
 * error) and, if so, acknowledge it, wake its waiter and drop its reference to
 * the buffer. Called from the IRQ handler: must not sleep.
 *
 * Nothing happens unless a job is in flight: an interrupt of another device on
 * the shared line, or a terminal status left over from a previous job, neither
 * ends a job nor wakes anybody. A job is started only once the status is clear
 * (esp_start()), so a terminal status seen while busy belongs to that job. The
 * waiter is woken under job_lock: the completion cannot be rearmed for the
 * next job in between.
 */
static bool esp_job_poll(struct esp_device *esp)
{
    struct contig_desc *contig;
    unsigned long flags;
    u32 status;

    spin_lock_irqsave(&esp->job_lock, flags);

    if (!esp->busy) {
        spin_unlock_irqrestore(&esp->job_lock, flags);
        return false;
    }

    status = ioread32be(esp->iomem + STATUS_REG);
    /* printk(KERN_INFO "IRQ: %08x\n", status); */

    if (!(status & (STATUS_MASK_ERR | STATUS_MASK_DONE))) {
        spin_unlock_irqrestore(&esp->job_lock, flags);
        return false;
    }

    iowrite32be(0, esp->iomem + CMD_REG);
    if (status & STATUS_MASK_ERR) esp->err = -1;
    contig          = esp->job_contig;
    esp->job_contig = NULL;
    esp->busy       = false;
    complete_all(&esp->completion);
    spin_unlock_irqrestore(&esp->job_lock, flags);

    /* Does not sleep: the buffer, if freed meanwhile, is recycled by a workqueue */
    if (contig) contig_desc_put(contig);
    return true;
}

/*
 * Third-party accelerators: legacy semantics, no job tracking. The interrupt
 * is ours whenever the accelerator does not report that it is busy.
 */
static irqreturn_t esp_third_party_irq(struct esp_device *esp)
{
    u32 status = ioread32be(esp->iomem + THIRD_PARTY_STATUS_REG);

    if (status & THIRD_PARTY_STATUS_MASK_BUSY) return IRQ_NONE;

    iowrite32be(0, esp->iomem + CMD_REG);
    complete_all(&esp->completion);
    return IRQ_HANDLED;
}

static irqreturn_t esp_irq(int irq, void *dev)
{
    struct esp_device *esp = dev;

    if (esp->third_party) return esp_third_party_irq(esp);

    return esp_job_poll(esp) ? IRQ_HANDLED : IRQ_NONE;
}

static int esp_flush(unsigned int coherence)
{
    int rc = 0;
    if (coherence < ACC_COH_RECALL) rc |= esp_private_cache_flush();

    if (coherence < ACC_COH_LLC) rc |= esp_cache_flush();

    return rc;
}

/* The cdev has its own VFS lifetime. A file may remain open across driver
 * unbind and rebind; each ioctl acquires the exact live device by cdev.
 */
static struct esp_device *esp_get_device(struct cdev *cdev)
{
    struct esp_device *esp;

    mutex_lock(&esp_devices_lock);
    list_for_each_entry(esp, &esp_devices, list)
    {
        if (esp->cdev == cdev) {
            kref_get(&esp->io_refs);
            mutex_unlock(&esp_devices_lock);
            return esp;
        }
    }
    mutex_unlock(&esp_devices_lock);
    return NULL;
}

static void esp_io_drained(struct kref *ref)
{
    struct esp_device *esp = container_of(ref, struct esp_device, io_refs);
    complete(&esp->io_drained);
}

void esp_status_init(void)
{

    int i;

    cache_l2_size = cache_l2_sets * cache_l2_ways * cache_line_bytes;

    if (rtl_cache) {
        cache_llc_size      = cache_llc_sets * cache_llc_ways * cache_line_bytes;
        cache_llc_bank_size = cache_llc_sets * cache_llc_ways * cache_line_bytes / cache_llc_banks;
    }
    else {
        cache_llc_size      = cache_llc_sets * cache_llc_ways * cache_line_bytes * cache_llc_banks;
        cache_llc_bank_size = cache_llc_sets * cache_llc_ways * cache_line_bytes;
    }

    mutex_init(&esp_status.lock);
    esp_status.active_acc_cnt   = 0;
    esp_status.active_footprint = 0;
    for (i = 0; i < cache_llc_banks; i++)
        esp_status.active_footprint_split[i] = 0;
}

static void esp_runtime_config(struct esp_device *esp)
{
    unsigned int footprint, footprint_llc_threshold;
    // Update number of active accelerators
    esp_status.active_acc_cnt += 1;

    if (esp->coherence == ACC_COH_FULL) {

        esp_status.active_acc_cnt_full++;

        return;
    }

    if (esp->coherence == ACC_COH_AUTO) {

        // Evaluate footprint
        if (esp->alloc_policy == CONTIG_ALLOC_PREFERRED ||
            esp->alloc_policy == CONTIG_ALLOC_LEAST_LOADED) {

            footprint = esp_status.active_footprint_split[esp->ddr_node] + esp->footprint;
            footprint_llc_threshold = cache_llc_bank_size;
        }
        else { // CONTIG_ALLOC_BALANCED

            footprint = esp_status.active_footprint + esp->footprint;
            ;
            footprint_llc_threshold = cache_llc_size;
        }

        // Cache coherence choice
        if (esp->footprint < cache_l2_size) {
            if (esp->reuse_factor > 1) {
                esp->coherence = ACC_COH_FULL;
                esp_status.active_acc_cnt_full++;
            }
            else {
                esp->coherence = ACC_COH_RECALL;
            }
        }
        else if (esp->footprint < cache_llc_bank_size) {
            esp->coherence = ACC_COH_RECALL;
        }
        else {
            esp->coherence = ACC_COH_NONE;
        }
    }

    // Update footprint
    if (esp->coherence != ACC_COH_NONE) {

        esp_status.active_footprint += esp->footprint;

        if (esp->alloc_policy == CONTIG_ALLOC_PREFERRED ||
            esp->alloc_policy == CONTIG_ALLOC_LEAST_LOADED) {

            esp_status.active_footprint_split[esp->ddr_node] += esp->footprint;
        }
        else { // CONTIG_ALLOC_BALANCED

            int i;
            for (i = 0; i < cache_llc_banks; i++) {
                esp_status.active_footprint_split[i] += (esp->footprint / cache_llc_banks);
            }
        }
    }

    return;
}

static void esp_transfer(struct esp_device *esp, const struct contig_desc *contig)
{
    if (esp->pa48) {
        if (esp->pt)
            dev_dbg(esp->pdev, "ESP_DMA_TABLE base=%pad entry0=0x%016llx entries=%u\n",
                    &esp->pt_dma, (unsigned long long)le64_to_cpu(esp->pt[0]), contig->n);
        /* The MSBs are staged; writing the LSBs commits the page table address */
        iowrite32be(upper_32_bits(esp->pt_dma), esp->iomem + PT_ADDRESS_EXTENDED_REG);
        iowrite32be(lower_32_bits(esp->pt_dma), esp->iomem + PT_ADDRESS_REG);
    }
    else {
        iowrite32be(contig->arr_dma_addr, esp->iomem + PT_ADDRESS_REG);
    }
    iowrite32be(contig_chunk_size_log, esp->iomem + PT_SHIFT_REG);
    iowrite32be(contig->n, esp->iomem + PT_NCHUNK_REG);
    iowrite32be(esp->coherence, esp->iomem + COHERENCE_REG);
    iowrite32be(0x0, esp->iomem + SRC_OFFSET_REG);
    iowrite32be(0x0, esp->iomem + DST_OFFSET_REG);
}

/*
 * True once the engine reports no terminal status. A status left over from a
 * previous job must clear before MMIO configuration writes are accepted.
 * Called with the device mutex held.
 */
static int esp_wait_idle(struct esp_device *esp)
{
    unsigned int i;
    for (i = 0; i < 100; i++) {
        if (!(ioread32be(esp->iomem + STATUS_REG) &
              (STATUS_MASK_RUN | STATUS_MASK_DONE | STATUS_MASK_ERR)))
            return 0;
        usleep_range(5, 20);
    }
    return -EBUSY;
}

/*
 * Called under the device mutex. Hold the allocation until the corresponding
 * terminal IRQ, including when an interruptible ioctl waiter exits early.
 */
static int esp_start(struct esp_device *esp, struct contig_desc *contig)
{
    unsigned long flags;
    int rc;

    rc = esp_wait_idle(esp);
    if (rc) return rc;
    spin_lock_irqsave(&esp->job_lock, flags);
    if (!esp->armed || !contig) {
        /* Nothing staged, or the device is being reconfigured */
        rc = -EINVAL;
    }
    else if (esp->busy) {
        rc = -EBUSY;
    }
    else {
        contig_desc_hold(contig);
        esp->job_contig = contig;
        esp->err        = 0;
        reinit_completion(&esp->completion);
        esp->busy = true;
        iowrite32be(0x1, esp->iomem + CMD_REG);
    }
    spin_unlock_irqrestore(&esp->job_lock, flags);

    return rc;
}

/* Third-party accelerators: legacy start, no job tracking */
static void esp_third_party_run(struct esp_device *esp) { iowrite32be(0x1, esp->iomem + CMD_REG); }

static int esp_wait(struct esp_device *esp)
{
    /* Interrupt */
    int wait;

    wait = wait_for_completion_interruptible(&esp->completion);
    if (wait < 0) return -EINTR;
    if (esp->err) {
        pr_info(PFX "Error occured\n");
        return -1;
    }

    return 0;
}

static void esp_update_status(struct esp_device *esp)
{
    if (esp->coherence == ACC_COH_FULL) esp_status.active_acc_cnt_full--;

    // Update number of active accelerators
    esp_status.active_acc_cnt -= 1;

    // Update footprints
    if (esp->coherence != ACC_COH_NONE) {

        esp_status.active_footprint -= esp->footprint;

        if (esp->alloc_policy == CONTIG_ALLOC_PREFERRED ||
            esp->alloc_policy == CONTIG_ALLOC_LEAST_LOADED) {

            esp_status.active_footprint_split[esp->ddr_node] -= esp->footprint;
        }
        else {

            int i;
            for (i = 0; i < cache_llc_banks; i++) {
                esp_status.active_footprint_split[i] -= (esp->footprint / cache_llc_banks);
            }
        }
    }
}

static bool esp_xfer_input_ok(struct esp_device *esp, const struct contig_desc *contig)
{
    unsigned nchunk_max = ioread32be(esp->iomem + PT_NCHUNK_MAX_REG);
    unsigned long shift = contig_chunk_size_log;
    unsigned int i;

    /* No check needed if memory is not accessed (PT_NCHUNK_MAX == 0) */
    if (!nchunk_max) return true;

    if (!contig->n || contig->n > nchunk_max) return false;

    /* PA48 engines: chunks are checked when the device-owned page table is loaded */
    if (esp->pa48) return true;

    /* Legacy engines: the page table and every chunk must be below 4GB */
    if (shift >= ESP_DMA_BITS_LEGACY) return false;

    if (!esp_dma_range_ok(contig->arr_dma_addr, (u64)contig->n * sizeof(*contig->arr),
                          ESP_DMA_BITS_LEGACY))
        return false;

    for (i = 0; i < contig->n; i++)
        if (!esp_dma_range_ok(contig->arr[i], 1ULL << shift, ESP_DMA_BITS_LEGACY)) return false;

    return true;
}

#define esp_get_y(_dev)     (YX_MASK_YX & (ioread32be(_dev->iomem + YX_REG) >> YX_SHIFT_Y))
#define esp_get_x(_dev)     (YX_MASK_YX & (ioread32be(_dev->iomem + YX_REG) >> YX_SHIFT_X))
#define esp_p2p_reset(_dev) iowrite32be(0, _dev->iomem + P2P_REG)
#define esp_p2p_enable_dst(_dev) \
    iowrite32be(ioread32be(_dev->iomem + P2P_REG) | P2P_MASK_DST_IS_P2P, _dev->iomem + P2P_REG)
#define esp_p2p_enable_src(_dev) \
    iowrite32be(ioread32be(_dev->iomem + P2P_REG) | P2P_MASK_SRC_IS_P2P, _dev->iomem + P2P_REG)
#define esp_p2p_set_nsrcs(_dev, _n)                                              \
    iowrite32be(ioread32be(_dev->iomem + P2P_REG) | (P2P_MASK_NSRCS & (_n - 1)), \
                _dev->iomem + P2P_REG)
#define esp_p2p_set_y(_dev, _n, _y)                                    \
    iowrite32be(ioread32be(_dev->iomem + P2P_REG) |                    \
                    ((P2P_MASK_SRCS_YX & _y) << P2P_SHIFT_SRCS_Y(_n)), \
                _dev->iomem + P2P_REG)
#define esp_p2p_set_x(_dev, _n, _x)                                    \
    iowrite32be(ioread32be(_dev->iomem + P2P_REG) |                    \
                    ((P2P_MASK_SRCS_YX & _x) << P2P_SHIFT_SRCS_X(_n)), \
                _dev->iomem + P2P_REG)
#define esp_mcast_reset(_dev) iowrite32be(0, _dev->iomem + MCAST_REG)
#define esp_p2p_set_mcast_ndests(_dev, _n)                                  \
    iowrite32be(ioread32be(_dev->iomem + MCAST_REG) |                       \
                    ((MCAST_MASK_NDESTS & (_n - 1)) << MCAST_SHIFT_NDESTS), \
                _dev->iomem + MCAST_REG)
#define esp_yx_reg_set_y(_dev, _y, _n, _i)                                 \
    iowrite32be(ioread32be(_dev->iomem + YX_REG + _n) |                    \
                    ((YX_MASK_YX & _y) << (_i * 2 * YX_WIDTH + YX_WIDTH)), \
                _dev->iomem + YX_REG + _n)
#define esp_yx_reg_set_x(_dev, _x, _n, _i)                      \
    iowrite32be(ioread32be(_dev->iomem + YX_REG + _n) |         \
                    ((YX_MASK_YX & _x) << (_i * 2 * YX_WIDTH)), \
                _dev->iomem + YX_REG + _n)

static long esp_set_src(struct esp_device *esp, char *src_name, int src_index, int is_yx)
{
    struct list_head *ele;
    struct esp_device *dev;

    dev_dbg(esp->pdev, "searching P2P source %s\n", src_name);
    mutex_lock(&esp_devices_lock);
    list_for_each(ele, &esp_devices)
    {
        dev = list_entry(ele, struct esp_device, list);
        if (!strncmp(src_name, dev->dev->kobj.name, strlen(dev->dev->kobj.name))) {
            unsigned y = esp_get_y(dev);
            unsigned x = esp_get_x(dev);
            if (is_yx) {
                esp_yx_reg_set_y(esp, y, 4 * (src_index / 4), src_index % 4);
                esp_yx_reg_set_x(esp, x, 4 * (src_index / 4), src_index % 4);
            }
            else {
                esp_p2p_set_y(esp, src_index, y);
                esp_p2p_set_x(esp, src_index, x);
            }
            mutex_unlock(&esp_devices_lock);
            dev_dbg(esp->pdev, "P2P source %s on tile %d,%d\n", dev->dev->kobj.name, y, x);
            return true;
        }
    }
    mutex_unlock(&esp_devices_lock);

    dev_info(esp->pdev, "ESP device %s not found\n", src_name);
    return false;
}

static long esp_p2p_init(struct esp_device *esp, struct esp_access *access)
{
    int i = 0;

    esp_mcast_reset(esp);
    esp_p2p_reset(esp);

    for (i = 0; i < access->p2p_nsrcs; i++)
        if (!esp_set_src(esp, access->p2p_srcs[i], i, 0)) return -ENODEV;

    if (access->p2p_store) {
        dev_dbg(esp->pdev, "P2P store enabled\n");
        esp_p2p_enable_dst(esp);
        if (access->p2p_mcast_dests > 0) esp_p2p_set_mcast_ndests(esp, access->p2p_mcast_dests);
    }

    if (access->p2p_nsrcs != 0) {
        esp_p2p_enable_src(esp);
        esp_p2p_set_nsrcs(esp, access->p2p_nsrcs);
    }

    return 0;
}

static void esp_yx_table_reset(struct esp_device *esp)
{
    unsigned int offset;
    unsigned int ntable = ARRAY_SIZE(((struct esp_access *)0)->acc_yx_table);

    iowrite32be(ioread32be(esp->iomem + YX_REG) & ((1U << (2 * YX_WIDTH)) - 1),
                esp->iomem + YX_REG);
    for (offset = 4; offset <= 4 * (ntable / 4); offset += 4)
        iowrite32be(0, esp->iomem + YX_REG + offset);
}

static long esp_yx_table_init(struct esp_device *esp, struct esp_access *access)
{
    int i = 0;

    esp_yx_table_reset(esp);

    for (i = 1; i <= access->ndev_yx_table; i++) {
        if (!esp_set_src(esp, access->acc_yx_table[i - 1], i, 1)) return -ENODEV;
    }

    return 0;
}

static int esp_access_ioctl(struct esp_device *esp, void __user *argp)
{
    struct contig_desc *contig = NULL;
    struct esp_access *access;
    void *arg;
    int rc                  = 0;
    bool lock_held          = false;
    bool runtime_configured = false;
    u64 id;

    arg = kmalloc(esp->driver->arg_size, GFP_KERNEL);
    if (arg == NULL) return -ENOMEM;

    if (copy_from_user(arg, argp, esp->driver->arg_size)) {
        rc = -EFAULT;
        goto out;
    }

    access = arg;
    /* Holds the buffer until the end of this call, or until it is staged */
    contig = contig_desc_get(access->contig, &id);
    if (contig == NULL) {
        rc = -EFAULT;
        goto out;
    }

    if (access->p2p_nsrcs > 4) {
        rc = -EINVAL;
        goto out;
    }

    if (access->ndev_yx_table > ARRAY_SIZE(access->acc_yx_table)) {
        rc = -EINVAL;
        goto out;
    }

    if (!esp_xfer_input_ok(esp, contig)) {
        rc = -EINVAL;
        goto out;
    }

    if (esp->driver->xfer_input_ok && !esp->driver->xfer_input_ok(esp, arg)) {
        rc = -EINVAL;
        goto out;
    }

    if (mutex_lock_interruptible(&esp->lock)) {
        rc = -EINTR;
        goto out;
    }
    lock_held = true;

    /* Native: the registers and the page table are not touched under a running job */
    if (!esp->third_party) {
        esp_job_poll(esp);
        rc = esp_disarm(esp);
        if (rc) goto out;
        rc = esp_wait_idle(esp);
        if (rc) goto out;
    }

    /* Must precede esp_flush(): the engine reads the page table from memory */
    rc = esp_pt_load(esp, contig);
    if (rc) { goto out; }

    rc = esp_p2p_init(esp, access);
    if (rc) { goto out; }

    rc = esp_yx_table_init(esp, access);
    if (rc) { goto out; }

    esp->coherence    = access->coherence;
    esp->footprint    = access->footprint;
    esp->alloc_policy = access->alloc_policy;
    esp->ddr_node     = access->ddr_node;
    esp->in_place     = access->in_place;
    esp->reuse_factor = access->reuse_factor;

    if (mutex_lock_interruptible(&esp_status.lock)) {
        rc = -EINTR;
        goto out;
    }

    esp_runtime_config(esp);
    runtime_configured = true;

    mutex_unlock(&esp_status.lock);

    rc = esp_flush(esp->coherence);
    if (rc) goto out;

    esp_transfer(esp, contig);

    if (esp->driver->prep_xfer) esp->driver->prep_xfer(esp, arg);

    if (esp->third_party) {
        /* Legacy flow: the buffer is only held for the duration of this call */
        if (access->run) {
            reinit_completion(&esp->completion);
            esp_third_party_run(esp);
            rc = esp_wait(esp);
        }
    }
    else {
        esp_arm(esp, contig);
        esp->last_handle = access->contig;
        esp->last_id     = id;
        contig           = NULL;

        if (access->run) {
            rc = esp_start(esp, esp->cfg_contig);
            if (!rc) rc = esp_wait(esp);
            /* A signalled waiter may leave a live job with its own reference.
             * Subsequent RUNs can reacquire the same still-owned allocation.
             */
            contig          = esp->cfg_contig;
            esp->cfg_contig = NULL;
        }
    }

out:
    if (contig) contig_desc_put(contig);
    if (runtime_configured) {
        mutex_lock(&esp_status.lock);
        esp_update_status(esp);
        mutex_unlock(&esp_status.lock);
    }
    if (lock_held) mutex_unlock(&esp->lock);
    kfree(arg);
    return rc;
}

/*
 * Standalone RUN also accepts a configuration prepared by an earlier process.
 * An explicit configure-only call retains its buffer until reconfiguration.
 * After a synchronous submission, restart only the same still-live allocation.
 */
static int esp_run_ioctl(struct esp_device *esp)
{
    int rc;

    if (esp->third_party) {
        esp_third_party_run(esp);
        return 0;
    }

    /* Not while the device is being configured or run by an access ioctl */
    if (!mutex_trylock(&esp->lock)) return -EBUSY;
    esp_job_poll(esp);
    if (esp->cfg_contig) { rc = esp_start(esp, esp->cfg_contig); }
    else if (esp->last_handle) {
        u64 id;
        struct contig_desc *saved = contig_desc_get(esp->last_handle, &id);
        rc                        = saved && id == esp->last_id ? esp_start(esp, saved) : -EINVAL;
        if (saved) contig_desc_put(saved);
    }
    else {
        rc = -EINVAL;
    }
    mutex_unlock(&esp->lock);
    return rc;
}

static long esp_flush_ioctl(struct esp_device *esp, void __user *argp)
{
    struct esp_access *access;
    void *arg;
    int rc = 0;

    arg = kmalloc(esp->driver->arg_size, GFP_KERNEL);
    if (arg == NULL) return -ENOMEM;

    if (copy_from_user(arg, argp, esp->driver->arg_size)) {
        rc = -EFAULT;
        goto out;
    }

    access = arg;
    rc     = esp_flush(access->coherence);
out:
    kfree(arg);
    return rc;
}

static long esp_do_ioctl(struct esp_device *esp, unsigned int cm, void __user *arg)
{
    switch (cm) {
        case ESP_IOC_RUN: return esp_run_ioctl(esp);
        case ESP_IOC_FLUSH: return esp_flush_ioctl(esp, arg);
        default:
            if (cm == esp->driver->ioctl_cm) return esp_access_ioctl(esp, arg);
            return -ENOTTY;
    }
}

static long esp_ioctl(struct file *file, unsigned int cm, unsigned long arg)
{
    struct esp_device *esp = esp_get_device(file_inode(file)->i_cdev);
    long rc;
    if (!esp) return -ENODEV;
    rc = esp_do_ioctl(esp, cm, (void __user *)arg);
    kref_put(&esp->io_refs, esp_io_drained);
    return rc;
}

static const struct file_operations esp_fops = {
    .owner          = THIS_MODULE,
    .unlocked_ioctl = esp_ioctl,
};

static int esp_create_cdev(struct esp_device *esp, int ndev)
{
    dev_t devno      = MKDEV(MAJOR(esp->driver->devno), ndev);
    const char *name = esp->driver->plat.driver.name;
    int rc;

    esp->cdev = cdev_alloc();
    if (!esp->cdev) return -ENOMEM;
    esp->cdev->ops   = &esp_fops;
    esp->cdev->owner = esp->module;
    rc               = cdev_add(esp->cdev, devno, 1);
    if (rc) {
        kobject_put(&esp->cdev->kobj);
        dev_err(esp->pdev, "Error %d adding cdev %d\n", rc, ndev);
        goto out;
    }

    esp->dev = device_create(esp->driver->class, esp->pdev, devno, NULL, "%s.%i", name, ndev);
    if (IS_ERR(esp->dev)) {
        rc = PTR_ERR(esp->dev);
        dev_err(esp->pdev, "Error %d creating device %d\n", rc, ndev);
        esp->dev = NULL;
        goto device_create_failed;
    }

    dev_set_drvdata(esp->dev, esp);
    return 0;

device_create_failed:
    cdev_del(esp->cdev);
out:
    return rc;
}

static void esp_destroy_cdev(struct esp_device *esp, int ndev)
{
    dev_t devno = MKDEV(MAJOR(esp->driver->devno), ndev);

    device_destroy(esp->driver->class, devno);
    cdev_del(esp->cdev);
}

int esp_device_register(struct esp_device *esp, struct platform_device *pdev)
{
    struct resource *res;
    int rc;

    esp->pdev = &pdev->dev;
    mutex_init(&esp->lock);
    init_completion(&esp->completion);
    kref_init(&esp->io_refs);
    init_completion(&esp->io_drained);
    spin_lock_init(&esp->job_lock);
    esp->busy        = false;
    esp->armed       = false;
    esp->cfg_contig  = NULL;
    esp->job_contig  = NULL;
    esp->last_handle = NULL;
    esp->pa48        = false;
    esp->pt_pool     = false;
    esp->pt          = NULL;
    esp->pt_dma      = 0;
    esp->pt_entries  = 0;
    esp->err         = 0;

#ifndef __sparc
    rc = of_irq_get(pdev->dev.of_node, 0);
    if (rc < 0) return rc;
    if (!rc) return -ENXIO;
    esp->irq = rc;
#else
    esp->irq = pdev->archdata.irqs[0];
#endif
    res        = platform_get_resource(pdev, IORESOURCE_MEM, 0);
    esp->iomem = devm_ioremap_resource(&pdev->dev, res);
    if (IS_ERR(esp->iomem)) return PTR_ERR(esp->iomem);

    /* reset device and wait for it to complete */
    iowrite32be(0x0, esp->iomem + CMD_REG);
    while (ioread32be(esp->iomem + CMD_REG)) {
        cpu_relax();
    }

    rc = esp_pt_init(esp, pdev->dev.of_node);
    if (rc) return rc;

    /* set type of coherence to no coherence by default */
    esp->coherence = ACC_COH_NONE;

    dev_info(esp->pdev, "l2_size: %zu, llc_size %zu, llc_banks: %lu.\n", cache_l2_size,
             cache_llc_size, cache_llc_banks);

    /* A pending or shared interrupt may run as soon as request_irq enables it. */
    rc = request_irq(esp->irq, esp_irq, IRQF_SHARED, "esp", esp);
    if (rc) {
        dev_err(esp->pdev, "cannot request IRQ number %d\n", esp->irq);
        esp_pt_free(esp);
        return rc;
    }

    /* Block lookups while the cdev and its class device become visible. */
    mutex_lock(&esp_devices_lock);
    rc = esp_create_cdev(esp, esp->number);
    if (!rc) list_add(&esp->list, &esp_devices);
    mutex_unlock(&esp_devices_lock);
    if (rc) {
        free_irq(esp->irq, esp);
        esp_pt_free(esp);
        return rc;
    }

    platform_set_drvdata(pdev, esp);
    dev_info(esp->pdev, "device registered.\n");
    return 0;
}
EXPORT_SYMBOL_GPL(esp_device_register);

void esp_device_unregister(struct esp_device *esp)
{
    mutex_lock(&esp_devices_lock);
    list_del(&esp->list);
    mutex_unlock(&esp_devices_lock);
    esp_destroy_cdev(esp, esp->number);

    kref_put(&esp->io_refs, esp_io_drained);
    wait_for_completion(&esp->io_drained);

    /* Async RUN and interrupted waits may outlive their ioctl. A CMD clear
     * alone cannot prove that outstanding writes reached their destination.
     */
    while (READ_ONCE(esp->busy) && !esp_job_poll(esp)) {
        dev_warn_ratelimited(esp->pdev, "waiting for DMA retirement during remove\n");
        msleep(20);
    }
    free_irq(esp->irq, esp);
    if (esp->cfg_contig) contig_desc_put(esp->cfg_contig);
    esp_pt_free(esp);
    devm_iounmap(esp->pdev, esp->iomem);
    dev_info(esp->pdev, "device unregistered.\n");
}
EXPORT_SYMBOL_GPL(esp_device_unregister);

static int esp_sysfs_device_create(struct esp_driver *drv)
{
    const char *name = drv->plat.driver.name;
    int rc;

    drv->class = class_create(drv->plat.driver.owner, name);
    if (IS_ERR(drv->class)) {
        pr_err(PFX "Failed to create esp class\n");
        rc = PTR_ERR(drv->class);
        goto out;
    }

    rc = alloc_chrdev_region(&drv->devno, 0, ESP_MAX_DEVICES, name);
    if (rc) {
        pr_err(PFX "Failed to allocate chrdev region\n");
        goto alloc_chrdev_region_failed;
    }

    return 0;

alloc_chrdev_region_failed:
    class_destroy(drv->class);
out:
    return rc;
}

static void esp_sysfs_device_remove(struct esp_driver *drv)
{
    dev_t devno = MKDEV(MAJOR(drv->devno), 0);

    class_destroy(drv->class);
    unregister_chrdev_region(devno, ESP_MAX_DEVICES);
}

int esp_driver_register(struct esp_driver *driver)
{
    struct platform_driver *plat = &driver->plat;
    int rc;

    rc = esp_sysfs_device_create(driver);
    if (rc) return rc;
    rc = platform_driver_register(plat);
    if (rc) goto err;
    return 0;
err:
    esp_sysfs_device_remove(driver);
    return rc;
}
EXPORT_SYMBOL_GPL(esp_driver_register);

void esp_driver_unregister(struct esp_driver *driver)
{
    platform_driver_unregister(&driver->plat);
    esp_sysfs_device_remove(driver);
}
EXPORT_SYMBOL_GPL(esp_driver_unregister);

static int __init esp_init(void)
{
    esp_status_init();
    return 0;
}

static void __exit esp_exit(void) {}

module_init(esp_init) module_exit(esp_exit)

    MODULE_AUTHOR("Emilio G. Cota <cota@braap.org>");
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("esp driver");
