/* SPDX-License-Identifier: Apache-2.0 */
#pragma once
/* PIE (ESP32-S3 SIMD) deblocking kernels, vj_db_pie.S. */
#include "basetype.h"

/* What a kernel call needs of one edge, and its scratch. 16-aligned. */
typedef struct {
    i8 tc0[16];  /* per pixel: tc0 of its 4-pixel part's bS (0 where bS is 0) */
    i8 ntc0[16]; /* -tc0 */
    u8 en[16];   /* 0xff where the part's bS is 1..3, 0 where it is 0 */
    u8 alpha, beta;
    u8 alpha4;   /* (alpha >> 2) + 2, for the bS 4 filter */
    u8 pad[13];
    u8 work[272]; /* the kernels' scratch */
} __attribute__((aligned(16))) vj_db_par_t;

/* The normal filter (bS < 4) of one horizontal luma edge, 16 pixels across. PRECONDITION: q0 (the first row below
 * the edge) 16-aligned, stride a multiple of 16, alpha <= 127 (h264bsd_deblocking.c checks and otherwise uses C). */
void vj_pie_db_luma_h(u8 *q0, i32 stride, vj_db_par_t *par);
/* The same edge with bS 4 (en all set): rows q0 - 4 stride .. q0 + 3 stride read, q0 - 3 stride .. q0 + 2 stride
 * written. Same preconditions. */
void vj_pie_db_luma_h4(u8 *q0, i32 stride, vj_db_par_t *par);

/* One horizontal chroma edge of both planes, 8 pixels across each: the normal filter (par->tc0 holds tc0 + 1, ntc0
 * its negation) and the bS 4 one. PRECONDITION: cb and cr (their first rows below the edge) 8-aligned, alpha <= 127.
 * Lanes 0..7 are Cb, 8..15 Cr. */
void vj_pie_db_chroma_h(u8 *cb, u8 *cr, i32 stride, vj_db_par_t *par);
void vj_pie_db_chroma_h4(u8 *cb, u8 *cr, i32 stride, vj_db_par_t *par);

/* Transposition of 16 rows of 8 bytes (rows 0..7 at lo, 8..15 at hi, stride apart) into t (16-aligned, 8 rows of 16:
 * t[16 c + r] = byte c of row r) and back, so the horizontal kernels filter vertical edges. PRECONDITION: lo and hi
 * 4-aligned and equal mod 8. */
void vj_pie_db_tr_in(const u8 *lo, const u8 *hi, i32 stride, u8 *t);
void vj_pie_db_tr_out(const u8 *t, u8 *lo, u8 *hi, i32 stride);
