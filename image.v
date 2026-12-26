module neomys

import stbi
import time

// Loads an image file (PNG, JPEG, TGA or BMP through stb_image) and uploads it as a texture. Pixels
// arrive top row first, matching create_texture_with_options; OBJ loaders that use bottom-left UVs
// must flip v, as load_obj_model does. Decoding is blocking: call it during setup, not per frame.
pub fn (mut r Renderer) load_texture_file(path string, options TextureOptions) !Texture {
	return r.load_texture_file_inner(path, options) or {
		debug_log('texture ${path} · ${err}')
		return err
	}
}

fn (mut r Renderer) load_texture_file_inner(path string, options TextureOptions) !Texture {
	if r.destroyed {
		return error('load_texture_file called after destroy')
	}
	started := time.now()
	img := stbi.load(path, stbi.LoadParams{
		desired_channels: 4
	})!
	defer {
		img.free()
	}
	texture := r.upload_decoded_image(&img, path, options)!
	debug_log('texture ${path} · ${img.width}x${img.height} RGBA · ${img.width * img.height * 4 / 1024} KiB · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return texture
}

// Decodes an in-memory image and uploads it as a texture. Used for glTF images embedded in GLB
// bufferViews or data URIs, where there is no file path to hand to load_texture_file.
pub fn (mut r Renderer) load_texture_memory(data []u8, label string, options TextureOptions) !Texture {
	return r.load_texture_memory_inner(data, label, options) or {
		debug_log('texture ${label} · ${err}')
		return err
	}
}

fn (mut r Renderer) load_texture_memory_inner(data []u8, label string, options TextureOptions) !Texture {
	if r.destroyed {
		return error('load_texture_memory called after destroy')
	}
	if data.len == 0 {
		return error('load_texture_memory: image data is empty')
	}
	started := time.now()
	img := stbi.load_from_memory(data.data, data.len, stbi.LoadParams{
		desired_channels: 4
	})!
	defer {
		img.free()
	}
	texture := r.upload_decoded_image(&img, label, options)!
	debug_log('texture ${label} · ${img.width}x${img.height} RGBA · ${img.width * img.height * 4 / 1024} KiB · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return texture
}

// Decodes image bytes to tightly packed RGBA without touching the renderer. A loading worker can
// call this off the main thread, then hand the pixels to stream_texture_options so the upload is
// budgeted across frames instead of blocking one frame on decode, staging and a queue idle wait.
pub struct DecodedImage {
pub:
	width  int
	height int
	rgba   []u8
}

// Decodes image bytes to tightly packed RGBA without using the renderer. A worker thread can decode
// off the main thread before a budgeted upload.
pub fn decode_image_rgba(data []u8) !DecodedImage {
	if data.len == 0 {
		return error('decode_image_rgba: image data is empty')
	}
	img := stbi.load_from_memory(data.data, data.len, stbi.LoadParams{
		desired_channels: 4
	})!
	defer {
		img.free()
	}
	if img.width <= 0 || img.height <= 0 {
		return error('decode_image_rgba: image decoded to ${img.width}x${img.height}')
	}
	if img.nr_channels != 4 || img.data == unsafe { nil } {
		return error('decode_image_rgba: image did not decode to RGBA')
	}
	byte_count := img.width * img.height * 4
	mut rgba := []u8{len: byte_count}
	unsafe {
		vmemcpy(rgba.data, img.data, byte_count)
	}
	return DecodedImage{
		width:  img.width
		height: img.height
		rgba:   rgba
	}
}

// Uploads decoded RGBA pixels from the decoder buffer directly into a new texture. The decoder
// allocation stays alive until the blocking upload returns, so no intermediate RGBA copy is needed.
fn (mut r Renderer) upload_decoded_image(img &stbi.Image, label string, options TextureOptions) !Texture {
	if img.width <= 0 || img.height <= 0 {
		return error('texture ${label} decoded to ${img.width}x${img.height}')
	}
	if img.nr_channels != 4 || img.data == unsafe { nil } {
		return error('texture ${label} did not decode to RGBA')
	}
	byte_count := img.width * img.height * 4
	debug_log('upload ${label} · ${img.width}x${img.height} · filter=${options.filter} mipmaps=${options.mipmaps}')
	return r.create_texture_from_pixels(u32(img.width), u32(img.height), img.data, byte_count, options)
}
