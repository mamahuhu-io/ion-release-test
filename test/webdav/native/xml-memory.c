/* Standalone parser allocation measurement. Hooks are never installed in production. */
#include <libxml/parser.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef union { max_align_t alignment; size_t bytes; } Header;
static size_t live, peak;
static void *allocate(size_t size) {
    Header *h = malloc(sizeof(*h) + size);
    if (!h) return NULL;
    h->bytes = size; live += size; if (live > peak) peak = live;
    return h + 1;
}
static void release(void *ptr) {
    if (!ptr) return;
    Header *h = (Header *)ptr - 1; live -= h->bytes; free(h);
}
static void *resize(void *ptr, size_t size) {
    if (!ptr) return allocate(size);
    Header *old = (Header *)ptr - 1;
    size_t previous = old->bytes;
    Header *h = realloc(old, sizeof(*h) + size);
    if (!h) return NULL;
    h->bytes = size; live = live - previous + size; if (live > peak) peak = live;
    return h + 1;
}
static char *duplicate(const char *s) { size_t n = strlen(s) + 1; char *p = allocate(n); if (p) memcpy(p, s, n); return p; }
static int event(void *user, int kind, const uint8_t *a, size_t an, const uint8_t *b, size_t bn) {
    (void)user; (void)kind; (void)a; (void)an; (void)b; (void)bn; return 1;
}
extern int ion_dav_xml_events(const uint8_t *, size_t, void *, int (*)(void *, int, const uint8_t *, size_t, const uint8_t *, size_t));
int main(int argc, char **argv) {
    if (xmlMemSetup(release, allocate, resize, duplicate)) return 2;
    for (int i = 1; i < argc; i++) {
        FILE *f = fopen(argv[i], "rb"); if (!f) return 3;
        uint8_t bytes[65537]; size_t count = fread(bytes, 1, sizeof(bytes), f); fclose(f);
        (void)ion_dav_xml_events(bytes, count, NULL, event);
    }
    xmlCleanupParser();
    printf("{\"xml_peak_allocated_bytes\":%zu,\"xml_live_bytes_after_cleanup\":%zu,\"samples\":%d}\n", peak, live, argc - 1);
    return peak > 4 * 1024 * 1024 || live != 0;
}
