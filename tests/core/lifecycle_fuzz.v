module main

import neomys

fn triangle() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.5), -0.5, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0.5), -0.5, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(1), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0), 0.5, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0.5), 1]!
			},
		]
		indices:  [u32(0), 1, 2]
	}
}

struct Rng {
mut:
	state u64
}

fn (mut rng Rng) next() u64 {
	rng.state = rng.state * 6364136223846793005 + 1442695040888963407
	return rng.state >> 33
}

// Deterministic PRNG-driven lifecycles: resource counts, target selection and teardown order vary,
// while the seed keeps failures reproducible. The suite runs it under validation.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut rng := Rng{
		state: 0x9e3779b97f4a7c15
	}
	for _ in 0 .. 8 {
		mut renderer := neomys.create_headless_renderer()!
		mut textures := []neomys.Texture{}
		mut targets := []neomys.RenderTarget{}
		mut meshes := []neomys.MeshHandle{}
		for _ in 0 .. 1 + int(rng.next() % 3) {
			size := u32(2 + int(rng.next() % 6))
			textures << renderer.create_texture(size, size, []u8{len: int(size * size * 4), init: u8(10)})!
		}
		for _ in 0 .. 1 + int(rng.next() % 2) {
			width := u32(8 + int(rng.next() % 24))
			targets << renderer.create_render_target(width, width)!
		}
		for _ in 0 .. int(rng.next() % 3) {
			meshes << renderer.upload_mesh(triangle())!
		}
		if targets.len > 0 {
			index := int(rng.next() % u64(targets.len))
			mut view := renderer.create_target_view(targets[index], neomys.ViewDesc{
				clear: [f32(0), 0, 0, 1]!
			})!
			renderer.begin_view(mut view)!
			renderer.end_view(mut view)!
		}
		for textures.len > 0 {
			index := int(rng.next() % u64(textures.len))
			mut texture := textures[index]
			renderer.destroy_texture(mut texture)!
			textures.delete(index)
		}
		for targets.len > 0 {
			index := int(rng.next() % u64(targets.len))
			mut target := targets[index]
			renderer.destroy_render_target(mut target)!
			targets.delete(index)
		}
		for meshes.len > 0 {
			index := int(rng.next() % u64(meshes.len))
			mut mesh := meshes[index]
			renderer.destroy_mesh(mut mesh)!
			meshes.delete(index)
		}
		renderer.destroy()
	}
	println('ok: PRNG lifecycle fuzz completed eight create/destroy sequences without validation errors')
}
