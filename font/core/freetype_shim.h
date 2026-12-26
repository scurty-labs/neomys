#ifndef NEOMYS_FONT_FREETYPE_SHIM_H
#define NEOMYS_FONT_FREETYPE_SHIM_H

#include <stdint.h>

typedef struct {
	int32_t width;
	int32_t rows;
	int32_t pitch;
	int32_t left;
	int32_t top;
	float advance_x;
	int32_t pixel_mode;
	uint32_t glyph_index;
	unsigned char *pixels;
} NeomysFontGlyph;

typedef struct {
	float height;
	float ascender;
	float descender;
} NeomysFontMetrics;

int neomys_font_ft_init(void **library);
int neomys_font_ft_open(void *library, const char *path, void **face);
int neomys_font_ft_open_memory(void *library, const unsigned char *data, int32_t size, void **face);
int neomys_font_ft_set_size(void *face, float pixel_size);
int neomys_font_ft_load_glyph(void *face, uint32_t codepoint, int flags, NeomysFontGlyph *out);
int neomys_font_ft_kerning(void *face, uint32_t left, uint32_t right, float *x);
int neomys_font_ft_metrics(void *face, NeomysFontMetrics *out);
void neomys_font_ft_done_face(void *face);
void neomys_font_ft_done(void *library);
const char *neomys_font_ft_error_string(int code);

#endif
