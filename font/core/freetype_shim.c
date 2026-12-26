#include "freetype_shim.h"

#include <ft2build.h>
#include FT_FREETYPE_H

#include <string.h>

int neomys_font_ft_init(void **library) {
	if (library == NULL) {
		return -1;
	}
	return (int)FT_Init_FreeType((FT_Library *)library);
}

int neomys_font_ft_open(void *library, const char *path, void **face) {
	if (library == NULL || path == NULL || face == NULL) {
		return -1;
	}
	return (int)FT_New_Face((FT_Library)library, path, 0, (FT_Face *)face);
}

int neomys_font_ft_open_memory(void *library, const unsigned char *data, int32_t size, void **face) {
	if (library == NULL || data == NULL || size <= 0 || face == NULL) {
		return -1;
	}
	return (int)FT_New_Memory_Face((FT_Library)library, data, (FT_Long)size, 0, (FT_Face *)face);
}

int neomys_font_ft_set_size(void *face, float pixel_size) {
	if (face == NULL || pixel_size <= 0.0f) {
		return -1;
	}
	FT_F26Dot6 size = (FT_F26Dot6)(pixel_size * 64.0f + 0.5f);
	return (int)FT_Set_Char_Size((FT_Face)face, 0, size, 72, 72);
}

int neomys_font_ft_load_glyph(void *face, uint32_t codepoint, int flags, NeomysFontGlyph *out) {
	if (face == NULL || out == NULL) {
		return -1;
	}
	memset(out, 0, sizeof(*out));
	FT_Face f = (FT_Face)face;
	FT_UInt index = FT_Get_Char_Index(f, (FT_ULong)codepoint);
	if (index == 0) {
		return 1;
	}
	FT_Error err = FT_Load_Glyph(f, index, (FT_Int32)flags | FT_LOAD_RENDER);
	if (err != 0) {
		return (int)err;
	}
	FT_GlyphSlot slot = f->glyph;
	out->width = (int32_t)slot->bitmap.width;
	out->rows = (int32_t)slot->bitmap.rows;
	out->pitch = (int32_t)slot->bitmap.pitch;
	out->left = slot->bitmap_left;
	out->top = slot->bitmap_top;
	out->advance_x = (float)slot->advance.x / 64.0f;
	out->pixel_mode = (int32_t)slot->bitmap.pixel_mode;
	out->glyph_index = (uint32_t)index;
	out->pixels = slot->bitmap.buffer;
	return 0;
}

int neomys_font_ft_kerning(void *face, uint32_t left, uint32_t right, float *x) {
	if (face == NULL || x == NULL) {
		return -1;
	}
	FT_Vector vector;
	memset(&vector, 0, sizeof(vector));
	FT_Error err = FT_Get_Kerning((FT_Face)face, (FT_UInt)left, (FT_UInt)right,
		FT_KERNING_DEFAULT, &vector);
	*x = (float)vector.x / 64.0f;
	return (int)err;
}

int neomys_font_ft_metrics(void *face, NeomysFontMetrics *out) {
	if (face == NULL || out == NULL) {
		return -1;
	}
	FT_Face f = (FT_Face)face;
	if (f->size == NULL) {
		return -1;
	}
	FT_Size_Metrics m = f->size->metrics;
	out->height = (float)m.height / 64.0f;
	out->ascender = (float)m.ascender / 64.0f;
	out->descender = (float)m.descender / 64.0f;
	return 0;
}

void neomys_font_ft_done_face(void *face) {
	if (face != NULL) {
		FT_Done_Face((FT_Face)face);
	}
}

void neomys_font_ft_done(void *library) {
	if (library != NULL) {
		FT_Done_FreeType((FT_Library)library);
	}
}

const char *neomys_font_ft_error_string(int code) {
	switch (code) {
		case 0: return "ok";
		case 1: return "missing glyph";
		case 2: return "invalid argument";
		case 3: return "cannot open font";
		case 4: return "unknown font format";
		case 5: return "invalid font file";
		case 6: return "could not load glyph";
		case 7: return "invalid character size";
		default: return "font error";
	}
}
