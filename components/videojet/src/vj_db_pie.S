/* SPDX-License-Identifier: Apache-2.0 */
/* Deblocking kernels in ESP32-S3 PIE (128-bit SIMD) assembly. The C filters in h264bsd_deblocking.c are the oracle:
 * these match them bit for bit.
 *
 * Arithmetic: samples are XORed with 0x80, which makes them s8 values p - 128, 16 per register. A difference of two
 * samples saturates to s8, so |a - b| = max(sat(a - b), sat(b - a)) is exact up to 127 and 127 above it: exact
 * against the thresholds as long as alpha <= 127 (beta is at most 18), which the caller checks. Weighted sums whose
 * weights sum to 0 come out of QACC unchanged by the centring: delta = (4 (q0 - p0) + (p1 - q1) + 4) >> 3, and the
 * p1 / q1 step (p2 + ((p0 + q0 + 1) >> 1) - 2 p1) >> 1, computed as (2 p2 + p0 + q0 - 4 p1 + 1) >> 2 (the same value
 * for all integers). Both saturate to s8 before their clip to +-tc, which is below 32, so the clip is unchanged. p0 +
 * delta saturates at the ends of the centred range, which is the C's clip to 0..255; p1 + its step stays inside it.
 */
    .section .rodata.vj_db_k, "a"
    .align  16
vj_db_k:
    .rept 16
    .byte 0x80                     /* +0  centring */
    .endr
    .byte 4, -4, 1, -1, 2          /* +16 weights */
    .rept 11
    .byte 0
    .endr
    .rept 16
    .byte 4                        /* +32 delta rounding */
    .endr
    .rept 16
    .byte 1                        /* +48 p1 / q1 rounding */
    .endr
    .rept 16
    .byte 2                        /* +64 bS 4 rounding by 4 */
    .endr
    .byte 1, 2, 3                  /* +80 bS 4 weights */
    .rept 13
    .byte 0
    .endr

    .text
    .literal_position

/* |\qa - \qb| (s8, saturated) into \qd; \qt is clobbered */
.macro ABSD qd, qa, qb, qt
    ee.vsubs.s8 \qd, \qa, \qb
    ee.vsubs.s8 \qt, \qb, \qa
    ee.vmax.s8 \qd, \qd, \qt
.endm

/*--------------------------------------------------------------------------------------------------------------------
 * vj_pie_db_luma_h(u8 *q0, i32 stride, vj_db_par_t *par): the normal filter (bS 1..3) of one horizontal luma edge,
 * 16 pixels across, q0 the first row below it (16-aligned). Reads rows q0 - 3 stride .. q0 + 2 stride, writes
 * q0 - 2 stride .. q0 + stride. par (16-aligned): +0 tc0 per pixel, +16 -tc0, +32 0xff where the pixel's bS is
 * nonzero, +48 alpha, +49 beta, +64 .. +111 the kernel's scratch.
 */
    .align  4
    .global vj_pie_db_luma_h
    .type   vj_pie_db_luma_h, @function
