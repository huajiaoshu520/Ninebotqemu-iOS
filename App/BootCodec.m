#import <Foundation/Foundation.h>
/* Local TFT preview, v2.5.17 boot movie fast path. No file I/O.
 * Call load/release with the guest stopped or with all readers quiescent.
 * The read-only Y, U, V planes stay valid until the next load or release.
 * Unknown layout, unsupported bitstream or decoder failure => no cache.
 * Link Foundation, CoreFoundation, CoreMedia, CoreVideo and VideoToolbox. */
#import <CoreFoundation/CoreFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <VideoToolbox/VideoToolbox.h>
#import <CommonCrypto/CommonDigest.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

void tft_boot_load(const uint8_t *flash, size_t length);
void tft_boot_release(void);
const uint8_t *tft_boot_yuv(unsigned frame);
bool tft_boot_match(unsigned frame, const uint8_t *data, unsigned len);

enum {
    TFT_ROM = 0x6c54cc, TFT_ROMSZ = 0xcbd50, TFT_INODE = 0x43ad0,
    TFT_MP4 = 134364, TFT_SAMPLES = 48, TFT_MOOV = 133475,
    TFT_AVCC = 133986, TFT_SIZES = 134126,
    TFT_N = 30, TFT_W = 856, TFT_H = 480, TFT_Y = TFT_W*TFT_H,
    TFT_FBYTES = TFT_Y+TFT_Y/2
};
typedef struct {
    uint32_t pos[TFT_N+1];
    uint8_t movie[TFT_MP4];
    uint8_t frames[TFT_N][TFT_FBYTES];
} TFTBootCache;
static TFTBootCache *tftBoot;

void tft_boot_release(void) {
    free(tftBoot);
    tftBoot = NULL;
}

const uint8_t *tft_boot_yuv(unsigned frame) {
    return tftBoot && frame < TFT_N ? tftBoot->frames[frame] : NULL;
}

bool tft_boot_match(unsigned frame, const uint8_t *data, unsigned len) {
    if (!tftBoot || frame >= TFT_N || !data) return false;
    uint32_t a = tftBoot->pos[frame], b = tftBoot->pos[frame+1];
    return len == b-a && memcmp(tftBoot->movie+a, data, len) == 0;
}

static uint32_t bb32(const uint8_t *p) {
    return ((uint32_t)p[0]<<24) | ((uint32_t)p[1]<<16) | ((uint32_t)p[2]<<8) | p[3];
}

static bool checksum(const uint8_t *p, size_t n) {
    uint32_t sum=0;
    for (size_t i=0; i<n; i+=4) sum+=bb32(p+i);
    return sum==0;
}

/* All traversed ROMFS links must be forward and relative to the volume.
 * Only these known v2.5.17 directory positions are eligible. */
static bool directory(const uint8_t *rom, unsigned first, unsigned wanted,
                      const char *name, unsigned type, unsigned child) {
    size_t namelen=strlen(name);
    for (unsigned i=0, p=first; i<1024; ++i) {
        if ((p&15) || p<32 || p>TFT_ROMSZ-32 || p>wanted) return false;
        const uint8_t *entry=rom+p;
        unsigned next=bb32(entry);
        if (!memcmp(entry+16,name,namelen+1)) {
            return p==wanted && (next&7)==type && bb32(entry+4)==child &&
                bb32(entry+8)==(type==2 ? TFT_MP4 : 0) && checksum(entry,32);
        }
        next &= ~15u;
        if (next<=p) return false;
        p=next;
    }
    return false;
}

static const uint8_t *boot_file(const uint8_t *flash, size_t length) {
    if (!flash || length!=0x1000000 || TFT_ROM+TFT_ROMSZ>length) return NULL;
    const uint8_t *rom=flash+TFT_ROM;
    if (memcmp(rom,"-rom1fs-",8) || bb32(rom+8)!=TFT_ROMSZ ||
        memcmp(rom+16,"NSHInitVol",11) || !checksum(rom,512) ||
        !directory(rom,0x20,0x2b0,"d2x_ui",1,0x2d0) ||
        !directory(rom,0x2d0,0x2d0,"images",1,0x2f0) ||
        !directory(rom,0x2f0,TFT_INODE,"boot.mp4",2,0)) return NULL;
    _Static_assert(TFT_INODE+32+TFT_MP4<=TFT_ROMSZ,"ROMFS bounds");
    return rom+TFT_INODE+32;
}

