#include <ffi.h>
#include <pixman.h>
#include <stdio.h>
#include <stdint.h>
static uint32_t plus(uint32_t a, uint32_t b) { return a+b; }
int main(void) {
    ffi_type *types[2]={&ffi_type_uint32,&ffi_type_uint32};
    uint32_t a=421, b=433;
    void *args[2]={&a,&b};
    ffi_cif cif;
    ffi_arg result=0;
    if (ffi_prep_cif(&cif,FFI_DEFAULT_ABI,2,&ffi_type_uint32,types)!=FFI_OK) return 1;
    ffi_call(&cif, FFI_FN(plus), &result, args);
    if (result!=854) return 2;
    pixman_image_t *pic=pixman_image_create_bits(PIXMAN_x8r8g8b8,(int)result,480,NULL,0);
    if (!pic) return 3;
    int good=pixman_image_get_width(pic)==854 && pixman_image_get_height(pic)==480;
    printf("libffi %lu pixman %s panel %dx%d\n",(unsigned long)result,pixman_version_string(),pixman_image_get_width(pic),pixman_image_get_height(pic));
    pixman_image_unref(pic);
    return !good;
}
