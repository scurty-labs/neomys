module main

import neomys
import neomys.font as nfont
import os

// BMFont atlas loader: parsing, real advances and kerning, cap metrics for HUD alignment, the
// explicit error cases, and a headless draw that proves the atlas quads reach the target.

const metric_fixture = [
	'info face="Test Face" size=16 bold=0 italic=0 charset="" unicode=1 stretchH=100 smooth=1 aa=4 padding=0,0,0,0 spacing=0,0 outline=0',
	'common lineHeight=7 base=6 scaleW=8 scaleH=8 pages=1 packed=0 alphaChnl=0 redChnl=4 greenChnl=4 blueChnl=4',
	'page id=0 file="test.png"',
	'chars count=7',
	'char id=32 x=0 y=0 width=0 height=0 xoffset=0 yoffset=6 xadvance=3 page=0 chnl=15',
	'char id=63 x=0 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=4 page=0 chnl=15',
	'char id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=15',
	'char id=66 x=4 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=15',
	'char id=72 x=0 y=4 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=15',
	'char id=86 x=4 y=4 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=15',
	'char id=183 x=4 y=4 width=2 height=2 xoffset=0 yoffset=2 xadvance=3 page=0 chnl=15',
	'kernings count=1',
	'kerning first=65 second=86 amount=-1',
].join('\n')

const quad_fixture = [
	'info face="Quad Face" size=16',
	'common lineHeight=8 base=8 scaleW=8 scaleH=8 pages=1 packed=0 alphaChnl=0 redChnl=4 greenChnl=4 blueChnl=4',
	'page id=0 file="quad.png"',
	'chars count=2',
	'char id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=15',
	'char id=66 x=4 y=0 width=4 height=4 xoffset=2 yoffset=2 xadvance=5 page=0 chnl=15',
	'kernings count=1',
	'kerning first=65 second=66 amount=-2',
].join('\n')

const draw_fixture = [
	'info face="Draw Face" size=16',
	'common lineHeight=8 base=8 scaleW=8 scaleH=8 pages=1 packed=0 alphaChnl=0 redChnl=4 greenChnl=4 blueChnl=4',
	'page id=0 file="draw.png"',
	'chars count=2',
	'char id=32 x=0 y=0 width=0 height=0 xoffset=0 yoffset=8 xadvance=4 page=0 chnl=15',
	'char id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=0 xadvance=4 page=0 chnl=15',
].join('\n')

const channel_fixture = [
	'info face="Channel Face" size=16',
	'common lineHeight=8 base=8 scaleW=8 scaleH=8 pages=2 packed=1 alphaChnl=0 redChnl=0 greenChnl=0 blueChnl=0',
	'page id=0 file="font_channels.png"',
	'page id=1 file="font_page_b.png"',
	'chars count=5',
	'char id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=0 xadvance=4 page=0 chnl=4',
	'char id=66 x=0 y=0 width=4 height=4 xoffset=0 yoffset=0 xadvance=4 page=0 chnl=2',
	'char id=67 x=0 y=0 width=4 height=4 xoffset=0 yoffset=0 xadvance=4 page=0 chnl=1',
	'char id=68 x=0 y=0 width=4 height=4 xoffset=0 yoffset=0 xadvance=4 page=0 chnl=8',
	'char id=69 x=0 y=0 width=4 height=4 xoffset=0 yoffset=0 xadvance=4 page=1 chnl=15',
].join('\n')

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect(ok bool, what string) ! {
	if !ok {
		return error(what)
	}
}

fn run() ! {
	parse_and_measure()!
	channels_and_pages_parse()!
	errors_are_explicit()!
	draw()!
	draw_uvs()!
	channels_and_pages_draw()!
	real_bmfont_fixture()!
	println('ok: font atlas parsing, metrics, kerning, pages, channels and draw')
}

