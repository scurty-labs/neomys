module main

import neomys
import os

// Pipeline cache persistence plus the reflected binding contract for the built-in pipelines.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	path := os.join_path(os.temp_dir(), 'neomys_pipeline_cache_test_${os.getpid()}.bin')
	os.setenv('NEOMYS_PIPELINE_CACHE', path, true)
	defer {
		os.rm(path) or {}
	}
	mut first := neomys.create_headless_renderer()!
	first_startup := first.startup_stats()
	if first_startup.pipeline_cache_path != path {
		first.destroy()
		return error('startup stats reported ${first_startup.pipeline_cache_path}, want ${path}')
	}
	if first_startup.total_ms <= 0 || first_startup.instance_ms <= 0 || first_startup.device_ms <= 0 {
		first.destroy()
		return error('startup stats did not record creation stages: ${first_startup}')
	}
	reflection := first.pipeline_reflection(.two_d) or {
		first.destroy()
		return error('two_d pipeline has no reflection')
	}
	if reflection.vertex_bindings != 1 || reflection.vertex_attributes.len != 3 {
		first.destroy()
		return error('two_d reflection is not the expected vertex layout')
	}
	if reflection.descriptor_sets != 1 || reflection.push_constant_bytes != 64 {
		first.destroy()
		return error('two_d reflection has the wrong binding contract')
	}
	lit := first.pipeline_reflection(.lit) or {
		first.destroy()
		return error('lit pipeline has no reflection')
	}
	if lit.descriptor_sets != 3 || lit.push_constant_bytes != 128 {
		first.destroy()
		return error('lit reflection has the wrong binding contract')
	}
	masked := first.pipeline_reflection(.lit_instanced_masked) or {
		first.destroy()
		return error('masked instanced pipeline has no reflection')
	}
	if masked.vertex_bindings != 2 || masked.vertex_attributes.len != 9
		|| masked.descriptor_sets != 3 || masked.push_constant_bytes != 64 {
		first.destroy()
		return error('masked instanced reflection has the wrong binding contract')
	}
	first.destroy()
	if !os.exists(path) {
		return error('pipeline cache file was not written')
	}
	if os.file_size(path) == 0 {
		return error('pipeline cache file is empty')
	}
	mut second := neomys.create_headless_renderer()!
	defer { second.destroy() }
	if second.caps().pipeline_cache_bytes == 0 {
		return error('second renderer did not load the persisted pipeline cache')
	}
	second_startup := second.startup_stats()
	if second_startup.pipeline_cache_loaded_bytes == 0 {
		return error('second startup stats did not report the loaded pipeline cache')
	}
	println('ok: pipeline cache persisted, startup stages were timed, and built-in pipeline reflection is available')
}