vj_pie_db_luma_h:
    entry   a1, 32
    movi    a8, vj_db_k
    ee.vld.128.ip q7, a8, 0        /* centring */
    sub     a5, a2, a3             /* p0 row */
    sub     a6, a5, a3             /* p1 */
    sub     a7, a6, a3             /* p2 */
    add     a9, a2, a3             /* q1 */
    add     a10, a9, a3            /* q2 */
    addi    a11, a4, 48            /* alpha */
    addi    a12, a4, 49            /* beta */
    ee.vld.128.ip q0, a5, 0
    ee.vld.128.ip q1, a2, 0
    ee.vld.128.ip q2, a6, 0
    ee.vld.128.ip q3, a9, 0
    ee.xorq q0, q0, q7             /* p0 */
    ee.xorq q1, q1, q7             /* q0 */
    ee.xorq q2, q2, q7             /* p1 */
    ee.xorq q3, q3, q7             /* q1 */
    /* m = |p0 - q0| < alpha && |p1 - p0| < beta && |q1 - q0| < beta && bS */
    ABSD    q4, q1, q0, q5
    ee.vldbc.8 q5, a11
    ee.vcmp.lt.s8 q4, q4, q5
    ABSD    q5, q2, q0, q6
    ee.vldbc.8 q6, a12
    ee.vcmp.lt.s8 q5, q5, q6
    ee.andq q4, q4, q5
    ABSD    q5, q3, q1, q6
    ee.vldbc.8 q6, a12
    ee.vcmp.lt.s8 q5, q5, q6
    ee.andq q4, q4, q5
    addi    a13, a4, 32
    ee.vld.128.ip q5, a13, 0
    ee.andq q4, q4, q5             /* m */
    /* ap = m && |p2 - p0| < beta, aq = m && |q2 - q0| < beta: -1 or 0, to scratch */
    ee.vld.128.ip q5, a7, 0
    ee.xorq q5, q5, q7             /* p2 */
    ABSD    q6, q5, q0, q5
    ee.vldbc.8 q5, a12
    ee.vcmp.lt.s8 q6, q6, q5
    ee.andq q6, q6, q4
    addi    a13, a4, 64
    ee.vst.128.ip q6, a13, 0       /* ap */
    ee.vld.128.ip q5, a10, 0
    ee.xorq q5, q5, q7             /* q2 */
    ABSD    q6, q5, q1, q5
    ee.vldbc.8 q5, a12
    ee.vcmp.lt.s8 q6, q6, q5
    ee.andq q6, q6, q4
    addi    a13, a4, 80
    ee.vst.128.ip q6, a13, 0       /* aq */
    /* tc = tc0 + (ap & 1) + (aq & 1): tc0 - ap - aq */
    ee.vld.128.ip q5, a4, 0
    ee.vsubs.s8 q5, q5, q6
    addi    a13, a4, 64
    ee.vld.128.ip q7, a13, 0       /* ap (q7 is reloaded below) */
    ee.vsubs.s8 q5, q5, q7         /* tc */
    /* delta = clip3(-tc, tc, (4 (q0 - p0) + (p1 - q1) + 4) >> 3) & m */
    addi    a13, a8, 32
    ee.vld.128.ip q6, a13, 0
    ee.mov.s8.qacc q6
    addi    a13, a8, 16
    ee.vld.128.ip q6, a13, 0       /* weights */
    ee.vsmulas.s8.qacc q1, q6, 0
    ee.vsmulas.s8.qacc q0, q6, 1
    ee.vsmulas.s8.qacc q2, q6, 2
    ee.vsmulas.s8.qacc q3, q6, 3
    movi    a13, 3
    ee.srcmb.s8.qacc q6, a13, 0
    ee.vmin.s8 q6, q6, q5          /* <= tc */
    addi    a13, a4, 16
    ee.vld.128.ip q5, a13, 0       /* -tc0 */
    ee.vadds.s8 q5, q5, q7         /* + ap */
    addi    a13, a4, 80
    ee.vld.128.ip q7, a13, 0
    ee.vadds.s8 q5, q5, q7         /* + aq: -tc */
    ee.vmax.s8 q6, q6, q5
    ee.andq q6, q6, q4             /* delta */
    addi    a13, a4, 96
    ee.vst.128.ip q6, a13, 0
    ee.vld.128.ip q7, a8, 0        /* centring */
    /* p1 += clip3(-tc0, tc0, (2 p2 + p0 + q0 - 4 p1 + 1) >> 2) & ap */
    addi    a13, a8, 48
    ee.vld.128.ip q6, a13, 0
    ee.mov.s8.qacc q6
    addi    a13, a8, 16
    ee.vld.128.ip q6, a13, 0
    ee.vld.128.ip q5, a7, 0
    ee.xorq q5, q5, q7             /* p2 */
    ee.vsmulas.s8.qacc q5, q6, 4
    ee.vsmulas.s8.qacc q2, q6, 1
    ee.vsmulas.s8.qacc q0, q6, 2
    ee.vsmulas.s8.qacc q1, q6, 2
    movi    a13, 2
    ee.srcmb.s8.qacc q5, a13, 0
    ee.vld.128.ip q6, a4, 0        /* tc0 */
    ee.vmin.s8 q5, q5, q6
    addi    a13, a4, 16
    ee.vld.128.ip q6, a13, 0       /* -tc0 */
    ee.vmax.s8 q5, q5, q6
    addi    a13, a4, 64
    ee.vld.128.ip q6, a13, 0       /* ap */
    ee.andq q5, q5, q6
    ee.vadds.s8 q2, q2, q5         /* p1' */
    /* q1 += clip3(-tc0, tc0, (2 q2 + p0 + q0 - 4 q1 + 1) >> 2) & aq */
    addi    a13, a8, 48
    ee.vld.128.ip q6, a13, 0
    ee.mov.s8.qacc q6
    addi    a13, a8, 16
    ee.vld.128.ip q6, a13, 0
    ee.vld.128.ip q5, a10, 0
    ee.xorq q5, q5, q7             /* q2 */
    ee.vsmulas.s8.qacc q5, q6, 4
    ee.vsmulas.s8.qacc q3, q6, 1
    ee.vsmulas.s8.qacc q0, q6, 2
    ee.vsmulas.s8.qacc q1, q6, 2
    movi    a13, 2
    ee.srcmb.s8.qacc q5, a13, 0
    ee.vld.128.ip q6, a4, 0
    ee.vmin.s8 q5, q5, q6
    addi    a13, a4, 16
    ee.vld.128.ip q6, a13, 0
    ee.vmax.s8 q5, q5, q6
    addi    a13, a4, 80
    ee.vld.128.ip q6, a13, 0       /* aq */
    ee.andq q5, q5, q6
    ee.vadds.s8 q3, q3, q5         /* q1' */
    /* p0 + delta, q0 - delta, clipped by the saturation */
    addi    a13, a4, 96
    ee.vld.128.ip q5, a13, 0
    ee.vadds.s8 q0, q0, q5
    ee.vsubs.s8 q1, q1, q5
    ee.xorq q0, q0, q7
    ee.xorq q1, q1, q7
    ee.xorq q2, q2, q7
    ee.xorq q3, q3, q7
    ee.vst.128.ip q0, a5, 0
    ee.vst.128.ip q1, a2, 0
    ee.vst.128.ip q2, a6, 0
    ee.vst.128.ip q3, a9, 0
    retw
    .size   vj_pie_db_luma_h, . - vj_pie_db_luma_h

