module main

import assets
import gfx
import neomys.mathx
import neomys
import neomys.font as nfont
import os
import time

const width = 64
const height = 64

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn root_dir() string {
	return os.dir(os.dir(os.dir(os.dir(os.dir(os.abs_path(@FILE))))))
}

fn mask_path(file string) string {
	return os.join_path(root_dir(), 'examples', 'particles', 'assets', file)
}

fn wav_path() string {
	return os.join_path(root_dir(), 'examples', 'epic-pong', 'sounds', 'hit.wav')
}

fn ttf_path() string {
	return os.join_path(root_dir(), 'shrew', 'neomys', 'assets', 'fonts', 'DejaVuSans.ttf')
}

fn shader_path() string {
	return os.join_path(root_dir(), 'examples', 'saika', 'shaders', 'desktop', 'postfx.frag.spv')
}

fn model_path() string {
	return os.join_path(root_dir(), 'examples', 'saika', 'assets', 'rock.glb')
}

fn clearcoat_model_path() string {
	return os.join_path(root_dir(), 'shrew', 'neomys', 'tests', 'assets', 'khronos',
		'CompareClearcoat', 'CompareClearcoat.glb')
}

fn pack_open_rejected(path string) bool {
	assets.open_pack(path) or { return true }
	return false
}

fn pack_read_rejected(p &assets.Pack, name string) bool {
	p.read(name) or { return true }
	return false
}

fn release_error(mut m assets.Manager, h assets.Handle) bool {
	_ := m.release(h) or { return true }
	return false
}

fn asset_rejected(mut p assets.Pipeline, h assets.LoadHandle) bool {
	_ := p.asset(h) or { return true }
	return false
}

fn model_rejected(mut p assets.Pipeline, h assets.LoadHandle) bool {
	_ := p.model(h) or { return true }
	return false
}

fn pipeline_release_rejected(mut p assets.Pipeline, mut d gfx.Draw, h assets.LoadHandle) bool {
	_ := p.release(mut d, h) or { return true }
	return false
}

fn pipeline_update_rejected(mut p assets.Pipeline, mut d gfx.Draw) bool {
	p.update(mut d) or { return true }
	return false
}

fn pipeline_request_rejected(mut p assets.Pipeline) bool {
	p.request(assets.LoadSpec{
		kind: .audio
		path: 'missing.wav'
	}) or { return true }
	return false
}

fn async_update_rejected(mut l assets.ManagerLoad, mut d gfx.Draw) bool {
	_ := l.update(mut d) or { return true }
	return false
}

fn async_take_rejected(mut l assets.ManagerLoad) bool {
	l.take_manager() or { return true }
	return false
}

fn wait_pipeline(mut p assets.Pipeline, mut d gfx.Draw, handles []assets.LoadHandle,
	timeout_ms int) ! {
	started := time.now()
	for {
		p.update(mut d)!
		mut pending := 0
		for h in handles {
			status := p.status(h)
			if status == .queued || status == .loading {
				pending++
			}
		}
		if pending == 0 {
			return
		}
		if f32(time.since(started).microseconds()) / 1000.0 > f32(timeout_ms) {
			return error('asset pipeline timed out after ${timeout_ms} ms with ${pending} pending')
		}
		time.sleep(1 * time.millisecond)
	}
}

fn wait_workers(mut p assets.Pipeline, mut d gfx.Draw, timeout_ms int) ! {
	started := time.now()
	for {
		p.update(mut d)!
		if p.stats().running == 0 {
			return
		}
		if f32(time.since(started).microseconds()) / 1000.0 > f32(timeout_ms) {
			return error('asset pipeline workers did not finish in ${timeout_ms} ms')
		}
		time.sleep(1 * time.millisecond)
	}
}

fn wait_prepared_model(mut p assets.Pipeline, mut d gfx.Draw, h assets.LoadHandle) ! {
	started := time.now()
	for {
		p.update(mut d)!
		status := p.status(h)
		if status == .ready || status == .failed || status == .cancelled {
			return error('model finished as ${status} at ${p.progress(h)} instead of waiting for upload')
		}
		if p.progress(h) == 0.8 {
			return
		}
		if f32(time.since(started).microseconds()) / 1000.0 > 20000.0 {
			return error('model did not reach the 0.8 upload phase')
		}
		time.sleep(1 * time.millisecond)
	}
}