fn parse_and_measure() ! {
	data := nfont.parse_font_atlas(metric_fixture)!
	expect(data.face == 'Test Face', 'face name is parsed')!
	expect(data.line_height == 7, 'line height is parsed')!
	expect(data.glyphs.len == 7, 'all seven glyphs are parsed')!

	// 'AV' carries a -1 kerning pair: 5 - 1 + 5.
	expect(data.text_width('AV', 1.0) == 9.0, 'kerning narrows AV to 9')!
	expect(data.text_width('A V', 1.0) == 13.0, 'the space advance is real: 5 + 3 + 5')!
	expect(data.text_width('AB', 1.0) == 10.0, 'adjacent advance is 10')!
	expect(data.text_width('A\nAV', 1.0) == 9.0, 'width is the widest line')!
	// 'Z' is missing, so it falls back to '?' (4 px).
	expect(data.text_width('Z', 1.0) == 4.0, 'missing glyphs advance by the fallback')!
	// UTF-8 input is decoded by codepoint: U+00B7 is one glyph, not two bytes.
	expect(data.text_width('A\u00b7', 1.0) == 8.0, 'non-ASCII codepoints measure as one glyph')!

	metrics := data.metrics()
	expect(metrics.cap_height == 4.0, 'cap height comes from H')!
	expect(metrics.cap_top == 2.0, 'cap top comes from H yoffset')!
	expect(metrics.line_height == 7.0, 'metrics carry the line height')!
	expect(data.line_advance(2.0) == 14.0, 'line advance scales')!
}

fn channels_and_pages_parse() ! {
	data := nfont.parse_font_atlas(channel_fixture)!
	expect(data.page_files.len == 2, 'two pages are parsed')!
	expect(data.page_files[0] == 'font_channels.png', 'page 0 file is kept')!
	expect(data.page_files[1] == 'font_page_b.png', 'page 1 file is kept')!
	expect(data.glyphs.len == 5, 'all channel glyphs are parsed')!
	expect(data.glyphs[65].channel == nfont.FontChannel.red, 'chnl=4 selects red')!
	expect(data.glyphs[66].channel == nfont.FontChannel.green, 'chnl=2 selects green')!
	expect(data.glyphs[67].channel == nfont.FontChannel.blue, 'chnl=1 selects blue')!
	expect(data.glyphs[68].channel == nfont.FontChannel.alpha, 'chnl=8 selects alpha')!
	expect(data.glyphs[69].channel == nfont.FontChannel.alpha,
		'chnl=15 uses the alpha glyph channel from common')!
	expect(data.glyphs[69].page == 1, 'the glyph page id is kept')!

	// Standard BMFont output puts glyph data in RGB and an outline in alpha, but still writes
	// chnl=15. The loader resolves the glyph channel from the common line.
	rgb_page := nfont.parse_font_atlas(metric_fixture.replace('alphaChnl=0 redChnl=4 greenChnl=4 blueChnl=4',
		'alphaChnl=1 redChnl=0 greenChnl=0 blueChnl=0'))!
	expect(rgb_page.glyphs[65].channel == nfont.FontChannel.red,
		'chnl=15 falls back to the glyph channel described in common')!
}