/*--------------------------------------------------------------------------------------------------------------------
 * vj_pie_db_chroma_h(u8 *cb, u8 *cr, i32 stride, vj_db_par_t *par) and vj_pie_db_chroma_h4 (same arguments): one
 * horizontal chroma edge of both planes, 8 pixels across each, cb and cr their first rows below it (8-aligned). The
 * 16 lanes are Cb 0..7, Cr 0..7. Rows cb, cr - 2 stride .. + stride are read, - stride .. + 0 written. _h is the
 * normal filter (bS 1..3): par +0 holds tc = tc0 + 1 per lane, +16 -tc; _h4 the bS 4 one (tc unused). Both: +32 0xff
 * where the lane's bS is nonzero, +48 alpha, +49 beta.
 */
/* rows into q0 p0, q1 q0, q2 p1, q3 q1 (centred, q7 centring) and the filter mask into q4; a5/a6 the p0 rows, a2/a3
 * the q0 rows */
.macro CHROMA_HEAD
    movi    a8, vj_db_k
    ee.vld.128.ip q7, a8, 0
    sub     a6, a3, a4             /* cr p0 */
    sub     a5, a2, a4             /* cb p0 */
    sub     a10, a6, a4            /* cr p1 */
    sub     a9, a5, a4             /* cb p1 */
    add     a12, a3, a4            /* cr q1 */
    add     a11, a2, a4            /* cb q1 */
    ee.vld.l.64.ip q0, a5, 0
    ee.vld.h.64.ip q0, a6, 0
    ee.vld.l.64.ip q1, a2, 0
    ee.vld.h.64.ip q1, a3, 0
    ee.vld.l.64.ip q2, a9, 0
    ee.vld.h.64.ip q2, a10, 0
    ee.vld.l.64.ip q3, a11, 0
    ee.vld.h.64.ip q3, a12, 0
    ee.xorq q0, q0, q7
    ee.xorq q1, q1, q7
    ee.xorq q2, q2, q7
    ee.xorq q3, q3, q7
    addi    a13, a7, 48
    addi    a14, a7, 49
    ABSD    q4, q1, q0, q5
    ee.vldbc.8 q5, a13
    ee.vcmp.lt.s8 q4, q4, q5
    ABSD    q5, q2, q0, q6
    ee.vldbc.8 q6, a14
    ee.vcmp.lt.s8 q5, q5, q6
    ee.andq q4, q4, q5
    ABSD    q5, q3, q1, q6
    ee.vldbc.8 q6, a14
    ee.vcmp.lt.s8 q5, q5, q6
    ee.andq q4, q4, q5
    addi    a13, a7, 32
    ee.vld.128.ip q5, a13, 0
    ee.andq q4, q4, q5             /* m */
