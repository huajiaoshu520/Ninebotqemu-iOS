/* H.264 acceleration for the verified boot player. Only the sequence from
 * the video stream's send_packet to the successful aligned I420 copy is
 * batched. AVPacket lifetime, frame deadlines, color conversion, LCD,
 * termination and the EOF flush stay in the guest. */
extern void tft_boot_clock(bool armed);
extern const uint8_t *tft_boot_yuv(unsigned frame);
extern bool tft_boot_match(unsigned frame, const uint8_t *data, unsigned len);
extern void tft_boot_release(void);
extern void tft_boot_load(const uint8_t *flash, size_t size);

static unsigned boot_index;
static GMutex boot_lock;
void tft_avc_reset(const uint8_t *flash, size_t size);
void tft_avc_reset(const uint8_t *flash, size_t size)
{
    g_mutex_lock(&boot_lock);
    tft_boot_clock(false);
    tft_boot_load(flash, size);
    boot_index=0;
    g_mutex_unlock(&boot_lock);
}

static bool ios_avc_packet(CPUARMState *env, int mmu, unsigned index)
{
    const unsigned bytes=856*480*3/2;
    uint32_t *r=env->regs;
    const uint8_t *yuv=tft_boot_yuv(index);
    if (!yuv || (r[7]&3) || (r[4]&15) || r[10]!=622080 || r[6]!=66667 ||
        r[4]<0x34540000u || r[4]>0x34800000u-r[10]) return false;

    /* Check the entire player across MMU pages. d3fc is only four bytes
     * from a page boundary on CPUs using 1 KiB pages. */
    const uint8_t *code=ios_span(env,0x3423ce98,0x5f4,mmu,MMU_DATA_LOAD);
    if (!code) return false;
    g_autofree char *hash=g_compute_checksum_for_data(G_CHECKSUM_SHA256,code,0x5f4);
    if (!hash || strcmp(hash,"7cc7012654b340d38c3c32d2ad65e74fb336b37284eaea1833f7376825faa30f")) return false;

    const uint32_t *stack=(const void *)ios_span(env,r[7],0x84,mmu,MMU_DATA_LOAD);
    if (!stack || stack[0x80/4]!=stack[8/4] ||
        stack[0x68/4]!=1000*index || stack[0x6c/4]!=0 ||
        stack[0x70/4]!=1000*index || stack[0x74/4]!=0) return false;
    uint32_t addr=stack[0x78/4], size=stack[0x7c/4], ctx=stack[0x14/4];
    if ((ctx&3) || !size || size>134364) return false;
    const uint32_t *av=(const void *)ios_span(env,ctx,0x74,mmu,MMU_DATA_LOAD);
    if (!av || av[0x5c/4]!=856 || av[0x60/4]!=480 || av[0x70/4]!=0) return false;
    const uint8_t *packet=ios_span(env,addr,size,mmu,MMU_DATA_LOAD);
    if (!packet || !tft_boot_match(index,packet,size)) return false;
    uint8_t *out=ios_span(env,r[4],bytes,mmu,MMU_DATA_STORE);
    if (!out || ios_intersects(out,bytes,packet,size) ||
        ios_intersects(out,bytes,stack,0x84) || ios_intersects(out,bytes,av,0x74) ||
        ios_intersects(out,bytes,code,0x5f4)) return false;

    memcpy(out,yuv,bytes);
    return true;
}

uint32_t HELPER(tft_avc)(CPUARMState *env,uint32_t mmu)
{
    g_mutex_lock(&boot_lock);
    bool ok=boot_index<30 && ios_avc_packet(env,mmu,boot_index);
    if (ok && !boot_index) tft_boot_clock(true);
    if (!ok && boot_index<30) tft_boot_clock(false);
    if (boot_index<30 && (!ok || ++boot_index==30)) {
        boot_index=30;
        tft_boot_release();
    }
    g_mutex_unlock(&boot_lock);
    return ok;
}

static void ios_avc_batch(DisasContext *dc)
{
    TCGLabel *normal=gen_new_label();
    TCGv_i32 success=tcg_temp_new_i32();
    gen_helper_tft_avc(success,tcg_env,tcg_constant_i32(get_mem_index(dc)));
    tcg_gen_brcondi_i32(TCG_COND_EQ,success,0,normal);
    tcg_gen_movi_i32(cpu_R[15],0x3423d28c);
    tcg_gen_exit_tb(NULL,0);
    gen_set_label(normal);
}