fn errors_are_explicit() ! {
	mut missing := ''
	if _ := nfont.parse_font_atlas('info face="x"\n') {
		return error('a file without common unexpectedly parsed')
	} else {
		missing = err.str()
	}
	expect(missing.contains('common'), 'missing common names the missing line')!

	mut pages := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('pages=1', 'pages=0')) {
		return error('a zero-page atlas unexpectedly parsed')
	} else {
		pages = err.str()
	}
	expect(pages.contains('pages'), 'zero pages are rejected by name')!

	mut page_range := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('page id=0', 'page id=1')) {
		return error('a page outside the declared count unexpectedly parsed')
	} else {
		page_range = err.str()
	}
	expect(page_range.contains('outside'), 'page ids outside the declared count are rejected')!

	mut duplicate_page := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('page id=0 file="test.png"',
		'page id=0 file="test.png"\npage id=0 file="other.png"')) {
		return error('a duplicate page id unexpectedly parsed')
	} else {
		duplicate_page = err.str()
	}
	expect(duplicate_page.contains('twice'), 'duplicate page ids are rejected')!

	mut glyph_page := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=15',
		'id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=1 chnl=15')) {
		return error('a glyph on an undeclared page unexpectedly parsed')
	} else {
		glyph_page = err.str()
	}
	expect(glyph_page.contains('page 1'), 'glyphs on an undeclared page are rejected')!

	mut outside := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('char id=66 x=4 y=0', 'char id=66 x=7 y=0')) {
		return error('an out-of-page glyph unexpectedly parsed')
	} else {
		outside = err.str()
	}
	expect(outside.contains('outside'), 'glyphs outside the page are rejected')!

	mut duplicate := ''
	if _ := nfont.parse_font_atlas(metric_fixture + '\nchar id=65 x=0 y=0 width=1 height=1 xoffset=0 yoffset=0 xadvance=1') {
		return error('a duplicate glyph unexpectedly parsed')
	} else {
		duplicate = err.str()
	}
	expect(duplicate.contains('twice'), 'duplicate glyph ids are rejected')!

	mut wrong_count := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('chars count=7', 'chars count=6')) {
		return error('a wrong char count unexpectedly parsed')
	} else {
		wrong_count = err.str()
	}
	expect(wrong_count.contains('count'), 'a declared/parsed count mismatch is rejected')!

	mut malformed := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('lineHeight=7', 'lineHeight=seven')) {
		return error('a malformed number unexpectedly parsed')
	} else {
		malformed = err.str()
	}
	expect(malformed.contains('not a number'), 'malformed integers are rejected')!

	mut packed := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('packed=0', 'packed=2')) {
		return error('a packed value outside 0..1 unexpectedly parsed')
	} else {
		packed = err.str()
	}
	expect(packed.contains('packed'), 'packed values outside 0..1 are rejected')!

	mut alpha := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('alphaChnl=0', 'alphaChnl=5')) {
		return error('an invalid alphaChnl unexpectedly parsed')
	} else {
		alpha = err.str()
	}
	expect(alpha.contains('alphaChnl'), 'alphaChnl values outside 0..4 are rejected')!

	mut rgb := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('redChnl=4', 'redChnl=9')) {
		return error('an invalid redChnl unexpectedly parsed')
	} else {
		rgb = err.str()
	}
	expect(rgb.contains('redChnl'), 'redChnl values outside 0..4 are rejected')!

	mut channel := ''
	if _ := nfont.parse_font_atlas(metric_fixture.replace('id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=15',
		'id=65 x=0 y=0 width=4 height=4 xoffset=0 yoffset=2 xadvance=5 page=0 chnl=16')) {
		return error('an invalid chnl unexpectedly parsed')
	} else {
		channel = err.str()
	}
	expect(channel.contains('chnl'), 'chnl values outside 0..15 are rejected')!
}

