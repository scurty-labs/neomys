module font

import neomys
import neomys.font.core
import os

// TextFont is the small HUD wrapper around a TrueType face. It keeps cap tops on the requested y
// and a six design-pixel line step at scale 1, so the low-level renderer examples keep their
// fixed panel layouts.
pub struct TextFont {
mut:
	face Font
}

// load_text_font loads a face with the HUD metrics. Use it when a caller wants its own file.
pub fn load_text_font(mut renderer neomys.Renderer, settings Settings) !TextFont {
	f := TextFont{
		face: load(mut renderer, settings)!
	}
	m := f.metrics()
	debug_log('HUD ${os.file_name(settings.face.path)} · ${settings.mode} · ${settings.face.pixel_size:.0f} px · cap ${m.cap_height:.0f} px · line ${f.line_height(1.0):.0f} px · atlas ${settings.atlas_size}²')
	return f
}

// default_settings returns the bundled HUD face settings. It is DejaVu Sans at 7 px, with a
// 5 px cap and a 6 px line step.
pub fn default_settings() Settings {
	path := os.join_path(@VMODROOT, 'assets', 'fonts', 'DejaVuSans.ttf')
	return Settings{
		face:       core.Settings{
			path:        path
			pixel_size:  7.0
			line_height: 6.0
		}
		atlas_size: 512
	}
}

// default_dynamic_settings returns the bundled HUD face settings with dynamic signed-distance
// scaling selected. It keeps the same 7 px design size and 6 px line step as default_settings;
// the 48 px source bake measures about a 5.1 px cap.
pub fn default_dynamic_settings() Settings {
	mut settings := default_settings()
	settings.mode = .dynamic
	settings.atlas_size = 1024
	return settings
}

// load_default loads the bundled HUD face.
pub fn load_default(mut renderer neomys.Renderer) !Font {
	return load(mut renderer, default_settings())
}

// load_default_dynamic loads the bundled HUD face with dynamic signed-distance scaling. The atlas
// is built once and stays sharp at any runtime draw scale.
pub fn load_default_dynamic(mut renderer neomys.Renderer) !Font {
	return load(mut renderer, default_dynamic_settings())
}

// load_default_text_font loads the bundled sans face with the HUD wrapper.
pub fn load_default_text_font(mut renderer neomys.Renderer) !TextFont {
	settings := default_settings()
	f := TextFont{
		face: load(mut renderer, settings)!
	}
	m := f.metrics()
	debug_log('HUD DejaVu Sans · ${settings.mode} · ${settings.face.pixel_size:.0f} px · cap ${m.cap_height:.1f} px · line ${f.line_height(1.0):.1f} px · atlas ${settings.atlas_size}²')
	return f
}

// load_default_text_font_dynamic loads the bundled sans face with the HUD wrapper and dynamic
// signed-distance scaling. Use this instead of load_default_text_font when text is drawn above
// its design size and must stay sharp.
pub fn load_default_text_font_dynamic(mut renderer neomys.Renderer) !TextFont {
	settings := default_dynamic_settings()
	f := TextFont{
		face: load(mut renderer, settings)!
	}
	m := f.metrics()
	debug_log('HUD DejaVu Sans · dynamic · ${settings.face.pixel_size:.0f} px · cap ${m.cap_height:.1f} px · line ${f.line_height(1.0):.1f} px · atlas ${settings.atlas_size}²')
	return f
}

// draw_text draws at the old bitmap font's top edge. Scale 1 has about a 5 px cap and a 6 px line
// step.
pub fn (f &TextFont) draw_text(mut renderer neomys.Renderer, x f32, y f32, scale f32, text string,
	color [4]f32) ! {
	if text.len == 0 || scale <= 0.0 {
		return
	}
	top := f.face.metrics().cap_top * scale
	f.face.draw_text(mut renderer, x, y - top, scale, text, color)!
}

// metrics returns the face measurements.
pub fn (f &TextFont) metrics() core.Metrics {
	return f.face.metrics()
}

// line_height returns the scaled line advance.
pub fn (f &TextFont) line_height(scale f32) f32 {
	return f.face.line_height(scale)
}

// text_width returns the design-unit width at a scale.
pub fn (f &TextFont) text_width(text string, scale f32) f32 {
	return f.face.text_width(text, scale)
}

// destroy releases the face and its atlas. Call it before renderer.destroy.
pub fn (mut f TextFont) destroy(mut renderer neomys.Renderer) ! {
	f.face.destroy(mut renderer)!
}
