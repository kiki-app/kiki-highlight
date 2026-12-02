/* kh.h - Kiki highlight C API.
 *
 * Link against libkh.a, libkh.so, or libkh.dylib.
 *
 * The scanner emits spans tagged by importance. Callers decide how
 * to render them. See README.md for the library's model.
 */
#ifndef KH_H
#define KH_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    KH_TOP    = 0,
    KH_HIGH   = 1,
    KH_NORMAL = 2,
    KH_LOW    = 3,
    KH_BOTTOM = 4
};

/* Invoked once per decoration.
 *   user_data - opaque pointer passed to kh_scan.
 *   start, end - byte offsets into the source text.
 *   tag - one of the KH_* values.
 *
 * Decorations with tag KH_NORMAL are never emitted.
 */
typedef void (*kh_emit_fn)(void *user_data,
                           uint32_t start,
                           uint32_t end,
                           int tag);

/* Scan src[0..src_len] as lang (name or extension, case-insensitive,
 * e.g. "python", "py", "c", "rust") and call emit for each decoration.
 *
 * Returns:
 *   0 - success
 *   1 - unknown language (or lang is NULL)
 *   2 - allocation or input error (e.g. src_len > UINT32_MAX, or src is NULL with src_len > 0)
 */
int kh_scan(const char *lang,
            const char *src,
            size_t src_len,
            kh_emit_fn emit,
            void *user_data);

#ifdef __cplusplus
}
#endif

#endif /* KH_H */
