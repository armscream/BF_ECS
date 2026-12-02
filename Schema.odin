package BF_ECS

import "../../Core"
import mth "../../Core/BF_Math"

Asset_ID :: Core.Asset_ID
Asset_Ref :: Core.Asset_Ref

Transform_Local :: struct {
	position: mth.Vec3,
	rotation: quaternion128,
	scale:    mth.Vec3,
}

Transform :: struct {
	local:          Transform_Local,
	world:          mth.Mat4,
	previous_world: mth.Mat4,
	dirty:          bool,
}

Parent :: struct {
	entity: Entity,
}

Render_Model :: struct {
	model: Asset_Ref,
	flags: Render_Instance_Flags,
}

Render_Instance_Flags :: bit_set[Render_Instance_Flag]

Render_Instance_Flag :: enum u8 {
	Visible,
	Cast_Shadow,
	Receive_Shadow,
	Static,
	Dynamic,
	Hidden,
}

Render_Material_Override :: struct {
	slot:     u16,
	material: Asset_Ref,
}

Chunk_ID :: distinct u64

// Chunk ids pack a signed (x, z, y) cell triple: bits 0..21 x, 22..43 z,
// 44..63 y. The origin (0,0,0) is id 0 and all-ones is the real (-1,-1,-1)
// cell, so the invalid sentinel is the maximum cell on every axis; the encoder
// clamps one cell short so it is unreachable.
CHUNK_XZ_MAX :: 0x1FFFFF  //  2^21 - 1
CHUNK_XZ_MIN :: -0x200000 // -2^21
CHUNK_Y_MAX  :: 0x7FFFF   //  2^19 - 1
CHUNK_Y_MIN  :: -0x80000  // -2^19

CHUNK_INVALID :: Chunk_ID(
	u64(CHUNK_XZ_MAX) | (u64(CHUNK_XZ_MAX) << 22) | (u64(CHUNK_Y_MAX) << 44),
)

Chunk_Membership :: struct {
	chunk: Chunk_ID,
}

Spatial_Bounds :: struct {
	local: mth.AABB,
	world: mth.AABB,
}

Spatial_State :: struct {
	flags: Spatial_Flags,
}

Spatial_Flags :: bit_set[Spatial_Flag]

Spatial_Flag :: enum u8 {
	Loaded,
	Active,
	Visible,
	Simulated,
	Replicated,
	Navigable,
}

Camera_Projection :: enum u8 {
	Perspective,
	Orthographic,
}

Camera :: struct {
	projection:   Camera_Projection,
	fov_y:        f32,
	aspect:       f32,
	near_plane:   f32,
	far_plane:    f32,
	ortho_height: f32,
	exposure:     f32,
}

// Marks the active camera; at most one per world. See BF_GPU.Extraction for
// selection rules.
Camera_Active :: struct {
	value: bool,
}

Light_Type :: enum u8 {
	Directional,
	Point,
	Spot,
	Area,
}

Light :: struct {
	type:         Light_Type,
	color:        mth.Vec3,
	intensity:    f32,
	range:        f32,
	inner_cone:   f32,
	outer_cone:   f32,
	size:         mth.Vec2,
	casts_shadow: bool,
}

Light_Shadow :: struct {
	enabled:     bool,
	bias:        f32,
	normal_bias: f32,
	resolution:  u32,
}

Particle_Emitter :: struct {
	system:        Asset_Ref,
	seed:          u64,
	enabled:       bool,
	rate:          f32,
	lifetime:      f32,
	max_particles: u32,
}

Physics_Body :: struct {
	body_id: u32,
}

Physics_Collider :: struct {
	shape: Asset_Ref,
	layer: u64,
	mask:  u64,
}

Physics_State :: struct {
	active: bool,
}

Replication_Mode :: enum u8 {
	Never,
	Always,
	Owner,
	OnChange,
	Continuous,
}

Replication :: struct {
	mode:     Replication_Mode,
	owner:    Entity,
	priority: u8,
	flags:    Replication_Flags,
}

Replication_Flags :: bit_set[Replication_Flag]

Replication_Flag :: enum u8 {
	Spawn,
	Destroy,
	Transform,
	Reliable,
}