fn test_pack(dir string) ! {
	mut builder := assets.new_pack_builder()
	builder.add('a.bin', [u8(1), 2, 3, 4])!
	builder.add('dir/b.bin', 'hello pack'.bytes())!
	empty_data := []u8{}
	builder.add('empty.bin', empty_data)!
	mut duplicate_rejected := false
	builder.add('a.bin', [u8(1)]) or { duplicate_rejected = true }
	if !duplicate_rejected {
		return error('pack builder accepted a duplicate entry')
	}
	mut invalid_rejected := false
	builder.add('../escape.bin', [u8(1)]) or { invalid_rejected = true }
	if !invalid_rejected {
		return error('pack builder accepted a parent-path entry')
	}
	mut absolute_rejected := false
	builder.add('/absolute.bin', [u8(1)]) or { absolute_rejected = true }
	if !absolute_rejected {
		return error('pack builder accepted an absolute entry')
	}
	mut missing_file_rejected := false
	builder.add_file('x.bin', os.join_path(dir, 'missing.bin')) or {
		missing_file_rejected = true
	}
	if !missing_file_rejected {
		return error('pack builder accepted a missing source file')
	}
	if builder.len() != 3 {
		return error('pack builder kept ${builder.len()} entries, want 3')
	}
	pack_path := os.join_path(dir, 'small.shrwpack')
	builder.write(pack_path)!
	archive := assets.open_pack(pack_path)!
	if archive.len() != 3 || !archive.has('a.bin') || archive.has('missing.bin')
		|| !archive.has('dir/./b.bin') {
		return error('pack directory lookup is wrong')
	}
	if archive.names() != ['a.bin', 'dir/b.bin', 'empty.bin'] {
		return error('pack names are ${archive.names()}')
	}
	if archive.file_size('dir/b.bin')! != 10 {
		return error('pack file_size is wrong')
	}
	data := archive.read('dir/b.bin')!
	if data.bytestr() != 'hello pack' {
		return error('pack read returned "${data.bytestr()}"')
	}
	if archive.read('dir/./b.bin')!.bytestr() != 'hello pack' {
		return error('pack normalized lookup failed')
	}
	if archive.read('empty.bin')!.len != 0 {
		return error('empty pack entry had bytes')
	}
	if _ := archive.entry('missing.bin') {
		return error('pack entry() found a missing name')
	}
	if !pack_read_rejected(archive, 'missing.bin') {
		return error('pack read accepted a missing entry')
	}
	archive_entry := archive.entry('a.bin') or { return error('pack lost a.bin header') }
	if archive.pack_bytes() == 0 || archive_entry.offset == 0 {
		return error('pack has no header data')
	}

	raw := os.read_bytes(pack_path)!
	mut corrupt := raw.clone()
	corrupt[int(archive_entry.offset)] ^= u8(0xff)
	corrupt_path := os.join_path(dir, 'corrupt.shrwpack')
	os.write_bytes(corrupt_path, corrupt)!
	bad_archive := assets.open_pack(corrupt_path)!
	if !pack_read_rejected(bad_archive, 'a.bin') {
		return error('pack read did not catch a bad checksum')
	}
	if bad_archive.read('dir/b.bin')!.bytestr() != 'hello pack' {
		return error('a corrupt entry broke another intact entry')
	}
	mut magic := raw.clone()
	magic[0] = u8(0)
	magic_path := os.join_path(dir, 'magic.shrwpack')
	os.write_bytes(magic_path, magic)!
	if !pack_open_rejected(magic_path) {
		return error('open_pack accepted a bad magic')
	}
	mut huge_count := raw.clone()
	huge_count[12] = 0xe8
	huge_count[13] = 3
	huge_count[14] = 0
	huge_count[15] = 0
	huge_count_path := os.join_path(dir, 'huge_count.shrwpack')
	os.write_bytes(huge_count_path, huge_count)!
	if !pack_open_rejected(huge_count_path) {
		return error('open_pack accepted a directory count that does not fit')
	}
	truncated_path := os.join_path(dir, 'truncated.shrwpack')
	os.write_bytes(truncated_path, raw[..8])!
	if !pack_open_rejected(truncated_path) {
		return error('open_pack accepted a truncated header')
	}
	if !pack_open_rejected(os.join_path(dir, 'absent.shrwpack')) {
		return error('open_pack accepted a missing file')
	}
}