.endm

/* store p0 (q0) and q0 (q1), un-centred */
.macro CHROMA_TAIL
    ee.xorq q0, q0, q7
    ee.xorq q1, q1, q7
    ee.vst.l.64.ip q0, a5, 0
    ee.vst.h.64.ip q0, a6, 0
    ee.vst.l.64.ip q1, a2, 0
    ee.vst.h.64.ip q1, a3, 0
    retw
.endm

    .align  4
    .global vj_pie_db_chroma_h
    .type   vj_pie_db_chroma_h, @function
vj_pie_db_chroma_h:
    entry   a1, 32
    mov     a7, a5                 /* par (CHROMA_HEAD uses a5) */
    CHROMA_HEAD
    /* delta = clip3(-tc, tc, (4 (q0 - p0) + (p1 - q1) + 4) >> 3) & m */
    addi    a13, a8, 32
    ee.vld.128.ip q6, a13, 0
    ee.mov.s8.qacc q6
    addi    a13, a8, 16
    ee.vld.128.ip q6, a13, 0
    ee.vsmulas.s8.qacc q1, q6, 0
    ee.vsmulas.s8.qacc q0, q6, 1
    ee.vsmulas.s8.qacc q2, q6, 2
    ee.vsmulas.s8.qacc q3, q6, 3
    movi    a13, 3
    ee.srcmb.s8.qacc q6, a13, 0
    ee.vld.128.ip q5, a7, 0        /* tc */
    ee.vmin.s8 q6, q6, q5
    addi    a13, a7, 16
    ee.vld.128.ip q5, a13, 0       /* -tc */
    ee.vmax.s8 q6, q6, q5
    ee.andq q6, q6, q4
    ee.vadds.s8 q0, q0, q6
    ee.vsubs.s8 q1, q1, q6
    CHROMA_TAIL
    .size   vj_pie_db_chroma_h, . - vj_pie_db_chroma_h

    .align  4
    .global vj_pie_db_chroma_h4
    .type   vj_pie_db_chroma_h4, @function
vj_pie_db_chroma_h4:
    entry   a1, 32
    mov     a7, a5
    CHROMA_HEAD
    /* p0' = (2 p1 + p0 + q1 + 2) >> 2, q0' = (2 q1 + q0 + p1 + 2) >> 2, where m */
    addi    a13, a8, 64
    ee.vld.128.ip q6, a13, 0       /* 2s */
    ee.mov.s8.qacc q6
    addi    a13, a8, 16
    ee.vld.128.ip q6, a13, 0       /* weights: 2 at 4, 1 at 2 */
    ee.vsmulas.s8.qacc q2, q6, 4
    ee.vsmulas.s8.qacc q0, q6, 2
    ee.vsmulas.s8.qacc q3, q6, 2
    movi    a13, 2
    ee.srcmb.s8.qacc q5, a13, 0    /* p0' */
    ee.xorq q5, q5, q0
    ee.andq q5, q5, q4
    ee.xorq q5, q5, q0             /* p0' where m, else p0: q0 is still needed below */
    addi    a13, a8, 64
    ee.vld.128.ip q6, a13, 0
    ee.mov.s8.qacc q6
    addi    a13, a8, 16
    ee.vld.128.ip q6, a13, 0
    ee.vsmulas.s8.qacc q3, q6, 4
    ee.vsmulas.s8.qacc q1, q6, 2
    ee.vsmulas.s8.qacc q2, q6, 2
    movi    a13, 2
    ee.srcmb.s8.qacc q6, a13, 0    /* q0' */
    ee.xorq q6, q6, q1
    ee.andq q6, q6, q4
    ee.xorq q1, q6, q1
    mv.qr   q0, q5
    CHROMA_TAIL
    .size   vj_pie_db_chroma_h4, . - vj_pie_db_chroma_h4