fn draw() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut texture := renderer.create_texture(8, 8, []u8{len: 8 * 8 * 4, init: u8(255)})!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}
	data := nfont.parse_font_atlas(draw_fixture)!
	atlas := nfont.FontAtlas{
		textures: [
			nfont.FontAtlasTexture{
				page:    0
				channel: .alpha
				texture: texture
			},
		]
		data:     data
	}

	// Drawing outside a frame is an explicit error, not silently queued work.
	mut outside := ''
	atlas.draw_text(mut renderer, 0, 0, 1.0, 'A', [f32(1.0), 0, 0, 1]!) or {
		outside = err.str()
	}
	expect(outside.contains('begin_view'), 'font drawing outside a frame is rejected')!

	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	atlas.draw_text(mut renderer, 4, 4, 2.0, 'A', [f32(1.0), 0, 0, 1]!)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()

	// The 4x4 glyph at scale 2 covers x/y 4..12.
	check(pixels, 32, 8, 8, 255, 0, 0, 'glyph centre is tinted red')!
	check(pixels, 32, 2, 2, 0, 0, 0, 'outside the glyph stays background')!
	check(pixels, 32, 13, 8, 0, 0, 0, 'past the glyph advance stays background')!

	// The file loader resolves the page beside the .fnt and reports a missing page instead of
	// uploading an unrelated texture.
	fnt_path := '/tmp/neomys_font_atlas_missing.fnt'
	os.write_file(fnt_path, draw_fixture.replace('draw.png', 'missing.png'))!
	defer {
		os.rm(fnt_path) or {}
	}
	mut missing_page := ''
	if _ := nfont.load_font_atlas(mut renderer, fnt_path) {
		return error('a missing page unexpectedly loaded')
	} else {
		missing_page = err.str()
	}
	expect(missing_page.contains('does not exist'), 'a missing page is reported by path')!

	// The real file and memory loaders decode the embedded PNG page and upload it.
	page_file := $embed_file('../assets/font_page.png')
	mut page_bytes := []u8{len: page_file.len}
	unsafe {
		vmemcpy(page_bytes.data, page_file.data(), page_file.len)
	}
	page_path := '/tmp/neomys_font_page.png'
	fnt_ok := '/tmp/neomys_font_atlas_ok.fnt'
	os.write_file(page_path, page_bytes.bytestr())!
	os.write_file(fnt_ok, draw_fixture.replace('draw.png', 'neomys_font_page.png'))!
	defer {
		os.rm(page_path) or {}
		os.rm(fnt_ok) or {}
	}
	mut from_file := nfont.load_font_atlas(mut renderer, fnt_ok)!
	expect(from_file.textures.len == 1 && from_file.textures[0].texture.width == 8
		&& from_file.textures[0].texture.height == 8, 'file loader uploads the page')!
	from_file.destroy(mut renderer)!

	mismatch_path := '/tmp/neomys_font_atlas_mismatch.fnt'
	os.write_file(mismatch_path, draw_fixture.replace('draw.png', 'neomys_font_page.png').replace('scaleW=8 scaleH=8',
		'scaleW=16 scaleH=16'))!
	defer {
		os.rm(mismatch_path) or {}
	}
	mut mismatch := ''
	if _ := nfont.load_font_atlas(mut renderer, mismatch_path) {
		return error('a page of the wrong size unexpectedly loaded')
	} else {
		mismatch = err.str()
	}
	expect(mismatch.contains('page is 8x8'), 'a page that disagrees with scaleW/scaleH is rejected')!

	mut mismatch_memory := ''
	if _ := nfont.load_font_atlas_memory(mut renderer, draw_fixture.replace('scaleW=8 scaleH=8',
		'scaleW=16 scaleH=16'), page_bytes, 'mismatched page') {
		return error('a memory page of the wrong size unexpectedly loaded')
	} else {
		mismatch_memory = err.str()
	}
	expect(mismatch_memory.contains('page is 8x8'), 'the memory loader checks page dimensions too')!

	mut from_memory := nfont.load_font_atlas_memory(mut renderer, draw_fixture, page_bytes,
		'embedded font page')!
	expect(from_memory.textures.len == 1 && from_memory.textures[0].texture.width == 8,
		'memory loader uploads the page')!
	from_memory.destroy(mut renderer)!
}

fn draw_uvs() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!

	// 8x8 page, four 4x4 quadrants: red, green / blue, yellow.
	mut page := []u8{len: 8 * 8 * 4}
	for y in 0 .. 8 {
		for x in 0 .. 8 {
			i := (y * 8 + x) * 4
			if x < 4 && y < 4 {
				page[i] = 255
			} else if x >= 4 && y < 4 {
				page[i + 1] = 255
			} else if x < 4 {
				page[i + 2] = 255
			} else {
				page[i] = 255
				page[i + 1] = 255
			}
			page[i + 3] = 255
		}
	}
	mut texture := renderer.create_texture(8, 8, page)!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}
	atlas := nfont.FontAtlas{
		textures: [
			nfont.FontAtlasTexture{
				page:    0
				channel: .alpha
				texture: texture
			},
		]
		data:     nfont.parse_font_atlas(quad_fixture)!
	}
	expect(atlas.line_height(2.0) == 16.0, 'line height scales from the parsed line box')!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	// 'A' samples top-left red; -2 kerning plus +2 xoffset starts 'B' at x=5,
	// which samples top-right green; the second 'A' lands one 8 px line down.
	atlas.draw_text(mut renderer, 0, 0, 1.0, 'AB\nA', [f32(1.0), 1.0, 1.0, 1.0]!)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()
	check(pixels, 32, 2, 3, 255, 0, 0, 'first glyph samples its atlas rect')!
	check(pixels, 32, 2, 1, 0, 0, 0, 'yoffset moves the glyph down from the line top')!
	check(pixels, 32, 4, 3, 0, 0, 0, 'xoffset leaves a gap before the second glyph')!
	check(pixels, 32, 6, 3, 0, 255, 0, 'kerning brings the second glyph back')!
	check(pixels, 32, 2, 10, 255, 0, 0, 'newline advances by lineHeight')!
	check(pixels, 32, 2, 7, 0, 0, 0, 'the gap between lines stays background')!
}