// test_manager_pack covers refcounts, unload_unused, LRU budget eviction, forced reload and the
// pack stamp reload trigger.
fn test_manager_pack(mut d gfx.Draw, dir string, atlas_pack string) ! {
	mut manager := assets.load_manager_from_pack(mut d, atlas_pack, 'atlas.json')!
	defer {
		manager.destroy(mut d)
	}
	if manager.page_count() != 2 {
		return error('pack manager made ${manager.page_count()} pages, want 2')
	}
	if manager.loaded_page_count() != 2 || manager.memory_usage() == 0 {
		return error('pack manager did not load both pages')
	}
	star := manager.get('star') or { return error('pack manager lost star') }
	spark := manager.get('spark') or { return error('pack manager lost spark') }
	if star.page == spark.page {
		return error('star and spark share a page')
	}
	if manager.texture(star)!.width == 0 || manager.texture(spark)!.width == 0 {
		return error('pack manager returned an empty texture')
	}
	handle_textures := manager.textures()
	if handle_textures.len != 2 || handle_textures[star.page].width == 0 {
		return error('manager.textures lost an index')
	}

	// Acquire twice, release down to one then zero; a double release is rejected.
	a := manager.acquire('star') or { return error('acquire star failed') }
	b := manager.acquire('star') or { return error('second acquire star failed') }
	if manager.page_refs(a.page) != 2 {
		return error('star page has ${manager.page_refs(a.page)} refs, want 2')
	}
	if manager.release(a)! {
		return error('releasing one of two refs reported evictable')
	}
	if !manager.release(b)! {
		return error('releasing the last ref did not report evictable')
	}
	if !release_error(mut manager, a) {
		return error('a double release was accepted')
	}
	if manager.acquire('missing') != none {
		return error('acquire accepted a missing name')
	}

	// No refs: unload_unused frees every page and get/texture reject the unloaded pages while
	// textures() keeps page index order with zero placeholders.
	used := manager.memory_usage()
	freed := manager.unload_unused(mut d)!
	if freed != used || manager.memory_usage() != 0 || manager.loaded_page_count() != 0 {
		return error('unload_unused freed ${freed} of ${used}; ${manager.loaded_page_count()} pages loaded')
	}
	if manager.get('star') != none {
		return error('get returned an unloaded page')
	}
	if !release_texture_rejected(manager, star) {
		return error('texture returned an unloaded page')
	}
	if manager.textures().len != 2 || manager.textures()[star.page].width != 0 {
		return error('unloaded page placeholder broke page ordering')
	}
	gen := manager.generation()
	manager.reload(mut d)!
	if manager.generation() != gen + 1 || manager.loaded_page_count() != 2 {
		return error('forced reload after eviction did not restore the pages')
	}
	fresh := manager.get('star') or { return error('reload lost star') }
	if fresh.generation != manager.generation() {
		return error('reload kept an old handle generation')
	}
	if !release_texture_rejected(manager, star) {
		return error('handle from before reload was accepted')
	}

	// Pinned pages cannot be evicted by the budget.
	s := manager.acquire('star') or { return error('acquire star for budget failed') }
	p := manager.acquire('spark') or { return error('acquire spark for budget failed') }
	pinned := manager.set_memory_budget(mut d, 1)!
	if pinned != 0 || !manager.over_budget() || manager.loaded_page_count() != 2 {
		return error('budget evicted a pinned page')
	}
	if !manager.release(s)! {
		return error('release star did not report evictable')
	}
	freed_pinned := manager.enforce_budget(mut d)!
	if freed_pinned == 0 || !manager.page_loaded(p.page) || manager.page_loaded(s.page) {
		return error('budget did not evict just the unpinned star page')
	}
	if !manager.over_budget() {
		return error('pinned spark page should still be over the 1-byte budget')
	}
	if !manager.release(p)! {
		return error('release spark did not report evictable')
	}
	freed_pinned2 := manager.enforce_budget(mut d)!
	if freed_pinned2 == 0 || manager.memory_usage() != 0 || manager.over_budget() {
		return error('budget did not evict the released spark page')
	}
	_ = manager.set_memory_budget(mut d, 0)!
	manager.reload(mut d)!

	// Unpinned LRU order: star was touched before spark, so a budget 1 byte below total usage
	// evicts star and keeps spark.
	ls := manager.acquire('star') or { return error('acquire star LRU failed') }
	lp := manager.acquire('spark') or { return error('acquire spark LRU failed') }
	_ = manager.release(ls)!
	_ = manager.release(lp)!
	total := manager.memory_usage()
	freed_lru := manager.set_memory_budget(mut d, total - 1)!
	if freed_lru == 0 || manager.page_loaded(ls.page) || !manager.page_loaded(lp.page) {
		return error('LRU budget did not evict the older star page')
	}
	if manager.over_budget() || manager.memory_usage() >= total {
		return error('LRU usage ${manager.memory_usage()} still above budget ${total - 1}')
	}
	if manager.get('star') != none || manager.get('spark') == none {
		return error('LRU evicted the wrong name')
	}
	_ = manager.set_memory_budget(mut d, 0)!
	manager.reload(mut d)!

	// Rewriting the pack changes its stamp; the next reload_if_changed rebuilds and invalidates
	// old handles.
	if manager.reload_if_changed(mut d)! {
		return error('unchanged pack triggered a reload')
	}
	before_stamp_gen := manager.generation()
	before := manager.get('star') or { return error('pack manager lost star before stamp test') }
	modified := os.join_path(dir, 'atlas_modified.shrwpack')
	rebuild_atlas_pack(dir, modified, true)!
	os.cp(modified, atlas_pack)!
	if !manager.reload_if_changed(mut d)! {
		return error('changed pack did not trigger reload_if_changed')
	}
	if manager.generation() != before_stamp_gen + 1 {
		return error('pack reload left generation at ${manager.generation()}')
	}
	if !release_texture_rejected(manager, before) {
		return error('stale handle survived a pack reload')
	}
	if manager.get('star') == none || manager.reload_if_changed(mut d)! {
		return error('pack reload state did not settle')
	}
}

fn release_texture_rejected(m &assets.Manager, h assets.Handle) bool {
	_ := m.texture(h) or { return true }
	return false
}

fn rebuild_atlas_pack(dir string, path string, extra bool) ! {
	mut builder := assets.new_pack_builder()
	builder.add_file('atlas.json', os.join_path(dir, 'atlas.json'))!
	builder.add_file('star.png', mask_path('star_04_a.png'))!
	builder.add_file('spark.png', mask_path('spark_02_a.png'))!
	if extra {
		builder.add('extra.txt', 'stamp change'.bytes())!
	}
	builder.write(path)!
}

fn async_ready(mut load assets.ManagerLoad, mut d gfx.Draw) !int {
	started := time.now()
	mut updates := 0
	for updates < 200 {
		done := load.update(mut d)!
		updates++
		if done {
			return updates
		}
		if load.status == .loading && load.progress < 0.0 {
			return error('negative async progress')
		}
		if f32(time.since(started).microseconds()) / 1000.0 > 10000.0 {
			return error('async manager load timed out')
		}
	}
	return error('async manager load took too many updates')
}

