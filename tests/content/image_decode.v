module main

import neomys

// The carrier loader decodes GLB pages on a worker. This covers the renderer-free decoder it uses:
// dimensions from the real PNG, tightly packed RGBA, and explicit rejection of empty input.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	page := $embed_file('../assets/font_page.png')
	mut bytes := []u8{len: page.len}
	unsafe {
		vmemcpy(bytes.data, page.data(), page.len)
	}
	decoded := neomys.decode_image_rgba(bytes)!
	if decoded.width != 8 || decoded.height != 8 {
		return error('decoded ${decoded.width}x${decoded.height}, expected 8x8')
	}
	if decoded.rgba.len != 8 * 8 * 4 {
		return error('decoded ${decoded.rgba.len} RGBA bytes, expected 256')
	}
	mut empty_error := ''
	if _ := neomys.decode_image_rgba([]u8{}) {
		return error('empty image data unexpectedly decoded')
	} else {
		empty_error = err.str()
	}
	if !empty_error.contains('empty') {
		return error('empty image error did not name the cause: ${empty_error}')
	}
	println('image decode: 8x8 RGBA and empty-input error ok')
}