fn channels_and_pages_draw() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}

	channels_file := $embed_file('../assets/font_channels.png')
	mut channels_bytes := []u8{len: channels_file.len}
	unsafe {
		vmemcpy(channels_bytes.data, channels_file.data(), channels_file.len)
	}
	second_file := $embed_file('../assets/font_page_b.png')
	mut second_bytes := []u8{len: second_file.len}
	unsafe {
		vmemcpy(second_bytes.data, second_file.data(), second_file.len)
	}

	// One texture is built for each used page/channel pair. Each glyph draws with the coverage
	// from its own channel and page.
	mut atlas := nfont.load_font_atlas_memory_pages(mut renderer, channel_fixture, [
		channels_bytes,
		second_bytes,
	],
		'channel pages')!
	expect(atlas.textures.len == 5, 'one texture is built for every used page and channel')!
	expect(atlas.textures[0].page == 0 && atlas.textures[0].channel == nfont.FontChannel.red,
		'the first texture keeps its page and channel')!
	mut target := renderer.create_render_target(64, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	atlas.draw_text(mut renderer, 0, 0, 2.0, 'ABCDE', [f32(1.0), 1.0, 1.0, 1.0]!)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()
	check_near(pixels, 64, 4, 4, 255, 255, 255, 'red-channel glyph uses red coverage')!
	check_near(pixels, 64, 12, 4, 192, 192, 192, 'green-channel glyph uses green coverage')!
	check_near(pixels, 64, 20, 4, 128, 128, 128, 'blue-channel glyph uses blue coverage')!
	check_near(pixels, 64, 28, 4, 64, 64, 64, 'alpha-channel glyph uses alpha coverage')!
	check_near(pixels, 64, 36, 4, 96, 96, 96, 'page-1 glyph samples page 1')!
	atlas.destroy(mut renderer)!

	mut wrong_pages := ''
	if _ := nfont.load_font_atlas_memory(mut renderer, channel_fixture, channels_bytes, 'single page') {
		return error('a multi-page fnt with one page image unexpectedly loaded')
	} else {
		wrong_pages = err.str()
	}
	expect(wrong_pages.contains('declares 2 page'), 'the single-page memory loader rejects a multi-page fnt')!

	// The file loader reads every page file beside the .fnt and reports a missing page by path.
	page0_path := '/tmp/neomys_font_channels.png'
	page1_path := '/tmp/neomys_font_page_b.png'
	fnt_path := '/tmp/neomys_font_atlas_channels.fnt'
	os.write_file(page0_path, channels_bytes.bytestr())!
	os.write_file(page1_path, second_bytes.bytestr())!
	os.write_file(fnt_path, channel_fixture.replace('font_channels.png', 'neomys_font_channels.png').replace('font_page_b.png',
		'neomys_font_page_b.png'))!
	defer {
		os.rm(page0_path) or {}
		os.rm(page1_path) or {}
		os.rm(fnt_path) or {}
	}
	mut from_file := nfont.load_font_atlas(mut renderer, fnt_path)!
	expect(from_file.textures.len == 5, 'file loader loads both pages and all channels')!
	from_file.destroy(mut renderer)!

	missing_path := '/tmp/neomys_font_atlas_missing_second.fnt'
	os.write_file(missing_path, channel_fixture.replace('font_channels.png', 'neomys_font_channels.png').replace('font_page_b.png',
		'missing_second.png'))!
	defer {
		os.rm(missing_path) or {}
	}
	mut missing_page := ''
	if _ := nfont.load_font_atlas(mut renderer, missing_path) {
		return error('a missing second page unexpectedly loaded')
	} else {
		missing_page = err.str()
	}
	expect(missing_page.contains('missing_second.png'), 'a missing second page is reported by path')!
}