/* Pin the original container, SPS/PPS, track geometry, timebase and
 * seek tables, leaving only the actual payload and the 30 sizes variable.
 * This avoids passing unknown media containers or new parameter sets to VT. */
static bool movie_index(TFTBootCache *c) {
    static const uint8_t expected[32]={
        0x37,0x2f,0x16,0x35,0xbd,0xac,0xdc,0x4a,0x87,0xcf,0x64,0x16,0x62,0x30,0xfd,0xf1,
        0xbd,0xa9,0x4e,0xf7,0xb1,0x54,0x93,0xc3,0x79,0x63,0xd2,0xf4,0x47,0x18,0x37,0xfd
    };
    const uint8_t *b=c->movie;
    uint8_t meta[TFT_SAMPLES+(TFT_MP4-TFT_MOOV)-4*TFT_N], digest[32];
    memcpy(meta,b,TFT_SAMPLES);
    memcpy(meta+TFT_SAMPLES,b+TFT_MOOV,TFT_SIZES-TFT_MOOV);
    memcpy(meta+TFT_SAMPLES+TFT_SIZES-TFT_MOOV,b+TFT_SIZES+4*TFT_N,TFT_MP4-TFT_SIZES-4*TFT_N);
    if (!CC_SHA256(meta,sizeof(meta),digest) || memcmp(digest,expected,32)) return false;
    unsigned p=TFT_SAMPLES;
    for (unsigned i=0; i<TFT_N; ++i) {
        c->pos[i]=p;
        unsigned size=bb32(b+TFT_SIZES+4*i);
        if (!size || size>65536 || size>TFT_MOOV-p) return false;
        unsigned end=p+size;
        /* Frame 0: SEI + IDR. Frames 1...29: one non-IDR slice each.
         * Each NAL has a 4-byte big-endian length, never an Annex B prefix. */
        for (unsigned j=i ? 1 : 0; j<2; ++j) {
            if (end-p<6) return false;
            unsigned n=bb32(b+p);
            if (n<2 || n>end-p-4 || (b[p+4]&0x9f)!=(i ? 1 : j ? 5 : 6)) return false;
            p+=4+n;
        }
        if (p!=end) return false;
    }
    c->pos[TFT_N]=p;
    while (p<TFT_MOOV) if (b[p++]) return false;
    return true;
}

typedef struct {
    TFTBootCache *cache;
    unsigned count;
    bool failed;
} TFTDecode;

static void on_frame(void *ctx, void *token, OSStatus status, VTDecodeInfoFlags flags,
                     CVImageBufferRef img, CMTime pts, CMTime duration) {
    (void)duration;
    TFTDecode *d=ctx;
    unsigned i=d->count;
    if (d->failed || status!=noErr || (flags&kVTDecodeInfo_FrameDropped) ||
        !img || i>=TFT_N || token!=d->cache->frames[i] ||
        !CMTIME_IS_NUMERIC(pts) || CMTimeCompare(pts,CMTimeMake(i,15)) ||
        CVPixelBufferGetPixelFormatType(img)!=kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
        CVPixelBufferGetWidth(img)!=TFT_W || CVPixelBufferGetHeight(img)!=TFT_H ||
        CVPixelBufferGetPlaneCount(img)!=2 ||
        CVPixelBufferGetWidthOfPlane(img,0)!=TFT_W || CVPixelBufferGetHeightOfPlane(img,0)!=TFT_H ||
        CVPixelBufferGetWidthOfPlane(img,1)!=TFT_W/2 || CVPixelBufferGetHeightOfPlane(img,1)!=TFT_H/2 ||
        CVPixelBufferLockBaseAddress(img,kCVPixelBufferLock_ReadOnly)!=kCVReturnSuccess) {
        d->failed=true;
        return;
    }
    const uint8_t *y=CVPixelBufferGetBaseAddressOfPlane(img,0);
    const uint8_t *uv=CVPixelBufferGetBaseAddressOfPlane(img,1);
    size_t ys=CVPixelBufferGetBytesPerRowOfPlane(img,0);
    size_t uvs=CVPixelBufferGetBytesPerRowOfPlane(img,1);
    if (!y || !uv || ys<TFT_W || uvs<TFT_W || ys>16384 || uvs>16384) {
        d->failed=true;
    } else {
        uint8_t *out=d->cache->frames[i], *u=out+TFT_Y, *v=u+TFT_Y/4;
        for (unsigned row=0; row<TFT_H; ++row) memcpy(out+TFT_W*row,y+ys*row,TFT_W);
        for (unsigned row=0; row<TFT_H/2; ++row) {
            const uint8_t *src=uv+row*uvs;
            for (unsigned x=0; x<TFT_W/2; ++x) {
                u[row*(TFT_W/2)+x]=src[2*x];
                v[row*(TFT_W/2)+x]=src[2*x+1];
            }
        }
        ++d->count;
    }
    if (CVPixelBufferUnlockBaseAddress(img,kCVPixelBufferLock_ReadOnly)!=kCVReturnSuccess) d->failed=true;
}