/*--------------------------------------------------------------------------------------------------------------------
 * Transposition of 16 rows of 8 bytes, so vertical edges run through the horizontal kernels:
 *   vj_pie_db_tr_in(const u8 *lo, const u8 *hi, i32 stride, u8 *t): row r < 8 is the 8 bytes at lo + r stride,
 *     row 8 + r those at hi + r stride; t (16-aligned) gets 8 rows of 16 bytes, t[16 c + r] = byte c of row r.
 *   vj_pie_db_tr_out(const u8 *t, u8 *lo, u8 *hi, i32 stride): the reverse.
 * lo and hi are 4-aligned and equal mod 8 (stride a multiple of 8). Rows are packed two per register, lo's in the low
 * halves and hi's in the high ones, and three rounds of zips (8, 16, 32 bit) transpose both 8 x 8 halves at once:
 * then register 0 holds columns 0 and 1 of rows 0..7, register 1 the same of rows 8..15, 4 and 5 columns 2 and 3,
 * 2 and 3 columns 4 and 5, 6 and 7 columns 6 and 7. The network is its own inverse.
 */
.macro TR_NET
    ee.vzip.8 q0, q1
    ee.vzip.8 q2, q3
    ee.vzip.8 q4, q5
    ee.vzip.8 q6, q7
    ee.vzip.16 q0, q2
    ee.vzip.16 q4, q6
    ee.vzip.16 q1, q3
    ee.vzip.16 q5, q7
    ee.vzip.32 q0, q4
    ee.vzip.32 q2, q6
    ee.vzip.32 q1, q5
    ee.vzip.32 q3, q7
.endm

/* 8 bytes at \a (8-aligned) into half \h (l or h) of \q, then \a += stride (a4) */
.macro LD8A q, h, a
    ee.vld.\h\().64.xp \q, \a, a4
.endm
/* the same, 4-aligned: two words into lanes \s and \s + 1 */
.macro LD8U q, s, a
    l32i    a8, \a, 0
    l32i    a9, \a, 4
    ee.movi.32.q \q, a8, \s
    ee.movi.32.q \q, a9, (\s + 1)
    add     \a, \a, a4
.endm
.macro ST8A q, h, a
    ee.vst.\h\().64.xp \q, \a, a4
.endm
.macro ST8U q, s, a
    ee.movi.32.a \q, a8, \s
    ee.movi.32.a \q, a9, (\s + 1)
    s32i    a8, \a, 0
    s32i    a9, \a, 4
    add     \a, \a, a4
.endm

    .align  4
    .global vj_pie_db_tr_in
    .type   vj_pie_db_tr_in, @function
vj_pie_db_tr_in:
    entry   a1, 32
    bbsi    a2, 2, .Ltri_u
    LD8A    q0, l, a2
    LD8A    q1, l, a2
    LD8A    q2, l, a2
    LD8A    q3, l, a2
    LD8A    q4, l, a2
    LD8A    q5, l, a2
    LD8A    q6, l, a2
    LD8A    q7, l, a2
    LD8A    q0, h, a3
    LD8A    q1, h, a3
    LD8A    q2, h, a3
    LD8A    q3, h, a3
    LD8A    q4, h, a3
    LD8A    q5, h, a3
    LD8A    q6, h, a3
    LD8A    q7, h, a3
    j       .Ltri_net
.Ltri_u:
    LD8U    q0, 0, a2
    LD8U    q1, 0, a2
    LD8U    q2, 0, a2
    LD8U    q3, 0, a2
    LD8U    q4, 0, a2
    LD8U    q5, 0, a2
    LD8U    q6, 0, a2
    LD8U    q7, 0, a2
    LD8U    q0, 2, a3
    LD8U    q1, 2, a3
    LD8U    q2, 2, a3
    LD8U    q3, 2, a3
    LD8U    q4, 2, a3
    LD8U    q5, 2, a3
    LD8U    q6, 2, a3
    LD8U    q7, 2, a3
