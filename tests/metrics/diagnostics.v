module main

import neomys

// CPU timer scopes, debug labels and the validation-message sink. Labels are optional; the renderer
// must keep working when the instance has no debug-utils extension.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	scope := renderer.begin_timer('setup')
	ms := renderer.end_timer(scope)
	if ms < 0 || renderer.timer_ms('setup') < 0 {
		return error('timer scope did not record elapsed time')
	}
	mut target := renderer.create_render_target(16, 16)!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.begin_debug_label('frame')!
	renderer.begin_debug_label('main pass')!
	renderer.end_debug_label()!
	renderer.end_debug_label()!
	renderer.end_view(mut view_target)!
	_ = renderer.validation_messages()
	println('ok: timer scopes, debug labels and validation sink are wired')
}
