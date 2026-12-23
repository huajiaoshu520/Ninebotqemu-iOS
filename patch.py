from pathlib import Path
def patch(f,edits):
 s=Path('QEMU-src',f).read_text()
 for a,b in edits:
  assert a in s,a
  s=s.replace(a,b)
 p=Path('Native',Path(f).name)
 if not p.exists() or p.read_text()!=s:p.write_text(s)
patch('block/file-posix.c',[('#include <sys/ioctl.h>','#include <sys/ioctl.h>\n#include <sys/mount.h>')])
patch('tcg/region.c',[('if (!splitwx) {\n        flags |= MAP_JIT;\n    }','''#ifndef CONFIG_TCG_INTERPRETER
    if (!splitwx) {
        flags |= MAP_JIT;
    }
#endif''')])
patch('hw/arm/bes2003_tft.c',[('#include "qemu/osdep.h"','''#include "qemu/osdep.h"
#include "exec/translation-block.h"
extern int tft_needs_load(void);
extern void tft_apply_boot_mode(uint8_t *, size_t);
extern void tft_avc_reset(const uint8_t *, size_t);
extern void tft_present(const uint32_t*,unsigned,unsigned,unsigned);'''),('    dpy_gfx_update_full(d->con);','    tft_present(out,ow,oh,ostride);\n    dpy_gfx_update_full(d->con);'),
('static void lcdc_scanout(BesDisplay *d)', '#include "ios-lcd.inc"\nstatic void lcdc_scanout(BesDisplay *d)'),
('    if (width != d->pw || height != d->ph) {', """    if (phone_scanout(d,width,height)) return;
    phone.valid=false;
    if (width != d->pw || height != d->ph) {"""),
('    d->scan_pending = false;\n    timer_del(d->scan_timer);','    phone.valid=false;\n    d->scan_pending = false;\n    timer_del(d->scan_timer);'),
('static void bes_machine_reset(void *opaque)','static void load_flash(MemoryRegion *, const char *);\nstatic void bes_machine_reset(void *opaque)'),
('    bootmode = s->aon->v[0x38 >> 2];','''    if (tft_needs_load()) {
        load_flash(&s->flash0, s->flash0_path);
        load_flash(&s->flash1, s->flash1_path);
        /* load_flash replaces backing RAM directly, bypassing the QEMU
         * write path. Drop cached code for all aliases before CPUs resume. */
        MemoryRegion *images[] = { &s->flash0, &s->flash1 };
        for (unsigned i = 0; i < ARRAY_SIZE(images); ++i) {
            ram_addr_t start = memory_region_get_ram_addr(images[i]);
            tb_invalidate_phys_range(NULL, start, start + memory_region_size(images[i]) - 1);
        }
    }
    tft_apply_boot_mode(memory_region_get_ram_ptr(&s->flash1), memory_region_size(&s->flash1));
    tft_avc_reset(flash,16 * MiB);
    bootmode = s->aon->v[0x38 >> 2];''')])
patch('target/arm/tcg/translate.c', [
 ('static void arm_tr_translate_insn(DisasContextBase *dcbase, CPUState *cpu)', '#include "ios-pixel.inc"\nstatic void arm_tr_translate_insn(DisasContextBase *dcbase, CPUState *cpu)'),
 ('    disas_arm_insn(dc, insn);','    ios_pixel_batch(dc,false);\n    disas_arm_insn(dc, insn);'),
 ('    if (is_16bit) {\n        disas_thumb_insn(dc, insn);', '    ios_pixel_batch(dc,true);\n    if (is_16bit) {\n        disas_thumb_insn(dc, insn);')])