fn test_manager_async(mut d gfx.Draw, manifest string, atlas_pack string) ! {
	mut load := assets.load_manager_async(manifest)!
	if load.status != .queued || load.progress != 0.0 {
		return error('new async load is ${load.status} at ${load.progress}')
	}
	started := time.now()
	mut updates := 0
	mut saw_loading := false
	mut saw_partial := false
	mut last_progress := f32(0)
	mut ready := false
	for updates < 200 {
		done := load.update(mut d)!
		updates++
		if load.status == .loading {
			saw_loading = true
		}
		progress := load.progress
		if progress < last_progress - 0.0001 {
			return error('async progress went backwards from ${last_progress} to ${progress}')
		}
		last_progress = progress
		if progress > 0.0 && progress < 1.0 {
			saw_partial = true
		}
		if done {
			ready = true
			break
		}
		if f32(time.since(started).microseconds()) / 1000.0 > 10000.0 {
			return error('async manager load timed out')
		}
	}
	if !ready || load.status != .ready || load.progress != 1.0 || updates < 5 {
		return error('async manager finished at ${load.status} in ${updates} updates')
	}
	if !saw_loading || !saw_partial {
		return error('async manager did not expose loading progress')
	}
	if !load.update(mut d)! {
		return error('update after ready did not stay ready')
	}
	mut manager := load.take_manager()!
	if manager.page_count() != 2 || manager.loaded_page_count() != 2 {
		return error('async manager built ${manager.page_count()} pages')
	}
	if manager.get('star') == none || manager.get('spark') == none {
		return error('async manager lost a name')
	}
	if !async_take_rejected(mut load) {
		return error('take_manager succeeded twice')
	}
	manager.destroy(mut d)
	load.destroy(mut d)

	// Pack manifest loads incrementally through the same state machine.
	mut packed := assets.load_manager_from_pack_async(atlas_pack, 'atlas.json')!
	_ = async_ready(mut packed, mut d)!
	if packed.status != .ready {
		return error('pack async load did not reach ready')
	}
	mut pack_manager := packed.take_manager()!
	if pack_manager.get('star') == none || pack_manager.loaded_page_count() != 2 {
		return error('pack async manager did not load both pages')
	}
	pack_manager.destroy(mut d)
	packed.destroy(mut d)

	// Cancel mid-load frees partial pages and makes update return false.
	mut cancelled := assets.load_manager_async(manifest)!
	_ = cancelled.update(mut d)!
	_ = cancelled.update(mut d)!
	if cancelled.status != .loading {
		return error('async cancel test did not reach loading')
	}
	if !cancelled.cancel(mut d) {
		return error('cancel rejected a loading manager')
	}
	if cancelled.status != .cancelled || cancelled.progress != 1.0 {
		return error('cancelled load reports ${cancelled.status} at ${cancelled.progress}')
	}
	if cancelled.update(mut d)! {
		return error('cancelled load reported ready')
	}
	if cancelled.cancel(mut d) || !async_take_rejected(mut cancelled) {
		return error('cancelled load accepted a second cancel or take')
	}
	cancelled.destroy(mut d)

	// Cancel while queued, before any update.
	mut queued := assets.load_manager_async(manifest)!
	if !queued.cancel(mut d) {
		return error('cancel rejected a queued manager')
	}
	if queued.status != .cancelled || queued.update(mut d)! {
		return error('queued cancel state is wrong')
	}
	queued.destroy(mut d)

	// A missing manifest fails on update and frees any partial state.
	mut missing := assets.load_manager_async(os.join_path(os.dir(manifest), 'no_such.json'))!
	if !async_update_rejected(mut missing, mut d) {
		return error('missing async manifest was accepted')
	}
	if missing.status != .failed || missing.last_error.len == 0 || missing.progress != 1.0 {
		return error('failed async load state is wrong: ${missing.status} ${missing.last_error}')
	}
	if !async_update_rejected(mut missing, mut d) || !async_take_rejected(mut missing) {
		return error('failed async load stayed usable')
	}
	missing.destroy(mut d)
}

