// Dirty-driven transform propagation: entities with a Parent component inherit
// their parent's world matrix; dirty subtrees are recomposed root-down.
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

@(private = "file")
transform_world_valid :: #force_inline proc(world: mth.Mat4) -> bool {
	return world[0] != 0 || world[5] != 0 || world[10] != 0 || world[15] != 0
}

// Maps a component pointer back to its row. ODE tables are contiguous, and
// table__get_component_by_entity returns &rows[rid], so this is exact.
@(private = "file")
transform_row_of :: #force_inline proc(rows: []Transform, ptr: ^Transform) -> int {
	if ptr == nil || len(rows) == 0 do return -1
	base := uintptr(raw_data(rows))
	off := uintptr(ptr) - base
	if off % size_of(Transform) != 0 do return -1
	row := int(off / size_of(Transform))
	if row < 0 || row >= len(rows) do return -1
	return row
}

// transform_world_from_chain composes the local chain from the entity up to its
// root. Uses a fixed stack buffer: no per-entity allocation.
transform_world_from_chain :: proc(world: ^World, entity: Entity) -> mth.Mat4 {
	chain: [TRANSFORM_MAX_DEPTH]mth.Mat4
	count := 0

	e := entity
	for count < TRANSFORM_MAX_DEPTH {
		t := ode.table__get_component_by_entity(&world.builtin.transform, e)
		if t == nil do break
		chain[count] = transform_compose(t.local)
		count += 1
		parent := transform_parent_of(world, e)
		if parent == ENTITY_INVALID do break
		e = parent
	}

	return mth.mat4_compose_chain(chain[:count])
}

// transform_resolve_dirty classifies one row as "needs recompose" in O(depth)
// with memoisation (state: 0 unknown, 1 clean, 2 dirty). Each row is walked at
// most once per frame, so the whole pass is O(n).
@(private = "file")
transform_resolve_dirty :: proc(
	world: ^World,
	rows: []Transform,
	entities: []Entity,
	state: []u8,
	row: int,
) -> bool {
	stack: [TRANSFORM_MAX_DEPTH]int
	depth := 0
	cur := row
	result := false

	for {
		if cur < 0 || cur >= len(state) {
			result = false
			break
		}
		if state[cur] != 0 {
			result = state[cur] == 2
			break
		}
		if depth >= TRANSFORM_MAX_DEPTH {
			result = true
			break
		}
		stack[depth] = cur
		depth += 1

		if rows[cur].dirty {
			result = true
			break
		}
		parent_entity := transform_parent_of(world, entities[cur])
		if parent_entity == ENTITY_INVALID {
			result = false
			break
		}
		parent := ode.table__get_component_by_entity(&world.builtin.transform, parent_entity)
		parent_row := transform_row_of(rows, parent)
		if parent_row < 0 {
			result = false
			break
		}
		cur = parent_row
	}

	value: u8 = result ? 2 : 1
	for i in 0 ..< depth {
		state[stack[i]] = value
	}
	return result
}

transform_propagate :: proc(world: ^World) {
	if world == nil || !world.builtin_registered do return
	table := &world.builtin.transform
	rows := ode.table__slice(table)
	if len(rows) == 0 do return
	entities := ode.table__entities_slice(table)

	// Persistent per-world classification scratch; grows with the table.
	if len(world.transform_dirty_scratch) < len(rows) {
		if world.transform_dirty_scratch != nil {
			delete(world.transform_dirty_scratch, world.allocator)
		}
		world.transform_dirty_scratch = make([]u8, len(rows), world.allocator)
	}
	state := world.transform_dirty_scratch[:len(rows)]
	for &value in state do value = 0

	for i in 0 ..< len(rows) {
		if !transform_resolve_dirty(world, rows, entities, state, i) do continue
		t := &rows[i]
		t.previous_world = t.world

		// Fast path: a clean parent with a valid world lets us do one multiply
		// instead of walking the whole ancestor chain.
		composed := false
		if parent_entity := transform_parent_of(world, entities[i]); parent_entity != ENTITY_INVALID {
			if parent := ode.table__get_component_by_entity(
				&world.builtin.transform,
				parent_entity,
			); parent != nil && !parent.dirty && transform_world_valid(parent.world) {
				t.world = mth.mat4_mul(parent.world, transform_compose(t.local))
				composed = true
			}
		}
		if !composed {
			t.world = transform_world_from_chain(world, entities[i])
		}

		t.dirty = false
		// Propagated transforms must invalidate cached per-chunk render output.
		chunk_index_touch_entity(&world.chunk_index, entities[i])
	}
}

ecs_system_transform_propagation :: proc(rawptr_ctx: rawptr) {
	if rawptr_ctx == nil do return
	world := ecs_system_world(cast(^Core.Scheduler_System_Context)rawptr_ctx)
	if world == nil do return
	transform_propagate(world)
}
