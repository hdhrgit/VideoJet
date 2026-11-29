/*
 * Copyright (C) 2009 The Android Open Source Project
 * Modified for use by h264bsd standalone library
 * Modified for VideoJet: see h264bsd/README.md, Local changes.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

/*------------------------------------------------------------------------------

    Table of contents

    1. Include headers
    2. Module defines
    3. Data types
    4. Function prototypes

------------------------------------------------------------------------------*/

#ifndef H264SWDEC_IMAGE_H
#define H264SWDEC_IMAGE_H

/*------------------------------------------------------------------------------
    1. Include headers
------------------------------------------------------------------------------*/

#include "basetype.h"

/*------------------------------------------------------------------------------
    2. Module defines
------------------------------------------------------------------------------*/

/*------------------------------------------------------------------------------
    3. Data types
------------------------------------------------------------------------------*/

typedef struct
{
    u8 *data;
    u32 width;
    u32 height;
    /* current MB's components */
    u8 *luma;
    u8 *cb;
    u8 *cr;
    /* VideoJet: while the in-loop deblock runs (storage_t vjIlOn), the
     * unfiltered pixels intra prediction reads, else NULL: for each MB column
     * the bottom rows (16 luma, then 8 Cb, 8 Cr per column, each plane's
     * row contiguous, with 4 bytes of slack after luma), the left MB's right
     * column (16 + 8 + 8) and the top-left corner (3), see
     * h264bsdGetNeighbourPels */
    u8 *vjIlRows;
    u8 *vjIlLeft;
} image_t;

/*------------------------------------------------------------------------------
    4. Function prototypes
------------------------------------------------------------------------------*/

void h264bsdWriteMacroblock(image_t *image, u8 *data);

#ifndef H264DEC_OMXDL
void h264bsdWriteOutputBlocks(image_t *image, u32 mbNum, u8 *data,
    i32 residual[][16]);
#endif

#endif /* #ifdef H264SWDEC_IMAGE_H */