fn test_pipeline_disk(mut d gfx.Draw) ! {
	hit := wav_path()
	font_file := ttf_path()
	shader_file := shader_path()
	model_file := model_path()
	mut p := assets.new_pipeline(root_dir())
	p.set_max_workers(1)
	h_audio := p.request(assets.LoadSpec{
		kind: .audio
		path: hit
	})!
	h_font := p.request(assets.LoadSpec{
		kind: .font
		path: font_file
	})!
	if h_audio.kind != .audio || h_font.kind != .font {
		return error('pipeline returned the wrong handle kind')
	}
	if p.status(h_audio) != .queued || p.progress(h_audio) != 0.0 || p.refs(h_audio) != 1 {
		return error('new pipeline request is ${p.status(h_audio)} at ${p.progress(h_audio)}')
	}
	if !asset_rejected(mut p, h_audio) {
		return error('queued request returned an asset')
	}
	p.update(mut d)!
	if p.status(h_audio) != .loading || p.status(h_font) != .queued {
		return error('worker scheduling is wrong: ${p.status(h_audio)} / ${p.status(h_font)}')
	}
	audio_progress := p.progress(h_audio)
	if audio_progress <= 0.0 || audio_progress >= 1.0 || p.progress(h_font) != 0.0 {
		return error('pipeline progress is wrong: ${audio_progress} / ${p.progress(h_font)}')
	}
	all_progress := p.progress_all()
	if all_progress <= 0.0 || all_progress >= 1.0 {
		return error('overall pipeline progress is ${all_progress}')
	}
	h_shader := p.request(assets.LoadSpec{
		kind: .shader
		path: shader_file
	})!
	h_model := p.request(assets.LoadSpec{
		kind: .model
		path: model_file
	})!
	h_bad := p.request(assets.LoadSpec{
		kind: .audio
		path: os.join_path(root_dir(), 'examples', 'no_such.wav')
	})!
	wait_pipeline(mut p, mut d, [h_audio, h_font, h_shader, h_model, h_bad], 20000)!
	if p.status(h_audio) != .ready || p.status(h_font) != .ready || p.status(h_shader) != .ready
		|| p.status(h_model) != .ready {
		return error('pipeline disk loads did not all become ready')
	}
	if p.status(h_bad) != .failed || p.last_error(h_bad).len == 0 || p.progress(h_bad) != 1.0 {
		return error('bad pipeline request was ${p.status(h_bad)}: ${p.last_error(h_bad)}')
	}
	if !asset_rejected(mut p, h_bad) {
		return error('failed request returned an asset')
	}
	sound := p.sound(h_audio)!
	if sound.data.len == 0 || sound.spec.freq == 0 || sound.spec.channels == 0 {
		return error('audio worker decoded an empty sound')
	}
	font := p.font(h_font)!
	if font.byte_size() == 0 || font.line_height(1.0) <= 0.0 {
		return error('font worker baked an empty face')
	}
	shader := p.shader(h_shader)!
	if shader.words.len == 0 || shader.words[0] != 0x07230203 {
		return error('shader worker did not parse SPIR-V')
	}
	model := p.model(h_model)!
	if model.mesh_count() == 0 || p.bytes(h_model) != model.memory_bytes() || p.bytes(h_model) == 0 {
		return error('model worker built a model with ${model.mesh_count()} meshes')
	}
	if p.bytes(h_audio) != u64(sound.data.len) || p.bytes(h_shader) != u64(shader.words.len * 4) {
		return error('pipeline byte accounting is wrong')
	}
	if p.bytes(h_font) != font.byte_size() || p.bytes(h_font) == 0 {
		return error('pipeline font byte accounting is wrong')
	}
	if !model_rejected(mut p, h_audio) || !model_rejected(mut p, h_font) {
		return error('model() accepted another asset kind')
	}
	if !sound_kind_rejected(mut p, h_model) {
		return error('sound() accepted a model')
	}
	stats := p.stats()
	if stats.ready != 4 || stats.failed != 1 || stats.entries != 5 || stats.refs != 5 {
		return error('pipeline stats are wrong: ready ${stats.ready}, failed ${stats.failed}, entries ${stats.entries}, refs ${stats.refs}')
	}
	sum := p.bytes(h_audio) + p.bytes(h_font) + p.bytes(h_shader) + p.bytes(h_model)
	if p.memory_usage() != sum {
		return error('pipeline memory usage ${p.memory_usage()} != ${sum}')
	}

	// The failed request still owns one reference until release; unload_unused drops it then.
	if p.release(mut d, h_bad)! {
		return error('releasing a failed request reported an eviction')
	}
	if !pipeline_release_rejected(mut p, mut d, h_bad) {
		return error('releasing a handle with no live reference was accepted')
	}
	_ = p.unload_unused(mut d)!
	if p.status(h_bad) != .cancelled {
		return error('failed entry survived release and unload_unused')
	}

	// Retain/release on a ready asset.
	p.retain(h_audio)!
	if p.refs(h_audio) != 2 {
		return error('retain left refs at ${p.refs(h_audio)}')
	}
	if p.release(mut d, h_audio)! {
		return error('release with one ref left reported evicted')
	}
	if p.unload_unused(mut d)! != 0 || p.status(h_audio) != .ready {
		return error('unload_unused freed a referenced asset')
	}
	if p.release(mut d, h_audio)! {
		return error('release of last ref reported evicted without a budget')
	}
	if p.status(h_audio) != .ready || !asset_rejected(mut p, h_audio) {
		return error('asset with zero refs stayed usable')
	}
	if !pipeline_release_rejected(mut p, mut d, h_audio) {
		return error('double release of a pipeline handle was accepted')
	}
	audio_bytes := p.bytes(h_audio)
	freed := p.unload_unused(mut d)!
	if freed != audio_bytes || p.bytes(h_audio) != 0 || p.status(h_audio) != .cancelled {
		return error('unload_unused freed ${freed} bytes, want ${audio_bytes}')
	}
	if p.memory_usage() != sum - audio_bytes {
		return error('memory usage did not drop after unload_unused')
	}

	// Request validation and post-destroy behavior.
	mut bad_path_rejected := false
	p.request(assets.LoadSpec{ kind: .audio, path: '' }) or { bad_path_rejected = true }
	if !bad_path_rejected {
		return error('empty request path was accepted')
	}
	h_extra := p.request(assets.LoadSpec{
		kind: .shader
		path: shader_file
	})!
	wait_pipeline(mut p, mut d, [h_extra], 10000)!
	p.destroy(mut d)
	p.destroy(mut d)
	if !pipeline_update_rejected(mut p, mut d) || !pipeline_request_rejected(mut p) {
		return error('destroyed pipeline stayed usable')
	}
	if !asset_rejected(mut p, h_extra) {
		return error('destroyed pipeline returned an asset')
	}
}

