// Engine/src/Modules/BF_ECS/Transform.odin
//
// Dirty-driven transform propagation. Entities with a Parent component inherit
// their parent's world matrix; every dirty subtree is recomposed root-down
// before render extraction runs.

package BF_ECS

import ode "ode_ecs/src"
import Core "../../Core"
import mth "../../Core/BF_Math"

TRANSFORM_MAX_DEPTH :: 128

ECS_SYSTEM_NAME_TRANSFORM :: "ECS.TransformPropagation"

transform_compose :: proc(local: Transform_Local) -> mth.Mat4 {
	return mth.mat4_from_trs(local.position, local.rotation, local.scale)
}

transform_parent_of :: proc(world: ^World, entity: Entity) -> Entity {
	if world == nil || !world.builtin_registered do return ENTITY_INVALID
	parent := ode.table__get_component_by_entity(&world.builtin.parent, entity)
	if parent == nil do return ENTITY_INVALID
	return parent.entity
}

transform_ancestor_dirty :: proc(world: ^World, entity: Entity) -> bool {
	e := entity
	for _ in 0 ..< TRANSFORM_MAX_DEPTH {
		parent := transform_parent_of(world, e)
		if parent == ENTITY_INVALID do return false
		t := ode.table__get_component_by_entity(&world.builtin.transform, parent)
		if t == nil do return false
		if t.dirty do return true
		e = parent
	}
	return false
}

transform_world_from_chain :: proc(world: ^World, entity: Entity) -> mth.Mat4 {
	chain := make([dynamic]mth.Mat4, 0, 8, context.temp_allocator)
	defer delete(chain)

	e := entity
	for _ in 0 ..< TRANSFORM_MAX_DEPTH {
		t := ode.table__get_component_by_entity(&world.builtin.transform, e)
		if t == nil do break
		append(&chain, transform_compose(t.local))
		parent := transform_parent_of(world, e)
		if parent == ENTITY_INVALID do break
		e = parent
	}

	out := mth.MAT4_IDENTITY
	for i := len(chain) - 1; i >= 0; i -= 1 {
		out = mth.mat4_mul(out, chain[i])
	}
	return out
}

transform_propagate :: proc(world: ^World) {
	if world == nil || !world.builtin_registered do return
	table := &world.builtin.transform
	rows := ode.table__slice(table)
	if len(rows) == 0 do return
	entities := ode.table__entities_slice(table)

	dirty := make([]bool, len(rows), context.temp_allocator)
	defer delete(dirty, context.temp_allocator)

	any := false
	for i in 0 ..< len(rows) {
		if rows[i].dirty || transform_ancestor_dirty(world, entities[i]) {
			dirty[i] = true
			any = true
		}
	}
	if !any do return

	for i in 0 ..< len(rows) {
		if !dirty[i] do continue
		t := &rows[i]
		t.previous_world = t.world
		t.world = transform_world_from_chain(world, entities[i])
		t.dirty = false
	}
}

ecs_system_transform_propagation :: proc(rawptr_ctx: rawptr) {
	if rawptr_ctx == nil do return
	world := ecs_system_world(cast(^Core.Scheduler_System_Context)rawptr_ctx)
	if world == nil do return
	transform_propagate(world)
}
