/*
 * Minimal littlefs v2.0 metadata for the emulated /data volume. The 2.6.2
 * resource manager otherwise treats an empty disk as a first boot and
 * suppresses the movie. Only seed the two preferences on the volatile
 * second flash. Never modify the imported image or the file backing flash1.
 */
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <assert.h>
#include <zlib.h>

enum { BOOT_DATA = 0x300000, BOOT_BLOCK = 4096, BOOT_PAGE = 256,
       BOOT_BLOCKS = 0xcfb, BOOT_END = BOOT_DATA + BOOT_BLOCKS * BOOT_BLOCK };
_Static_assert(BOOT_END == 0xffb000, "The data volume must end before calibration");

typedef struct {
    uint8_t bytes[BOOT_PAGE];
    unsigned length;
    uint32_t previous;
} BootRecord;

static void boot_le32(BootRecord *r, uint32_t value)
{
    assert(r->length <= BOOT_PAGE - 4);
    for (unsigned i = 0; i < 4; i++) {
        r->bytes[r->length++] = value >> (8 * i);
    }
}

/* Tags are written big-endian and XORed with the preceding tag. */
static void boot_tag(BootRecord *r, unsigned type, unsigned id, unsigned size)
{
    uint32_t tag = (type << 20) | (id << 10) | size;
    boot_le32(r, __builtin_bswap32(tag ^ r->previous));
    r->previous = tag;
}

static void boot_text(BootRecord *r, unsigned type, unsigned id, const char *value)
{
    unsigned n = strlen(value);
    boot_tag(r, type, id, n);
    assert(r->length + n <= BOOT_PAGE - 8);
    memcpy(r->bytes + r->length, value, n);
    r->length += n;
}

static void boot_record(BootRecord *r, unsigned revision, bool root, bool fast)
{
    memset(r->bytes, 0xff, BOOT_PAGE);
    r->length = 0;
    r->previous = UINT32_MAX;
    boot_le32(r, revision);
    if (root) {
        boot_text(r, 0xff, 0, "littlefs");
        boot_tag(r, 0x201, 0, 24);
        const uint32_t superblock[] = {0x20000, BOOT_BLOCK, BOOT_BLOCKS, 96, 0x7fffffff, 1022};
        for (unsigned i = 0; i < 6; ++i) {
            boot_le32(r, superblock[i]);
        }
        boot_text(r, 2, 1, "configs");
        boot_tag(r, 0x200, 1, 8); /* Directory pair. */
        boot_le32(r, 2);
        boot_le32(r, 3);
        boot_tag(r, 0x600, 1023, 8); /* Soft tail to the same pair. */
        boot_le32(r, 2);
        boot_le32(r, 3);
    } else {
        boot_text(r, 1, 0, "boot_anim_hide_once.conf");
        boot_text(r, 0x201, 0, "boot_anim_hide_once_config_data=0x1\n");
        boot_text(r, 1, 1, "boot_anim_mode.conf");
        boot_text(r, 0x201, 1, fast ? "boot_anim_mode_config_data=0x1\n"
                                    : "boot_anim_mode_config_data=0x0\n");
    }
    boot_tag(r, 0x500, 1023, BOOT_PAGE - 4 - r->length);
    boot_le32(r, (uint32_t)crc32(0, r->bytes, r->length) ^ UINT32_MAX);
}

static bool boot_erased(const uint8_t *p, size_t length)
{
    for (size_t i = 0; i < length; ++i) {
        if (p[i] != 0xff) {
            return false;
        }
    }
    return true;
}

/* Called while both guest CPUs are stopped, after any firmware reload.
 * Never reformat an existing volume. Only replace our own initial commit,
 * leaving subsequent guest settings and the font/calibration areas intact.
 */
static void boot_preferences(uint8_t *flash, size_t length, int mode)
{
    if (!flash || (mode != 0 && mode != 1) || length != 16 * 1024 * 1024) {
        return;
    }
    uint8_t *root = flash + BOOT_DATA;
    uint8_t *configs = root + 2 * BOOT_BLOCK;
    BootRecord record;
    if (boot_erased(root, 4 * BOOT_BLOCK)) {
        for (unsigned i = 0; i < 2; ++i) {
            boot_record(&record, i, true, false);
            memcpy(root + i * BOOT_BLOCK, record.bytes, BOOT_PAGE);
        }
    } else {
        /* The guest rotates the root pair during startup. Only the exact
         * settings page being replaced must match our previous commit. */
        boot_record(&record, 0, false, !mode);
        if (memcmp(configs, record.bytes, BOOT_PAGE) != 0) {
            return;
        }
    }
    boot_record(&record, 0, false, mode);
    memcpy(configs, record.bytes, BOOT_PAGE);
}