fn sound_kind_rejected(mut p assets.Pipeline, h assets.LoadHandle) bool {
	_ := p.sound(h) or { return true }
	return false
}

fn test_pipeline_pack(mut d gfx.Draw, all_pack string) ! {
	mut p := assets.new_pack_pipeline(all_pack)!
	defer {
		p.destroy(mut d)
	}
	p.set_max_workers(2)
	h_audio := p.request(assets.LoadSpec{
		kind: .audio
		path: 'sounds/hit.wav'
	})!
	h_font := p.request(assets.LoadSpec{
		kind: .font
		path: 'fonts/DejaVuSans.ttf'
	})!
	h_shader := p.request(assets.LoadSpec{
		kind: .shader
		path: 'shaders/desktop/postfx.frag.spv'
	})!
	h_model := p.request(assets.LoadSpec{
		kind: .model
		path: 'models/rock.glb'
	})!
	h_obj := p.request(assets.LoadSpec{
		kind: .model
		path: 'models/mesh.obj'
	})!
	h_missing := p.request(assets.LoadSpec{
		kind: .audio
		path: 'sounds/missing.wav'
	})!
	wait_pipeline(mut p, mut d, [h_audio, h_font, h_shader, h_model, h_obj, h_missing], 20000)!
	if p.status(h_audio) != .ready || p.status(h_font) != .ready || p.status(h_shader) != .ready
		|| p.status(h_model) != .ready {
		return error('pack pipeline assets failed: audio ${p.status(h_audio)} font ${p.status(h_font)} shader ${p.status(h_shader)} model ${p.status(h_model)}: ${p.last_error(h_audio)} ${p.last_error(h_font)} ${p.last_error(h_shader)} ${p.last_error(h_model)}')
	}
	if p.status(h_obj) != .failed || !p.last_error(h_obj).contains('OBJ') {
		return error('pack OBJ request state ${p.status(h_obj)}: ${p.last_error(h_obj)}')
	}
	if p.status(h_missing) != .failed || p.last_error(h_missing).len == 0 {
		return error('pack missing request did not fail: ${p.status(h_missing)}')
	}
	sound := p.sound(h_audio)!
	font := p.font(h_font)!
	shader := p.shader(h_shader)!
	model := p.model(h_model)!
	if sound.data.len == 0 || font.byte_size() == 0 || shader.words.len == 0
		|| model.mesh_count() == 0 {
		return error('pack pipeline returned an empty asset')
	}

	mut missing_pipeline_rejected := false
	assets.new_pack_pipeline(os.join_path(all_pack, '..', 'absent.shrwpack')) or {
		missing_pipeline_rejected = true
	}
	if !missing_pipeline_rejected {
		return error('pack pipeline accepted a missing pack')
	}
}

fn test_pipeline_budget(mut d gfx.Draw) ! {
	hit := wav_path()
	mut p := assets.new_pipeline(root_dir())
	defer {
		p.destroy(mut d)
	}
	h1 := p.request(assets.LoadSpec{ kind: .audio, path: hit })!
	h2 := p.request(assets.LoadSpec{ kind: .audio, path: hit })!
	wait_pipeline(mut p, mut d, [h1, h2], 10000)!
	b1 := p.bytes(h1)
	b2 := p.bytes(h2)
	total := b1 + b2
	if b1 == 0 || p.memory_usage() != total {
		return error('pipeline budget setup has ${p.memory_usage()} bytes, want ${total}')
	}
	if p.set_memory_budget(mut d, 1)! != 0 || p.memory_usage() != total || !p.over_budget() {
		return error('tiny budget evicted a pinned asset')
	}
	if !p.release(mut d, h1)! {
		return error('release under budget did not report immediate eviction')
	}
	if p.memory_usage() != b2 || !p.over_budget() {
		return error('budget left ${p.memory_usage()} bytes after releasing ${b1}')
	}
	if p.status(h1) != .cancelled || p.status(h2) != .ready {
		return error('budget evicted the wrong asset')
	}
	if !p.release(mut d, h2)! {
		return error('releasing the last pinned asset under budget did not evict it')
	}
	if p.memory_usage() != 0 || p.over_budget() {
		return error('pipeline stayed over budget after all releases')
	}
	_ = p.set_memory_budget(mut d, 0)!

	// LRU order without pins: h3 is older than h4 after both releases.
	h3 := p.request(assets.LoadSpec{ kind: .audio, path: hit })!
	h4 := p.request(assets.LoadSpec{ kind: .audio, path: hit })!
	wait_pipeline(mut p, mut d, [h3, h4], 10000)!
	b3 := p.bytes(h3)
	_ = p.release(mut d, h3)!
	_ = p.release(mut d, h4)!
	total34 := p.memory_usage()
	freed := p.set_memory_budget(mut d, total34 - 1)!
	if freed != b3 {
		return error('LRU budget freed ${freed} bytes, want ${b3}')
	}
	if p.status(h3) != .cancelled || p.status(h4) != .ready || p.over_budget() {
		return error('LRU budget evicted the wrong pipeline entry')
	}
	if p.memory_usage() > total34 - 1 {
		return error('pipeline remained over budget')
	}
}

