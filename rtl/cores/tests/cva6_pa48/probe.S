/* SPDX-License-Identifier: Apache-2.0 */
.section .text
.globl _start
_start:
  /* CVA6 CSR_DCACHE. Make every probe load reach the DDR model. */
  csrw 0x7c1,zero
  li s0,0x000080004000
#ifdef EXPECT_ALIAS
  li s1,0x000080004000
#else
  li s1,0x800080004000
#endif
  li s2,0x123456789abc5678
  li s3,0x76540000fedc1234
  sd s2,0(s0)
  sd s3,0(s1)
  fence iorw,iorw
  ld t0,0(s0)
  bne t0,s2,fail
  ld t0,0(s1)
  bne t0,s3,fail
  sd s3,0(s0)
  sd s2,0(s1)
  fence iorw,iorw
  ld t0,0(s1)
  bne t0,s2,fail
  ld t0,0(s0)
  bne t0,s3,fail
  li a0,0x6376613650415353
  j finish
fail:
  li a0,0x637661364641494c
finish:
  li t0,0x80005000
  sd a0,0(t0)
  fence iorw,iorw
1: j 1b
