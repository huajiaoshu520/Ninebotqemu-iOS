#include <glib.h>
#include <gmodule.h>
int main(void) {
 GString *s=g_string_new("QEMU"); g_string_append(s,"-iOS");
 GHashTable *h=g_hash_table_new(g_str_hash, g_str_equal);
 g_hash_table_insert(h,s->str,"ok");
 if(!g_module_supported() || !g_regex_match_simple("ios$",s->str,G_REGEX_CASELESS,0) || !g_hash_table_contains(h, "QEMU-iOS")) return 1;
 g_hash_table_destroy(h);
 g_string_free(s, TRUE);
 g_print("GLib %u.%u.%u OK\n",glib_major_version,glib_minor_version,glib_micro_version);
 return 0;
}
