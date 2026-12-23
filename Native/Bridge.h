#include <stdint.h>
#include <zlib.h>
int tft_run(int argc,char **argv);
int tft_ready(void);
void tft_reset(int reload);
void tft_set_boot_mode(int mode);
uint64_t tft_frame(uint32_t *dest, uint64_t last);
uint64_t tft_display_frame(uint32_t *dest, uint64_t last, double tick);