.Ltri_net:
    TR_NET
    movi    a4, 8                  /* t: low halves at +0, high at +8 of each 16-byte row */
    ee.vst.l.64.ip q0, a5, 8       /* column 0: rows 0..7 */
    ee.vst.l.64.ip q1, a5, 8       /* rows 8..15 */
    ee.vst.h.64.ip q0, a5, 8       /* column 1 */
    ee.vst.h.64.ip q1, a5, 8
    ee.vst.l.64.ip q4, a5, 8       /* 2 */
    ee.vst.l.64.ip q5, a5, 8
    ee.vst.h.64.ip q4, a5, 8       /* 3 */
    ee.vst.h.64.ip q5, a5, 8
    ee.vst.l.64.ip q2, a5, 8       /* 4 */
    ee.vst.l.64.ip q3, a5, 8
    ee.vst.h.64.ip q2, a5, 8       /* 5 */
    ee.vst.h.64.ip q3, a5, 8
    ee.vst.l.64.ip q6, a5, 8       /* 6 */
    ee.vst.l.64.ip q7, a5, 8
    ee.vst.h.64.ip q6, a5, 8       /* 7 */
    ee.vst.h.64.ip q7, a5, 8
    retw
    .size   vj_pie_db_tr_in, . - vj_pie_db_tr_in

    .align  4
    .global vj_pie_db_tr_out
    .type   vj_pie_db_tr_out, @function
vj_pie_db_tr_out:
    entry   a1, 32
    ee.vld.128.ip q0, a2, 16
    ee.vld.128.ip q1, a2, 16
    ee.vld.128.ip q2, a2, 16
    ee.vld.128.ip q3, a2, 16
    ee.vld.128.ip q4, a2, 16
    ee.vld.128.ip q5, a2, 16
    ee.vld.128.ip q6, a2, 16
    ee.vld.128.ip q7, a2, 16
    TR_NET
    /* now 0 holds rows 0 and 1 of lo's, 1 rows 0 and 1 of hi's, 4 and 5 rows 2 and 3, 2 and 3 rows 4 and 5, 6 and 7
     * rows 6 and 7 */
    mov     a2, a5                 /* stride: the macros step by a4 */
    mov     a5, a4
    mov     a4, a2
    bbsi    a3, 2, .Ltro_u
    ST8A    q0, l, a3
    ST8A    q0, h, a3
    ST8A    q4, l, a3
    ST8A    q4, h, a3
    ST8A    q2, l, a3
    ST8A    q2, h, a3
    ST8A    q6, l, a3
    ST8A    q6, h, a3
    ST8A    q1, l, a5
    ST8A    q1, h, a5
    ST8A    q5, l, a5
    ST8A    q5, h, a5
    ST8A    q3, l, a5
    ST8A    q3, h, a5
    ST8A    q7, l, a5
    ST8A    q7, h, a5
    retw
.Ltro_u:
    ST8U    q0, 0, a3
    ST8U    q0, 2, a3
    ST8U    q4, 0, a3
    ST8U    q4, 2, a3
    ST8U    q2, 0, a3
    ST8U    q2, 2, a3
    ST8U    q6, 0, a3
    ST8U    q6, 2, a3
    ST8U    q1, 0, a5
    ST8U    q1, 2, a5
    ST8U    q5, 0, a5
    ST8U    q5, 2, a5
    ST8U    q3, 0, a5
    ST8U    q3, 2, a5
    ST8U    q7, 0, a5
    ST8U    q7, 2, a5
    retw
    .size   vj_pie_db_tr_out, . - vj_pie_db_tr_out

