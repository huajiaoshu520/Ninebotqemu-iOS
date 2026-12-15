/* Embedded QEMU has one BES panel. Preserve the original generic LCDC for
 * multi-layer frames and non-native formats. Do not touch panel timing. */
static struct {
    bool valid, swap;
    uint8_t cache[854 * 480 * 3];
    uint32_t out[854 * 480];
} phone;

static inline void phone_rotate(const uint8_t *src, uint32_t *dst, bool swap)
{
    /* 16x16 tiles keep the 90-degree destination writes in the L1 cache. */
    for (unsigned y0=0; y0<854; y0+=16) {
        for (unsigned x0=0; x0<480; x0+=16) {
            for (unsigned y=y0; y<y0+16 && y<854; y++) {
                const uint8_t *row = src + 1440*y;
                for (unsigned x=x0; x<x0+16; x++) {
                    const uint8_t *p = row + 3*x;
                    unsigned b=p[swap?2:0], r=p[swap?0:2];
                    dst[x*854+853-y] = 0xff000000u | (r<<16) | (p[1]<<8) | b;
                }
            }
        }
    }
}

static bool phone_scanout(BesDisplay *d, unsigned width, unsigned height)
{
    if (!d->rotate || width != 480 || height != 854) return false;
    bool a=LV(lcdc_layers[0].ctrl)&1, b=LV(lcdc_layers[1].ctrl)&1;
    if (a==b) return false;
    int i=a?0:1;
    uint32_t cfg=LV(lcdc_layers[i].ctrl);
    uint32_t size=LV(lcdc_layers[i].size)&0xfff0fff;
    uint32_t zoom=LV(lcdc_layers[i].zoom)&0xfff0fff;
    if (((cfg>>8)&15)!=2 || size!=((854u<<16)|480) ||
        (zoom && zoom!=size) || (LV(lcdc_layers[i].pos)&0xfff0fff) ||
        (LV(lcdc_layers[i].pitch)&65535)!=1440) return false;
    const size_t len=sizeof(phone.cache);
    /* Do not speculate reads from device registers. The generic display
     * code handles anything outside a single contiguous RAM region. */
    const hwaddr start=LV(lcdc_layers[i].addr);
    hwaddr span=len, offset;
    MemoryRegion *mr=address_space_translate(&address_space_memory,start,&offset,
                                             &span,false,MEMTXATTRS_UNSPECIFIED);
    if (!mr || span<len || !memory_region_is_ram(mr)) return false;
    if (d->fbbuf_len<len) {
        d->fbbuf=g_realloc(d->fbbuf,len);
        d->fbbuf_len=len;
    }
    if (address_space_read(&address_space_memory, start,
                           MEMTXATTRS_UNSPECIFIED, d->fbbuf, len)!=MEMTX_OK) return false;
    bool swap=cfg&16;
    d->frames++;
    if (phone.valid && swap==phone.swap && !memcmp(d->fbbuf,phone.cache,len)) return true;
    phone_rotate(d->fbbuf,phone.out,swap);
    memcpy(phone.cache,d->fbbuf,len);
    phone.valid=true;
    phone.swap=swap;
    tft_present(phone.out,854,480,854);
    return true;
}
