.section .text
.global _start
_start:
    set 0x1000f, %g1
    sta %g1, [%g0] 2
    nop
    set 0x80000100, %g1
    set 0x40000000, %g6
    set 0x88102001, %g7
    call warm
     nop
    mov 1, %g5
    st %g5, [%g6]
    call warm
     nop
    mov 2, %g5
    st %g5, [%g6]
wait_peer:
    ld [%g6], %g5
    cmp %g5, 2
    bne wait_peer
     nop
    inc %g7
    ld [%g1], %g2
    cmp %g2, %g7
    bne fail
     nop
    jmpl %g1, %o7
     nop
    cmp %g4, 2
    bne fail
     nop
    mov 3, %g5
    st %g5, [%g6]
stop:
    ba stop
     nop
fail:
    mov 4, %g5
    st %g5, [%g6]
    ba stop
     nop
warm:
    mov %o7, %g3
    ld [%g1], %g2
    cmp %g2, %g7
    bne fail
     nop
    jmpl %g1, %o7
     nop
    cmp %g4, 1
    bne fail
     nop
    jmpl %g3+8, %g0
     nop