/*--------------------------------------------------------------------------------------------------------------------
 * vj_pie_db_luma_h4(u8 *q0, i32 stride, vj_db_par_t *par): the bS 4 filter of one horizontal luma edge, 16 pixels
 * across, q0 the first row below it (16-aligned). Reads rows q0 - 4 stride .. q0 + 3 stride, writes q0 - 3 stride ..
 * q0 + 2 stride. par: +32 0xff where the pixel is filtered (all of an edge with bS 4), +48 alpha, +49 beta, +50
 * (alpha >> 2) + 2, then the kernel's scratch: the 8 rows centred, the masks m, sp, sq and the 6 new rows. Per pixel,
 * as the C: m as for the normal filter; sp = m && |p2 - p0| < beta && |p0 - q0| < (alpha >> 2) + 2, sq the same
 * with q2. sp: p0 = (p2 + 2 p1 + 2 p0 + 2 q0 + q1 + 4) >> 3, p1 = (p2 + p1 + p0 + q0 + 2) >> 2,
 * p2 = (2 p3 + 3 p2 + p1 + p0 + q0 + 4) >> 3; else m: p0 = (2 p1 + p0 + q1 + 2) >> 2. q mirrors p. The weights of
 * each sum are positive and sum to a power of two, so QACC and the saturating shift give the centred result exactly.
 */
#define W4_ROWS 64                 /* p3 p2 p1 p0 q0 q1 q2 q3, 16 B each */
#define W4_P3 (W4_ROWS + 0)
#define W4_P2 (W4_ROWS + 16)
#define W4_P1 (W4_ROWS + 32)
#define W4_P0 (W4_ROWS + 48)
#define W4_Q0 (W4_ROWS + 64)
#define W4_Q1 (W4_ROWS + 80)
#define W4_Q2 (W4_ROWS + 96)
#define W4_Q3 (W4_ROWS + 112)
#define W4_M 192
#define W4_SP 208
#define W4_SQ 224
#define W4_OUT 240                 /* new p2 p1 p0 q0 q1 q2 */

/* \q = the scratch row at par + \off, and the reverse */
.macro WLD q, off
    addi    a13, a4, \off
    ee.vld.128.ip \q, a13, 0
.endm
.macro WST q, off
    addi    a13, a4, \off
    ee.vst.128.ip \q, a13, 0
.endm
/* QACC = the rounding vector at vj_db_k + \roff; then q6 holds the weights 1, 2, 3 */
.macro ACC0 roff
    addi    a13, a8, \roff
    ee.vld.128.ip q6, a13, 0
    ee.mov.s8.qacc q6
    addi    a13, a8, 80
    ee.vld.128.ip q6, a13, 0
.endm
/* QACC += the scratch row at \off times weight \w (1, 2 or 3); q5 is clobbered */
.macro MACW off, w
    WLD     q5, \off
    ee.vsmulas.s8.qacc q5, q6, (\w - 1)
.endm
/* \qd = \qn where the mask \qm is set, else \qd (\qn is clobbered) */
.macro BLEND qd, qn, qm
    ee.xorq \qn, \qn, \qd
    ee.andq \qn, \qn, \qm
    ee.xorq \qd, \qd, \qn
.endm

/* one side: \x0, \x1, \x2, \x3 the scratch rows of p0..p3 (or q0..q3), \y0, \y1 of q0, q1 (or p0, p1), \s the
 * strong mask, \o0 \o1 \o2 where the new x0, x1, x2 go */
.macro SIDE4 x0, x1, x2, x3, y0, y1, s, o0, o1, o2
    /* x0: (2 x1 + x0 + y1 + 2) >> 2 where m, the strong value where s */
    ACC0    64
    MACW    \x1, 2
    MACW    \x0, 1
    MACW    \y1, 1
    ee.srcmb.s8.qacc q4, a12, 0
    WLD     q3, \x0
    WLD     q7, W4_M
    BLEND   q3, q4, q7
    ACC0    32
    MACW    \x2, 1
    MACW    \x1, 2
    MACW    \x0, 2
    MACW    \y0, 2
    MACW    \y1, 1
    ee.srcmb.s8.qacc q4, a11, 0
    WLD     q7, \s
    BLEND   q3, q4, q7
    WST     q3, \o0
    /* x1: (x2 + x1 + x0 + y0 + 2) >> 2 where s */
    ACC0    64
    MACW    \x2, 1
    MACW    \x1, 1
    MACW    \x0, 1
    MACW    \y0, 1
    ee.srcmb.s8.qacc q4, a12, 0
    WLD     q3, \x1
    BLEND   q3, q4, q7
    WST     q3, \o1
    /* x2: (2 x3 + 3 x2 + x1 + x0 + y0 + 4) >> 3 where s */
    ACC0    32
    MACW    \x3, 2
    MACW    \x2, 3
    MACW    \x1, 1
    MACW    \x0, 1
    MACW    \y0, 1
    ee.srcmb.s8.qacc q4, a11, 0
    WLD     q3, \x2
    BLEND   q3, q4, q7
    WST     q3, \o2