static bool decode_one(VTDecompressionSessionRef session, CMVideoFormatDescriptionRef fmt,
                       TFTBootCache *c, unsigned i) {
    CMBlockBufferRef block=NULL;
    CMSampleBufferRef sample=NULL;
    size_t size=c->pos[i+1]-c->pos[i];
    CMSampleTimingInfo t={CMTimeMake(1,15),CMTimeMake(i,15),CMTimeMake(i,15)};
    OSStatus err=CMBlockBufferCreateWithMemoryBlock(NULL,c->movie+c->pos[i],size,kCFAllocatorNull,
                                                    NULL,0,size,0,&block);
    if (!err) err=CMSampleBufferCreateReady(NULL,block,fmt,1,1,&t,1,&size,&sample);
    /* Flags zero means synchronous callbacks and no temporal processing. */
    if (!err) err=VTDecompressionSessionDecodeFrame(session,sample,0,c->frames[i],NULL);
    if (sample) CFRelease(sample);
    if (block) CFRelease(block);
    return err==noErr;
}

static bool decode_boot(TFTBootCache *c) {
    const uint8_t *sets[]={c->movie+TFT_AVCC+16,c->movie+TFT_AVCC+44};
    size_t sizes[]={25,4};
    CMVideoFormatDescriptionRef fmt=NULL;
    if (CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL,2,sets,sizes,4,&fmt)!=noErr) return false;
    CMVideoDimensions sz=CMVideoFormatDescriptionGetDimensions(fmt);
    TFTDecode d={.cache=c};
    VTDecompressionOutputCallbackRecord cb={on_frame,&d};
    VTDecompressionSessionRef session=NULL;
    NSDictionary *spec=@{(__bridge NSString *)kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder:@YES};
    NSDictionary *pix=@{(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
    bool ok=sz.width==TFT_W && sz.height==TFT_H &&
        VTDecompressionSessionCreate(NULL,fmt,(__bridge CFDictionaryRef)spec,(__bridge CFDictionaryRef)pix,
                                     &cb,&session)==noErr;
    if (session) {
#ifdef TFT_BOOT_TEST
        CFTypeRef hw=NULL;
        VTSessionCopyProperty(session,kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,NULL,&hw);
        fprintf(stderr,"VT Hardware=%d, %dx%d\n",hw && CFEqual(hw,kCFBooleanTrue),sz.width,sz.height);
        if (hw) CFRelease(hw);
#endif
        for (unsigned i=0; i<TFT_N && ok && !d.failed; ++i) ok=decode_one(session,fmt,c,i);
        if (ok) ok=VTDecompressionSessionFinishDelayedFrames(session)==noErr;
        if (VTDecompressionSessionWaitForAsynchronousFrames(session)!=noErr) ok=false;
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
    } else ok=false;
    CFRelease(fmt);
    return ok && !d.failed && d.count==TFT_N;
}

void tft_boot_load(const uint8_t *flash, size_t length) {
    tft_boot_release();
    const uint8_t *file=boot_file(flash,length);
    if (!file) return;
    TFTBootCache *c=calloc(1,sizeof(*c));
    if (!c) return;
    memcpy(c->movie,file,TFT_MP4);
    @autoreleasepool {
        @try {
            if (movie_index(c) && decode_boot(c)) tftBoot=c;
        } @catch (NSException *exception) {
            (void)exception;
        }
    }
    if (tftBoot!=c) free(c);
}
