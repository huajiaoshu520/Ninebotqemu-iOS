/* Thumb 0x3412df68 through the BGT at 0x3412dfce inclusive. Dispatch ONLY
 * after all common ios_pixel_batch checks, the op 1/2 NEON checks and a
 * SHA-256 match of the full 104 bytes on one code page. Host is arm64 LE.
 *   case 0x3412df68:
 *       op=5; len=104; signature="325048f7296d852afdd3a6ca2f3a257fc0494ad592f1cf9a23b4106d85e14e4f"; break;
 *   ((op<=2 || op==5) && (!dc->vfp_enabled || dc->fp_excp_el ||
 *        !arm_dc_feature(dc,ARM_FEATURE_NEON) || !dc_isar_feature(aa32_simd_r32,dc)))
 *   case 5: ios_yuv(env,mmu); break;
 * No touching the different packed 16-bit loop at 0x3412e004. */
static void ios_yuv(CPUARMState *env, int mmu)
{
    uint32_t *r = env->regs;
    /* SUBS r5,#8 / BGT. Leave the final group for normal execution.
     * The only wider-than-byte elements loaded from memory are U/V words. */
    if (r[5] < 16 || r[5] > 2048 || (r[5] & 7) || ((r[1] | r[2]) & 3)) {
        return;
    }
    unsigned n = MIN(512u, r[5]-8);
    n = MIN(n, ios_remaining(r[0]));
    n = MIN(n, 2u*ios_remaining(r[1]));
    n = MIN(n, 2u*ios_remaining(r[2]));
    n = MIN(n, ios_remaining(r[3])/3u);
    n &= ~7u;
    if (!n) {
        return;
    }
    const uint8_t *src[3];
    for (unsigned i=0; i<3; ++i) {
        src[i] = ios_ram(env, r[i], i ? n/2 : n, mmu, MMU_DATA_LOAD);
        if (!src[i]) {
            return;
        }
    }
    uint8_t *dst = ios_ram(env, r[3], 3*n, mmu, MMU_DATA_STORE);
    if (!dst) {
        return;
    }
    for (unsigned i=0; i<3; ++i) {
        if ((uintptr_t)dst < (uintptr_t)src[i]+(i ? n/2 : n) &&
            (uintptr_t)src[i] < (uintptr_t)dst+3*n) {
            return;
        }
    }

    /* Use the actual guest lanes, including non-broadcast coefficients.
     * QEMU's AArch32 D registers need not be adjacent across Q registers. */
    uint16_t scale[4], bias[3][8];
    uint8_t coeff[4][8];
    memcpy(scale, aa32_vfp_dreg(env,31), 8);
    for (unsigned j=0; j<6; ++j) {
        memcpy(bias[j/2]+4*(j&1), aa32_vfp_dreg(env,20+j), 8);
    }
    for (unsigned j=0; j<4; ++j) {
        memcpy(coeff[j], aa32_vfp_dreg(env,26+j), 8);
    }
    uint16_t q4[8], q8[8], q9[8], high[3][4];
    uint8_t low[3][8];
    uint32_t sat = 0;
    for (unsigned i=0; i<n; i+=8) {
        for (unsigned j=0; j<8; ++j) {
            /* VZIP duplicates each luma byte. VMOVL + VSLI duplicate
             * each chroma byte for a pair of adjacent luma samples. */
            uint32_t y = (src[0][i+j]*257u*scale[j&3]) >> 16;
            uint32_t u = src[1][(i+j)/2], v = src[2][(i+j)/2];
            /* VMLAL.U8 and VADD.I16 wrap before VQSUB.U16. */
            q4[j] = (uint16_t)(y+bias[1][j]);
            q8[j] = (uint16_t)(u*coeff[2][j]+v*coeff[3][j]);
            q9[j] = (uint16_t)(u*coeff[0][j]);
            int d[3] = {
                (uint16_t)(y+q9[j]) - bias[0][j],
                q4[j] - q8[j],
                (uint16_t)(y+v*coeff[1][j]) - bias[2][j]
            };
            for (unsigned k=0; k<3; ++k) {
                /* Unsigned subtract saturates at zero. VQSHRN >> 6
                 * saturates above 16383. Both set FPSCR.QC. */
                sat |= (uint32_t)d[k];
                unsigned value = d[k] < 0 ? 0u : (unsigned)d[k];
                if (j>=4) {
                    high[k][j-4] = (uint16_t)value;
                }
                low[k][j] = MIN(255u,value>>6);
                dst[3*(i+j)+k] = low[k][j];
            }
        }
    }

    /* Restore the complete state at the taken back edge even if the
     * next generic iteration crosses a page and raises an exception. */
    for (unsigned k=0; k<3; ++k) {
        memcpy(aa32_vfp_dreg(env,2*k),low[k],8);
        memcpy(aa32_vfp_dreg(env,2*k+1),high[k],8);
    }
    for (unsigned j=0; j<2; ++j) {
        memcpy(aa32_vfp_dreg(env,8+j),q4+4*j,8);
        memcpy(aa32_vfp_dreg(env,16+j),q8+4*j,8);
        memcpy(aa32_vfp_dreg(env,18+j),q9+4*j,8);
    }
    env->vfp.qc[0] |= (sat>>14) != 0;
    r[0]+=n;
    r[1]+=n/2;
    r[2]+=n/2;
    r[3]+=3*n;
    r[5]-=n;
    env->NF = env->ZF = r[5];
    env->CF = 1;
    env->VF = 0;
}
