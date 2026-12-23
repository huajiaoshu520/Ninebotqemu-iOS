/* ARM interpreter accelerators for the most common pixel loops. These
 * operate only on ordinary memory approved by QEMU's current CPU MMU. No
 * firmware changes. Keep the last iteration in TCI to produce all final
 * condition flags, vector registers, clobbered temporaries and branching. */
#include "accel/tcg/probe.h"
#define HELPER_H "ios-pixel-op.h"
#include "exec/helper-proto.h.inc"
#include "exec/helper-gen.h.inc"
#include "exec/helper-info.c.inc"
#undef HELPER_H

static inline unsigned ios_remaining(uint32_t addr) {
    return TARGET_PAGE_SIZE - (addr & (TARGET_PAGE_SIZE-1));
}

static inline uint8_t *ios_ram(CPUARMState *env, uint32_t addr, unsigned size,
                               int mmu, MMUAccessType access) {
    if (!size || size>ios_remaining(addr)) return NULL;
    if ((addr<0x38000000u || addr>=0x3a000000u) &&
        (addr<0x50000000u || addr>=0x50200000u) &&
        /* 8 MiB PSRAM alias. Only the allocation pool above the program is writable here. */
        (addr<(access==MMU_DATA_LOAD ? 0x34000000u : 0x34540000u) || addr>=0x34800000u))
        return NULL;
    /* A successful probe of the first byte alone cannot rule out a
     * subpage mapping. Require a full page and no special access flags. */
    void *host=NULL;
    CPUTLBEntryFull *full=NULL;
    int flags=probe_access_full(env,addr,size,access,mmu,true,&host,&full,0);
    if (flags || !host || !full || full->lg_page_size < TARGET_PAGE_BITS)
        return NULL;
    return host;
}

static void ios_rotate_rgb(CPUARMState *env, int mmu)
{
    uint32_t *r=env->regs;
    if (r[7]>2048 || r[1]>8192 || r[10]!=r[1]+1 || r[11]!=r[1]+2) return;
    const unsigned from[4]={14,6,2,5};
    /* One batch at most one LCD row. The final 8-pixel store stays in TCI. */
    for (unsigned row=0;row<128 && r[7]>=8;row++) {
        uint8_t *src[8];
        uint8_t *dst=ios_ram(env,r[3],24,mmu,MMU_DATA_STORE);
        if (!dst) break;
        for (int i=0;i<8;i++) {
            uint32_t addr=r[from[i>>1]] + (i&1?r[1]:0);
            src[i]=ios_ram(env,addr,3,mmu,MMU_DATA_LOAD);
            if (!src[i]) return;
        }
        for (int i=0;i<8;i++) {
            dst[3*i]=src[i][0];
            dst[3*i+1]=src[i][1];
            dst[3*i+2]=src[i][2];
        }
        for(int i=0;i<4;i++) r[from[i]]+=r[0];
        r[3]+=24;
        r[7]-=8;
    }
}

static void ios_colors(CPUARMState *env,int mmu)
{
    uint32_t *r=env->regs;
    unsigned bits=r[3], shift=r[4];
    if (r[8]>2048 || r[14]>=r[8] || (bits!=8 && bits!=4 && bits!=2 && bits!=1) ||
        r[1]!=((1u<<bits)-1) || r[10]!=8-bits || shift>r[10] ||
        shift%bits || ((r[9]|r[11])&3)) return;
    unsigned skip=r[10]-shift;
    unsigned n=MIN(512u,r[8]-r[14]-1);
    uint32_t dest=r[11]+4*r[14];
    n=MIN(n,ios_remaining(dest)/4);
    n=MIN(n,(ios_remaining(r[12])*8-skip)/bits);
    if (!n) return;
    uint8_t *index=ios_ram(env,r[12],(skip+n*bits+7)/8,mmu,MMU_DATA_LOAD);
    uint8_t *out=ios_ram(env,dest,4*n,mmu,MMU_DATA_STORE);
    if (!index || !out) return;
    unsigned entries=1u<<bits;
    unsigned boundary=MIN(entries,ios_remaining(r[9])/4);
    uint8_t *lo=boundary ? ios_ram(env,r[9],4*boundary,mmu,MMU_DATA_LOAD):NULL;
    uint8_t *hi=boundary<entries ? ios_ram(env,r[9]+4*boundary,4*(entries-boundary),mmu,MMU_DATA_LOAD):NULL;
    if (!lo || (boundary<entries && !hi)) return;
    for (unsigned i=0;i<n;i++) {
        unsigned bit=skip+i*bits;
        unsigned x=(index[bit>>3]>>(8-bits-(bit&7)))&r[1];
        uint32_t value;
        memcpy(&value, x<boundary ? lo+4*x : hi+4*(x-boundary), 4);
        memcpy(out+4*i,&value,4);
    }
    r[12]+=(skip+n*bits)>>3;
    r[4]=8-bits-((skip+n*bits)&7);
    r[14]+=n;
}