.endm

    .align  4
    .global vj_pie_db_luma_h4
    .type   vj_pie_db_luma_h4, @function
vj_pie_db_luma_h4:
    entry   a1, 32
    movi    a8, vj_db_k
    ee.vld.128.ip q7, a8, 0        /* centring */
    /* the 8 rows, centred, to the scratch: p3 at q0 - 4 stride */
    slli    a10, a3, 2
    sub     a10, a2, a10
    addi    a11, a4, W4_ROWS
    movi    a12, 8
    loopnez a12, .Lh4copy
    ee.vld.128.xp q0, a10, a3
    ee.xorq q0, q0, q7
    ee.vst.128.ip q0, a11, 16
.Lh4copy:
    /* m, and s = m && |p0 - q0| < (alpha >> 2) + 2 */
    WLD     q0, W4_P0
    WLD     q1, W4_Q0
    WLD     q2, W4_P1
    WLD     q3, W4_Q1
    addi    a11, a4, 48
    addi    a12, a4, 49
    ABSD    q4, q1, q0, q5
    ee.vldbc.8 q5, a11
    ee.vcmp.lt.s8 q5, q4, q5       /* |p0 - q0| < alpha */
    addi    a11, a4, 50
    ee.vldbc.8 q6, a11
    ee.vcmp.lt.s8 q4, q4, q6       /* |p0 - q0| < (alpha >> 2) + 2 */
    ABSD    q6, q2, q0, q7
    ee.vldbc.8 q7, a12
    ee.vcmp.lt.s8 q6, q6, q7
    ee.andq q5, q5, q6
    ABSD    q6, q3, q1, q7
    ee.vldbc.8 q7, a12
    ee.vcmp.lt.s8 q6, q6, q7
    ee.andq q5, q5, q6
    addi    a11, a4, 32
    ee.vld.128.ip q6, a11, 0
    ee.andq q5, q5, q6             /* m */
    WST     q5, W4_M
    ee.andq q4, q4, q5             /* s */
    WLD     q6, W4_P2
    ABSD    q7, q6, q0, q6
    ee.vldbc.8 q6, a12
    ee.vcmp.lt.s8 q7, q7, q6
    ee.andq q7, q7, q4
    WST     q7, W4_SP
    WLD     q6, W4_Q2
    ABSD    q7, q6, q1, q6
    ee.vldbc.8 q6, a12
    ee.vcmp.lt.s8 q7, q7, q6
    ee.andq q7, q7, q4
    WST     q7, W4_SQ
    movi    a11, 3
    movi    a12, 2
    SIDE4   W4_P0, W4_P1, W4_P2, W4_P3, W4_Q0, W4_Q1, W4_SP, (W4_OUT + 32), (W4_OUT + 16), (W4_OUT + 0)
    SIDE4   W4_Q0, W4_Q1, W4_Q2, W4_Q3, W4_P0, W4_P1, W4_SQ, (W4_OUT + 48), (W4_OUT + 64), (W4_OUT + 80)
    /* the 6 new rows, un-centred, to p2 .. q2 */
    movi    a8, vj_db_k
    ee.vld.128.ip q7, a8, 0
    addx2   a10, a3, a3
    sub     a10, a2, a10           /* p2 row */
    addi    a11, a4, W4_OUT
    movi    a12, 6
    loopnez a12, .Lh4out
    ee.vld.128.ip q0, a11, 16
    ee.xorq q0, q0, q7
    ee.vst.128.xp q0, a10, a3
.Lh4out:
    retw
    .size   vj_pie_db_luma_h4, . - vj_pie_db_luma_h4
