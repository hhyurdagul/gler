// kb_text_shape for wasm32: no C runtime; Odin's wasm runtime provides these.
void *memset(void *dst, int c, __SIZE_TYPE__ n);
void *memcpy(void *dst, const void *src, __SIZE_TYPE__ n);
void *memmove(void *dst, const void *src, __SIZE_TYPE__ n);
#define KBTS_MEMSET memset
#define KBTS_MEMCPY memcpy
#define KBTS_MEMMOVE memmove
#define KB_TEXT_SHAPE_NO_CRT
#define KB_TEXT_SHAPE_IMPLEMENTATION
#include "kb_text_shape.h"