static void ios_mix_rgb(CPUARMState *env,int mmu,bool mask)
{
    uint32_t *r=env->regs;
    if (r[10]<8 || r[10]>2048) return;
    unsigned si=mask?8:6, step=mask?1:4;
    unsigned pixels=MIN(512u,r[10]);
    pixels=MIN(pixels,ios_remaining(r[si])/step);
    pixels=MIN(pixels,ios_remaining(r[2])/3);
    pixels &= ~7u;
    if (!pixels) return;
    uint8_t *src=ios_ram(env,r[si],step*pixels,mmu,MMU_DATA_LOAD);
    uint8_t *dst=ios_ram(env,r[2],3*pixels,mmu,MMU_DATA_STORE);
    if (!src || !dst || dst!=ios_ram(env,r[2],3*pixels,mmu,MMU_DATA_LOAD)) return;
    if ((uintptr_t)dst<(uintptr_t)src+step*pixels &&
        (uintptr_t)src<(uintptr_t)dst+3*pixels) return;
    uint8_t channels[3][8];
    if(mask)for(unsigned i=0;i<3;i++) memcpy(channels[i],aa32_vfp_dreg(env,i),8);
    for(unsigned i=0;i<pixels;i++) {
        unsigned a=src[mask?i:i*4+3];
        for(unsigned j=0;j<3;j++) {
            unsigned c=mask?channels[j][i&7]:src[4*i+j];
            dst[i*3+j]=(c*a + dst[i*3+j]*(255-a)+128)>>8;
        }
    }
    r[si]+=pixels*step;
    r[2]+=pixels*3;
    r[10]-=pixels;
}

#include "ios-blit.inc"
#include "ios-yuv.inc"
#include "ios-boot.inc"

void HELPER(tft_pixel_batch)(CPUARMState *env,uint32_t operation,uint32_t mmu)
{
    switch(operation) {
    case 1: ios_mix_rgb(env,mmu,false); break;
    case 2: ios_mix_rgb(env,mmu,true); break;
    case 3: ios_colors(env,mmu); break;
    case 5: ios_yuv(env,mmu); break;
    case 7: ios_portrait(env,mmu,true); break;
    case 8: ios_portrait(env,mmu,false); break;
    case 9: ios_rail(env,mmu); break;
    case 6: ios_panel_rgb(env,mmu); break;
    case 4: ios_rotate_rgb(env,mmu); break;
    }
}

/* Match the entire loop, including its back edge, on a single code page.
 * Other versions and debug modes always retain generic TCI execution. */
static void ios_pixel_batch(DisasContext *dc,bool thumb) {
    const char *signature;
    unsigned op,len;
    uint32_t pc=dc->pc_curr;
    if (dc->base.pc_first!=pc || !dc->base.host_addr[0] ||
        dc->condexec_mask || dc->eci || dc->be_data || dc->sctlr_b ||
        dc->base.plugin_enabled || dc->base.max_insns<2 ||
        (tb_cflags(dc->base.tb)&(CF_SINGLE_STEP|CF_USE_ICOUNT))) return;
    switch (pc) {
    case 0x3423d3fc:
        op=10; len=4; signature="36c43eb558f6f540f2c33ee59c0323d24e82bbe7b40720a871e47ff85a410c40"; break;
    case 0x34191044: /* 2.6.2 */
    case 0x3418eb54:
        op=1; len=62; signature="77aa827d956e60ded21b003e36f0a6b24440f21fa9424fa1e6c2539f3e645a83"; break;
    case 0x3418b468: /* 2.6.2 */
    case 0x34188f78:
        op=2; len=62; signature="5c6c32a29bcbdad0c9f7c26658ecab1eb5d6359945d094b89c429c8d7fd33051"; break;
    case 0x341b8e0e: /* 2.6.2 */
    case 0x341b68a2:
        op=3; len=106; signature="1d4416192d7d4ea3a31dfc8334a98a7cbde18bfcb19d4546864fcad25f75f732"; break;
    case 0x34130460: /* 2.6.2 */
    case 0x3412df68:
        op=5; len=104; signature="325048f7296d852afdd3a6ca2f3a257fc0494ad592f1cf9a23b4106d85e14e4f"; break;
    case 0x3438a20e:
        op=7; len=26; signature="0f58990389e3e4e660d0af3df6bcbc36b103d1f6a7a1fb23d6151c78f5a72c39"; break;
    case 0x3438a26a:
        op=8; len=26; signature="ee15f143d076523241990b9511487f3813dec15e5cdc9739541d1198f55d75ca"; break;
    case 0x343c4304:
        op=9; len=80; signature="1641aef36d798ea060412cd534cf23a50fb09ac849e1f06c45a21dd7de8e3dc6"; break;
    case 0x34255970:
        op=6; len=320; signature="ad9fc7662d0aa8ffab1d4d346813f7555c649a5e884189067b184ef32e975b0c"; break;
    case 0x342559c4:
        op=4; len=236; signature="9785205582001d72299e9d7af10b73d7bfa2be48cfdbea58e2942bfab91d96e7"; break;
    default: return;
    }
    if (arm_dc_feature(dc,ARM_FEATURE_M) || (op!=4 && op!=6)!=thumb || ios_remaining(pc)<len ||
        ((op<=2 || op==5) && (!dc->vfp_enabled || dc->fp_excp_el ||
                   !arm_dc_feature(dc,ARM_FEATURE_NEON) ||
                   !dc_isar_feature(aa32_simd_r32,dc)))) return;
    g_autofree char *actual=g_compute_checksum_for_data(G_CHECKSUM_SHA256,dc->base.host_addr[0],len);
    if (!actual || strcmp(signature,actual)) return;
    if (op==10) { ios_avc_batch(dc); return; }
    gen_helper_tft_pixel_batch(tcg_env,tcg_constant_i32(op),tcg_constant_i32(get_mem_index(dc)));
}
