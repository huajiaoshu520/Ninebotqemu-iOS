#include "qemu/osdep.h"
#include "qemu-main.h"
#include "qemu/main-loop.h"
#include "system/replay.h"
#include "system/system.h"
#include "system/runstate.h"
#include "qemu/atomic.h"
#include "ios-boot-settings.inc"

static int boot_mode = -1;
void tft_set_boot_mode(int mode) { qatomic_set(&boot_mode, mode); }
void tft_apply_boot_mode(uint8_t *flash, size_t length)
{
    boot_preferences(flash, length, qatomic_read(&boot_mode));
}

// A single embedded instance. Firmware replacement happens while the CPUs are stopped at reset.
int (*qemu_main)(void);
static int running, pending_load;
static pthread_mutex_t fb_mutex = PTHREAD_MUTEX_INITIALIZER;
static uint32_t fb[854*480];
static uint64_t stamp;

/* The emulated panel scans at about 43 Hz. The 15 Hz movie therefore
 * arrives in 2- or 3-scan intervals. Keep the two previous scanouts to
 * align these real guest frames to iOS display ticks. Never sleep here,
 * queue the UI behind the movie, or hold late frames for catch-up. */
static unsigned movie_left;
static double movie_origin, movie_due;
typedef struct MovieScan {
    double due;
    uint64_t id;
    uint32_t pixels[854*480];
} MovieScan;
static MovieScan *history;
void tft_boot_clock(bool armed);
void tft_boot_clock(bool armed) {
    pthread_mutex_lock(&fb_mutex);
    free(history);
    history=armed ? calloc(2,sizeof(*history)) : NULL;
    movie_left=history ? 30 : 0;
    movie_due = movie_origin = 0;
    pthread_mutex_unlock(&fb_mutex);
}

void tft_present(const uint32_t *src, unsigned w,unsigned h,unsigned pitch) {
    if (w!=854 || h!=480 || pitch<w) return;
    /* There is only one producer. Readers never modify fb or stamp. */
    if (stamp && pitch==854 && memcmp(fb,src,sizeof(fb))==0) return;
    pthread_mutex_lock(&fb_mutex);
    if (history && movie_due && movie_left) {
        MovieScan *prev=&history[stamp&1];
        prev->due=movie_due;
        prev->id=stamp;
        memcpy(prev->pixels,fb,sizeof(fb));
    }
    if(pitch==854)memcpy(fb,src,sizeof(fb));
    else for(int y=0;y<480;y++)memcpy(fb+854*y,src+pitch*y,854*4);
    movie_due=0;
    if (movie_left) {
        double now=(double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW)*1e-9;
        if (movie_left==30) movie_origin=now+0.040;
        double deadline=movie_origin+(30-movie_left)/15.0;
        if (deadline<now-0.050 || deadline>now+0.090) {
            movie_left=0;
        } else {
            movie_due=deadline;
            --movie_left;
        }
    }
    if (history && !movie_due) {
        free(history);
        history=NULL;
    }
    stamp++;
    pthread_mutex_unlock(&fb_mutex);
}
uint64_t tft_display_frame(uint32_t *dest, uint64_t last, double tick) {
    if (last) {
        if (pthread_mutex_trylock(&fb_mutex)) return last;
    } else {
        pthread_mutex_lock(&fb_mutex);
    }
    const uint32_t *pixels=fb;
    uint64_t result=stamp;
    if (tick>0 && last && last<stamp && movie_due) {
        double deadline=movie_due;
        if (history && stamp-last>=2 && stamp-last<=3) {
            MovieScan *next=&history[(last+1)&1];
            if (next->id==last+1 && tick-next->due<0.080) {
                result=next->id;
                deadline=next->due;
                pixels=next->pixels;
            }
        }
        if (tick<deadline && deadline-tick<0.115) result=last;
    }
    if (result && result!=last) memcpy(dest,pixels,sizeof(fb));
    pthread_mutex_unlock(&fb_mutex);
    return result;
}
uint64_t tft_frame(uint32_t *dest, uint64_t last) {
    return tft_display_frame(dest,last,0);
}
int tft_needs_load(void){return qatomic_xchg(&pending_load,0);}
int tft_ready(void){return qatomic_read(&running);}
void tft_reset(int reload){
    if (!tft_ready()) return;
    if (reload) qatomic_set(&pending_load,1);
    qemu_system_reset_request(SHUTDOWN_CAUSE_HOST_QMP_SYSTEM_RESET);
}
int tft_run(int argc, char **argv){
    qemu_init(argc,argv);
    qatomic_set(&running,1);
    int result=qemu_main_loop();
    qatomic_set(&running,0);
    bql_unlock();
    replay_mutex_unlock();
    return result;
}