fn test_pipeline_cancel(mut d gfx.Draw) ! {
	hit := wav_path()
	font_file := ttf_path()
	mut p := assets.new_pipeline(root_dir())
	defer {
		p.destroy(mut d)
	}
	p.set_max_workers(1)
	h1 := p.request(assets.LoadSpec{ kind: .audio, path: hit })!
	h2 := p.request(assets.LoadSpec{ kind: .font, path: font_file })!
	if !p.cancel(h2) || p.cancel(h2) {
		return error('queued cancel result is wrong')
	}
	if p.status(h2) != .cancelled || p.progress(h2) != 1.0 {
		return error('queued cancel state is ${p.status(h2)} at ${p.progress(h2)}')
	}
	p.update(mut d)!
	if p.status(h1) != .loading || p.status(h2) != .cancelled {
		return error('cancelled queued job started: ${p.status(h1)} / ${p.status(h2)}')
	}
	if !p.cancel(h1) || p.status(h1) != .cancelled || p.progress(h1) != 1.0 {
		return error('loading cancel did not mark the entry cancelled')
	}
	if p.cancel(h1) {
		return error('cancel accepted a second call')
	}
	wait_workers(mut p, mut d, 10000)!
	if p.memory_usage() != 0 || p.bytes(h1) != 0 || p.bytes(h2) != 0 {
		return error('cancelled pipeline work installed an asset')
	}
	if !asset_rejected(mut p, h1) || !asset_rejected(mut p, h2) {
		return error('cancelled request returned an asset')
	}
	_ = p.release(mut d, h1)!
	_ = p.release(mut d, h2)!
	_ = p.unload_unused(mut d)!
	if p.stats().entries != 0 {
		return error('unload_unused kept cancelled entries')
	}

	// Releasing a loading request cancels it; a ready request cannot be cancelled.
	h3 := p.request(assets.LoadSpec{ kind: .audio, path: hit })!
	p.update(mut d)!
	if p.status(h3) != .loading {
		return error('release-cancel request did not start')
	}
	_ = p.release(mut d, h3)!
	if p.status(h3) != .cancelled {
		return error('releasing a loading request did not cancel it')
	}
	wait_workers(mut p, mut d, 10000)!
	if p.memory_usage() != 0 {
		return error('released loading request installed an asset')
	}
	_ = p.unload_unused(mut d)!
	h4 := p.request(assets.LoadSpec{ kind: .shader, path: shader_path() })!
	wait_pipeline(mut p, mut d, [h4], 10000)!
	if p.cancel(h4) {
		return error('cancel accepted a ready asset')
	}
	if p.status(h4) != .ready {
		return error('cancel changed a ready asset')
	}
}

