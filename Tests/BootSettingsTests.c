#include <stdio.h>
#include "../Native/ios-boot-settings.inc"

static uint8_t flash[16 * 1024 * 1024], saved[sizeof flash];

int main(void)
{
    const size_t n = sizeof flash;
    uint8_t *configs = flash + BOOT_DATA + 2 * BOOT_BLOCK;
    memset(flash + BOOT_DATA, 0xff, BOOT_END - BOOT_DATA);
    memcpy(saved, flash, n);
    boot_preferences(flash, n, -1);  /* 2.5.x */
    boot_preferences(flash, n - 1, 1);
    assert(!memcmp(flash, saved, n));

    /* Never initialise a volume with unrelated settings. */
    flash[BOOT_DATA] = 42;
    boot_preferences(flash, n, 0);
    flash[BOOT_DATA] = 0xff;
    assert(!memcmp(flash, saved, n));

    boot_preferences(flash, n, 1);
    assert(!memcmp(flash, saved, BOOT_DATA));
    assert(!memcmp(flash + BOOT_END, saved + BOOT_END, n - BOOT_END));
    /* Simulate a root rotation and subsequent appends by the guest. */
    flash[BOOT_DATA] ^= 1;
    configs[BOOT_PAGE] = 0x7e;
    memcpy(saved, flash, n);
    boot_preferences(flash, n, 1);
    assert(!memcmp(flash, saved, n));
    boot_preferences(flash, n, 0);
    assert(memcmp(configs, saved + (configs - flash), BOOT_PAGE));
    assert(configs[BOOT_PAGE] == 0x7e);
    boot_preferences(flash, n, 1);
    assert(!memcmp(flash, saved, n));

    /* Decline an unrecognised config directory. */
    configs[0] ^= 1;
    boot_preferences(flash, n, 0);
    configs[0] ^= 1;
    assert(!memcmp(flash, saved, n));
    puts("PASS boot preferences and virtual volume isolation");
    return 0;
}
