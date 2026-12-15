/* Fast paths for known display-only loops. A range must be ordinary RAM
 * on every page, mapped in the same order, with no holes. */
static uint8_t *ios_span(CPUARMState *env,uint32_t addr,unsigned size,int mmu,MMUAccessType access)
{
    if (!size || size>2*1024*1024 || addr>UINT32_MAX-size) return NULL;
    uint8_t *base=NULL;
    for (unsigned off=0;off<size;) {
        unsigned len=MIN(size-off,ios_remaining(addr+off));
        uint8_t *part=ios_ram(env,addr+off,len,mmu,access);
        if (!part || (off && (uintptr_t)part!=(uintptr_t)base+off)) return NULL;
        if (!off) base=part;
        off+=len;
    }
    return base;
}
static inline bool ios_intersects(const void *a,unsigned n,const void *b,unsigned m)
{
    return (uintptr_t)a<(uintptr_t)b+m && (uintptr_t)b<(uintptr_t)a+n;
}

/* This outer loop rotates a landscape RGB buffer into the physical panel's
 * column order. Keep one entire final column for the original TCI code. */
static void ios_panel_rgb(CPUARMState *env,int mmu)
{
    uint32_t *r=env->regs;
    if (r[4]!=854 || r[0]!=854*24 || r[1]!=854*3 || r[9]!=854*6 ||
        r[10]!=854*3+1 || r[11]!=854*3+2 || (r[13]&3)) return;
    uint32_t rows,stop;
    uint8_t *frame=ios_ram(env,r[13]+8,8,mmu,MMU_DATA_LOAD);
    if (!frame) return;
    memcpy(&rows,frame,4);
    memcpy(&stop,frame+4,4);
    if (!rows || rows>480 || (rows&7) || r[12]<=stop ||
        r[12]-stop>854*3 || (r[12]-stop)%3) return;
    unsigned cols=(r[12]-stop)/3;
    if (cols<=1) return;
    unsigned nsrc=rows*854*3, ndst=(cols-1)*rows*3;
    uint8_t *src=ios_span(env,stop+3,nsrc,mmu,MMU_DATA_LOAD);
    if (!src) return;
    uint8_t *dst=ios_span(env,r[8],ndst,mmu,MMU_DATA_STORE);
    if (!dst || ios_intersects(src,nsrc,dst,ndst) || ios_intersects(dst,ndst,frame,8)) return;
    for(unsigned x=0;x<cols-1;x+=16) {
        for(unsigned y=0;y<rows;y+=16) {
            for(unsigned u=x;u<MIN(x+16,cols-1);u++) {
                const uint8_t *in=src+3*(y*854+cols-1-u);
                uint8_t *out=dst+3*(u*rows+y);
                for(unsigned v=y;v<MIN(y+16,rows);v++) {
                    memcpy(out,in+3*(v-y)*854,3);
                    out+=3;
                }
            }
        }
    }
    r[12]=stop+3;
    r[8]+=ndst;
}

/* Palette-indexed sprite rows, including margins and the two 4-bit rails.
 * Use the firmware's exact fixed-point sampling positions, never interpolate
 * guest frames. Leave the last pixel to regenerate scratch registers/flags. */
static void ios_portrait(CPUARMState *env,int mmu,bool zoom)
{
    uint32_t *r=env->regs;
    if (zoom ? (r[7]>=415) : (r[7]<2 || r[7]>432)) return;
    uint32_t n=zoom ? 415-r[7] : r[7]-1;
    uint8_t *in=ios_span(env,(zoom?r[6]:r[1]+128),408,mmu,MMU_DATA_LOAD);
    if (!in) return;
    uint8_t *out=ios_span(env,r[11]+(zoom?r[7]:0),n,mmu,MMU_DATA_STORE);
    if (!out || ios_intersects(in,408,out,n)) return;
    if (zoom) {
        uint32_t coord=r[1];
        for(unsigned i=0;i<n;i++,coord+=r[8]) {
            unsigned x=coord>>16;
            out[i]=x<408 ? in[x]:255;
        }
        r[1]=coord;
        r[7]+=n;
    } else {
        for(unsigned i=0;i<n;i++) {
            uint32_t x=r[2]+i;
            out[i]=r[4]<116 && x-128<408 ? in[x-128]:255;
        }
        r[2]+=n;
        r[11]+=n;
        r[7]-=n;
    }
}
static void ios_rail(CPUARMState *env,int mmu)
{
    uint32_t *r=env->regs;
    if(r[0]>=215 || (r[13]&3) || r[9]>>17>=216) return;
    uint32_t count=215-r[0], step[3];
    uint8_t *args=ios_span(env,r[13]+0x38,12,mmu,MMU_DATA_LOAD);
    if (!args) return;
    memcpy(step,args,12);
    uint8_t *in=ios_span(env,r[11],216,mmu,MMU_DATA_LOAD);
    if (!in) return;
    uint8_t *out=ios_span(env,r[8]+r[0],count,mmu,MMU_DATA_STORE);
    if (!out || ios_intersects(in,216,out,count) || ios_intersects(args,12,out,count)) return;
    uint32_t pos=r[3];
    for(unsigned i=0;i<count;i++,pos+=step[0]) {
        uint32_t a=pos+step[1], b=pos+step[2];
        unsigned hi=a>r[9]?15:in[a>>17]>>((a&65536)?0:4);
        unsigned lo=b>r[9]?15:in[b>>17]>>((b&65536)?0:4);
        out[i]=(hi<<4)|(lo&15);
    }
    r[0]+=count;
    r[3]=pos;
}