// test_pipeline_model_phases checks the worker prep progress, the renderer-thread upload phase,
// prepared-model cancel/release, parallel textured workers, disk OBJ loading and a malformed glTF
// failing on the worker.
fn test_pipeline_model_phases(mut d gfx.Draw, dir string) ! {
	model_file := model_path()
	bad_file := os.join_path(dir, 'bad_model.glb')
	os.write_bytes(bad_file, 'not a model'.bytes())!
	mut p := assets.new_pipeline(root_dir())
	defer {
		p.destroy(mut d)
	}
	p.set_max_workers(1)
	h_model := p.request(assets.LoadSpec{
		kind: .model
		path: model_file
	})!
	h_bad := p.request(assets.LoadSpec{
		kind: .model
		path: bad_file
	})!
	p.update(mut d)!
	if p.status(h_model) != .loading || p.progress(h_model) != 0.25 {
		return error('new model request is ${p.status(h_model)} at ${p.progress(h_model)}')
	}
	started := time.now()
	mut saw_upload_phase := false
	mut last_progress := f32(0.0)
	for {
		p.update(mut d)!
		progress := p.progress(h_model)
		if progress < last_progress - 0.0001 {
			return error('model progress went backwards from ${last_progress} to ${progress}')
		}
		last_progress = progress
		status := p.status(h_model)
		if status == .loading && progress == 0.8 {
			saw_upload_phase = true
		}
		if status == .failed {
			return error('valid model failed: ${p.last_error(h_model)}')
		}
		if p.status(h_bad) == .ready {
			return error('malformed model loaded')
		}
		if status == .ready && p.status(h_bad) == .failed {
			break
		}
		if f32(time.since(started).microseconds()) / 1000.0 > 20000.0 {
			return error('model phase test timed out: model ${p.status(h_model)}, bad ${p.status(h_bad)}')
		}
		time.sleep(1 * time.millisecond)
	}
	if !saw_upload_phase {
		return error('model progress skipped the 0.8 upload phase')
	}
	if p.progress(h_model) != 1.0 || p.progress(h_bad) != 1.0 {
		return error('finished model progress is ${p.progress(h_model)} / ${p.progress(h_bad)}')
	}
	if !p.last_error(h_bad).contains('bad_model.glb') {
		return error('malformed model error was "${p.last_error(h_bad)}"')
	}
	if p.model(h_model)!.mesh_count() == 0 {
		return error('model phase test built an empty model')
	}

	// A prepared model still waiting at 0.8 can be cancelled or released. Neither path may upload it.
	h_cancel := p.request(assets.LoadSpec{
		kind: .model
		path: model_file
	})!
	wait_prepared_model(mut p, mut d, h_cancel)!
	if p.status(h_cancel) != .loading || p.progress(h_cancel) != 0.8 {
		return error('prepared model is ${p.status(h_cancel)} at ${p.progress(h_cancel)}')
	}
	if !p.cancel(h_cancel) || p.status(h_cancel) != .cancelled || p.progress(h_cancel) != 1.0 {
		return error('prepared model cancel state is wrong')
	}
	p.update(mut d)!
	if p.status(h_cancel) != .cancelled || p.bytes(h_cancel) != 0
		|| !asset_rejected(mut p, h_cancel) {
		return error('cancelled prepared model uploaded an asset')
	}
	old_usage := p.memory_usage()
	h_release := p.request(assets.LoadSpec{
		kind: .model
		path: model_file
	})!
	wait_prepared_model(mut p, mut d, h_release)!
	if p.release(mut d, h_release)! {
		return error('releasing a prepared model reported eviction')
	}
	if p.status(h_release) != .cancelled || p.progress(h_release) != 1.0 {
		return error('released prepared model state is wrong')
	}
	p.update(mut d)!
	if p.status(h_release) != .cancelled || p.bytes(h_release) != 0
		|| p.memory_usage() != old_usage {
		return error('released prepared model uploaded an asset')
	}

	obj_file := os.join_path(dir, 'disk_model.obj')
	os.write_file(obj_file, 'v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n')!
	h_obj := p.request(assets.LoadSpec{
		kind: .model
		path: obj_file
	})!
	wait_pipeline(mut p, mut d, [h_obj], 5000)!
	if p.status(h_obj) != .ready || p.model(h_obj)!.mesh_count() != 1 {
		return error('disk OBJ model failed: ${p.status(h_obj)} ${p.last_error(h_obj)}')
	}

	// Two textured models prepare on parallel workers and upload one per update.
	mut textured := assets.new_pipeline(root_dir())
	defer {
		textured.destroy(mut d)
	}
	textured.set_max_workers(2)
	clearcoat := clearcoat_model_path()
	t1 := textured.request(assets.LoadSpec{
		kind: .model
		path: clearcoat
	})!
	t2 := textured.request(assets.LoadSpec{
		kind: .model
		path: clearcoat
	})!
	wait_pipeline(mut textured, mut d, [t1, t2], 20000)!
	if textured.status(t1) != .ready || textured.status(t2) != .ready {
		return error('parallel textured models failed: ${textured.status(t1)} / ${textured.status(t2)}')
	}
	if textured.model(t1)!.mesh_count() != 3 || textured.model(t2)!.mesh_count() != 3 {
		return error('parallel textured models have wrong mesh counts')
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(width, height)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut d := gfx.new(renderer, font, mathx.vec2(width, height))
	_ = view

	dir := os.join_path(os.temp_dir(), 'shrew_asset_pipeline_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	test_pack(dir)!

	star := os.join_path(dir, 'star.png')
	spark := os.join_path(dir, 'spark.png')
	os.cp(mask_path('star_04_a.png'), star)!
	os.cp(mask_path('spark_02_a.png'), spark)!
	manifest := os.join_path(dir, 'atlas.json')
	os.write_file(manifest, '{
  "page_size": 1024,
  "padding": 2,
  "mipmaps": false,
  "images": [
    {"name": "star", "path": "star.png"},
    {"name": "spark", "path": "spark.png"}
  ]
}
')!
	atlas_pack := os.join_path(dir, 'atlas.shrwpack')
	rebuild_atlas_pack(dir, atlas_pack, false)!
	test_manager_pack(mut d, dir, atlas_pack)!

	test_manager_async(mut d, manifest, atlas_pack)!

	all_pack := os.join_path(dir, 'all.shrwpack')
	mut builder := assets.new_pack_builder()
	builder.add_file('atlas.json', manifest)!
	builder.add_file('star.png', star)!
	builder.add_file('spark.png', spark)!
	builder.add_file('sounds/hit.wav', wav_path())!
	builder.add_file('fonts/DejaVuSans.ttf', ttf_path())!
	builder.add_file('shaders/desktop/postfx.frag.spv', shader_path())!
	builder.add_file('models/rock.glb', model_path())!
	builder.add('models/mesh.obj', 'o x\n'.bytes())!
	builder.write(all_pack)!

	test_pipeline_disk(mut d)!
	test_pipeline_pack(mut d, all_pack)!
	test_pipeline_budget(mut d)!
	test_pipeline_cancel(mut d)!
	test_pipeline_model_phases(mut d, dir)!
	println('ok: pack builder/reader/checksum; manager refs, unload, LRU budget, pack reload, async atlas progress/cancel; pipeline audio/font/shader/model from disk and pack, model progress phases, disk OBJ, prepared cancel/release, parallel textured models, refs, budget, cancel')
}
