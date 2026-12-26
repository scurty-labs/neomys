module neomys

import math
import neomys.vulkan

// Largest distance from the model origin to any vertex, used as a bounding sphere for GPU culling
// and frustum-style checks. Returns zero for an empty mesh.
pub fn mesh_bounds_radius(vertices []Vertex) f32 {
	mut best := f32(0)
	for vertex in vertices {
		distance_sq := vertex.pos[0] * vertex.pos[0] + vertex.pos[1] * vertex.pos[1] + vertex.pos[2] * vertex.pos[2]
		if distance_sq > best {
			best = distance_sq
		}
	}
	return f32(math.sqrt(f64(best)))
}

// One vertex layout for both paths: 3D meshes use xyz directly, the 2D batch writes z = 0 and multiplies
// by an orthographic matrix. Sharing the layout keeps a frame's mesh and 2D vertices in one buffer.
pub struct Vertex {
pub:
	pos   [3]f32
	color [4]f32
	uv    [2]f32
}

// CPU-side geometry. draw_mesh copies it into the frame's vertex/index buffer, so a mesh can be shared
// by any number of draws and never needs to be destroyed.
pub struct Mesh {
pub:
	vertices []Vertex
	indices  []u32
}

// Face colours for cube_mesh, in face order: back, front, left, right, bottom, top.
const cube_palette = [
	[f32(0.10), 0.12, 0.20, 1.0]!,
	[f32(0.95), 0.55, 0.15, 1.0]!,
	[f32(0.18), 0.32, 0.58, 1.0]!,
	[f32(0.30), 0.50, 0.82, 1.0]!,
	[f32(0.12), 0.16, 0.30, 1.0]!,
	[f32(0.72), 0.80, 0.95, 1.0]!,
]

// A 24-vertex cube with one colour and full-texture UVs per face, counter-clockwise seen from outside
// (the winding the 3D pipeline expects). Examples use it instead of repeating the geometry.
pub fn cube_mesh() Mesh {
	corners := [
		[f32(-0.5), -0.5, -0.5]!,
		[f32(0.5), -0.5, -0.5]!,
		[f32(0.5), 0.5, -0.5]!,
		[f32(-0.5), 0.5, -0.5]!,
		[f32(-0.5), -0.5, 0.5]!,
		[f32(0.5), -0.5, 0.5]!,
		[f32(0.5), 0.5, 0.5]!,
		[f32(-0.5), 0.5, 0.5]!,
	]
	faces := [
		[0, 3, 2, 1]!,
		[4, 5, 6, 7]!,
		[4, 7, 3, 0]!,
		[1, 2, 6, 5]!,
		[4, 0, 1, 5]!,
		[3, 7, 6, 2]!,
	]
	mut vertices := []Vertex{cap: 24}
	mut indices := []u32{cap: 36}
	for face, indices_in_face in faces {
		base := u32(face * 4)
		for corner_index, vertex_index in indices_in_face {
			uv_x := if corner_index == 1 || corner_index == 2 { f32(1) } else { f32(0) }
			uv_y := if corner_index >= 2 { f32(1) } else { f32(0) }
			vertices << Vertex{
				pos:   corners[vertex_index]
				color: cube_palette[face]
				uv:    [uv_x, uv_y]!
			}
		}
		indices << base
		indices << base + 1
		indices << base + 2
		indices << base
		indices << base + 2
		indices << base + 3
	}
	return Mesh{
		vertices: vertices
		indices:  indices
	}
}

// A copy of the mesh with every vertex colour replaced, for solid or translucent objects.
pub fn (m &Mesh) with_color(color [4]f32) Mesh {
	mut vertices := []Vertex{cap: m.vertices.len}
	for vertex in m.vertices {
		vertices << Vertex{
			pos:   vertex.pos
			color: color
			uv:    vertex.uv
		}
	}
	return Mesh{
		vertices: vertices
		indices:  m.indices.clone()
	}
}

// One draw_mesh call: a slice of the frame's mesh arrays plus the matrix pushed for it.
const max_instances = 4096

// One instance of an instanced draw: a row-major model matrix and a tint multiplied into the vertex
// colour. This is exactly the shader's vertex binding 1 (four vec4 rows plus a vec4 tint).
pub struct Instance {
pub:
	transform Mat4
	tint      [4]f32
}

// One draw_mesh_instanced call: the shared geometry range, the instance range and the view-projection.
struct InstancedDraw {
	first_index     u32
	index_count     u32
	vertex_base     u32
	first_instance  u32
	instance_count  u32
	view_projection Mat4
}

struct MeshDraw {
	first_index u32
	index_count u32
	vertex_base u32
	mvp         Mat4
	descriptor  vulkan.DescriptorSet
	// Camera distance, used to sort the transparent draw list back to front.
	depth f32
	// Blend mode for a transparent draw. Opaque draws keep the default and never read it.
	blend BlendMode = .alpha
	// Soft particle draws are deferred to the HDR window's depth-sampling pass. The planes and the
	// fade band are in view space.
	soft          bool
	soft_near     f32
	soft_far      f32
	soft_distance f32
}