struct PackedGlyphSample {
	glyph string
	x     int
	y     int
	what  string
}

fn real_bmfont_fixture() ! {
	// Real AngelCode BMFont 1.14a export of DejaVu Sans 24 px with fourChnlPacked=1 on 64x64
	// pages. See assets/bmfont_packed/README.md. BMFont writes 0 for all four common channel
	// options and an explicit channel mask on every char line.
	fnt_path := os.join_path(os.dir(os.abs_path(@FILE)), '..', 'assets', 'bmfont_packed',
		'bmfont_packed.fnt')
	fnt_text := os.read_file(fnt_path)!
	expect(fnt_text.contains('pages=2 packed=1 alphaChnl=0 redChnl=0 greenChnl=0 blueChnl=0'),
		'real fixture is a two-page packed BMFont export')!
	data := nfont.parse_font_atlas(fnt_text)!
	expect(data.page_files.len == 2 && data.page_files[0] == 'bmfont_packed_0.png'
		&& data.page_files[1] == 'bmfont_packed_1.png', 'real BMFont page files are parsed')!
	expect(data.glyphs.len == 95, 'real BMFont glyph count is parsed')!
	expect(data.glyphs[48].page == 0 && data.glyphs[48].channel == nfont.FontChannel.red,
		'real chnl=4 maps to red')!
	expect(data.glyphs[65].page == 0 && data.glyphs[65].channel == nfont.FontChannel.green,
		'real chnl=2 maps to green')!
	expect(data.glyphs[36].page == 0 && data.glyphs[36].channel == nfont.FontChannel.blue,
		'real chnl=1 maps to blue')!
	expect(data.glyphs[43].page == 0 && data.glyphs[43].channel == nfont.FontChannel.alpha,
		'real chnl=8 maps to alpha')!
	expect(data.glyphs[42].page == 1 && data.glyphs[42].channel == nfont.FontChannel.blue,
		'real glyph on page 1 keeps its page and channel')!

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut atlas := nfont.load_font_atlas(mut renderer, fnt_path)!
	expect(atlas.textures.len == 5,
		'real packed atlas builds one texture for each used page and channel')!

	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	// Each point is a solid 255 texel in the selected real page channel and 0 in the other
	// channels. Screen x is 8 + xoffset + local x and y is 8 + yoffset + local y.
	samples := [
		PackedGlyphSample{'0', 11, 23, 'red glyph samples page 0 red channel'},
		PackedGlyphSample{'A', 14, 21, 'green glyph samples page 0 green channel'},
		PackedGlyphSample{'$', 15, 14, 'blue glyph samples page 0 blue channel'},
		PackedGlyphSample{'+', 16, 16, 'alpha glyph samples page 0 alpha channel'},
		PackedGlyphSample{'*', 13, 17, 'page 1 glyph samples its blue channel'},
	]
	for sample in samples {
		view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
		renderer.begin_view(mut view_target)!
		atlas.draw_text(mut renderer, 8, 8, 1.0, sample.glyph, [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.end_view(mut view_target)!
		pixels := view_target.pixels()
		check_near(pixels, 32, sample.x, sample.y, 255, 255, 255, sample.what)!
	}
	atlas.destroy(mut renderer)!
}

fn check(pixels []u8, width int, x int, y int, r u8, g u8, b u8, what string) ! {
	i := (y * width + x) * 4
	ok := pixels[i] == r && pixels[i + 1] == g && pixels[i + 2] == b
	if !ok {
		return error('${what}: got ${pixels[i]},${pixels[i + 1]},${pixels[i + 2]}')
	}
}

fn check_near(pixels []u8, width int, x int, y int, r u8, g u8, b u8, what string) ! {
	i := (y * width + x) * 4
	if diff_u8(pixels[i], r) > 3 || diff_u8(pixels[i + 1], g) > 3 || diff_u8(pixels[i + 2], b) > 3 {
		return error('${what}: got ${pixels[i]},${pixels[i + 1]},${pixels[i + 2]}')
	}
}

fn diff_u8(a u8, b u8) int {
	return if a > b { int(a) - int(b) } else { int(b) - int(a) }
}
