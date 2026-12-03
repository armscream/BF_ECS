// Built-in component tables. Every built-in component in Schema.odin gets one
// concrete ODE table per owning database, published through the world's
// Component_Registry. Tables live inline on the World and are torn down with
// their database, so there is no separate teardown entry point.
package BF_ECS

import ode "ode_ecs/src"

// Stable registry names; renaming one is an API break.
COMPONENT_NAME_TRANSFORM :: "Transform"
COMPONENT_NAME_PARENT :: "Parent"
COMPONENT_NAME_RENDER_MODEL :: "Render_Model"
COMPONENT_NAME_RENDER_MATERIAL_OVERRIDE :: "Render_Material_Override"
COMPONENT_NAME_CHUNK_MEMBERSHIP :: "Chunk_Membership"
COMPONENT_NAME_SPATIAL_BOUNDS :: "Spatial_Bounds"
COMPONENT_NAME_SPATIAL_STATE :: "Spatial_State"
COMPONENT_NAME_CAMERA :: "Camera"
COMPONENT_NAME_CAMERA_ACTIVE :: "Camera_Active"
COMPONENT_NAME_LIGHT :: "Light"

// Default row capacity for built-in tables (ODE tables are fixed-capacity).
// Engine worlds size this from Project_Settings.ecs_settings instead.
BUILTIN_COMPONENT_DEFAULT_CAPACITY :: 4096

// Owned by the World; registered into the Component_Registry so type-erased
// consumers can reach them through Component_Binding.
Builtin_Tables :: struct {
	transform:         ode.Table(Transform),
	parent:            ode.Table(Parent),
	render_model:      ode.Table(Render_Model),
	material_override: ode.Table(Render_Material_Override),
	chunk_membership:  ode.Table(Chunk_Membership),
	spatial_bounds:    ode.Table(Spatial_Bounds),
	spatial_state:     ode.Table(Spatial_State),
	camera:            ode.Table(Camera),
	camera_active:     ode.Table(Camera_Active),
	light:             ode.Table(Light),
}

// Creates and registers every built-in table. Idempotent. On partial failure
// already-created tables stay attached to their database and are terminated by
// `world_destroy`; `builtin_registered` is left false.
world_register_builtin_components :: proc(
	world: ^World,
	capacity: int = BUILTIN_COMPONENT_DEFAULT_CAPACITY,
) -> bool {
	if world == nil do return false
	if world.builtin_registered do return true
	if capacity <= 0 do return false

	b := &world.builtin

	if !builtin_table_register(Transform, world, .Gameplay, COMPONENT_NAME_TRANSFORM, &b.transform, capacity, {.Runtime, .Editor_Visible, .Serializable, .Replicable}) do return false
	if !builtin_table_register(Parent, world, .Gameplay, COMPONENT_NAME_PARENT, &b.parent, capacity, {.Runtime, .Serializable}) do return false
	if !builtin_table_register(Render_Model, world, .Gameplay, COMPONENT_NAME_RENDER_MODEL, &b.render_model, capacity, {.Runtime, .Editor_Visible, .Serializable}) do return false
	if !builtin_table_register(Render_Material_Override, world, .Gameplay, COMPONENT_NAME_RENDER_MATERIAL_OVERRIDE, &b.material_override, capacity, {.Runtime, .Editor_Visible, .Serializable}) do return false
	if !builtin_table_register(Camera, world, .Gameplay, COMPONENT_NAME_CAMERA, &b.camera, capacity, {.Runtime, .Editor_Visible, .Serializable}) do return false
	if !builtin_table_register(Camera_Active, world, .Gameplay, COMPONENT_NAME_CAMERA_ACTIVE, &b.camera_active, capacity, {.Runtime, .Editor_Visible}) do return false
	if !builtin_table_register(Light, world, .Gameplay, COMPONENT_NAME_LIGHT, &b.light, capacity, {.Runtime, .Editor_Visible, .Serializable}) do return false
	if !builtin_table_register(Chunk_Membership, world, .Spatial, COMPONENT_NAME_CHUNK_MEMBERSHIP, &b.chunk_membership, capacity, {.Runtime, .Serializable, .Spatial}) do return false
	if !builtin_table_register(Spatial_Bounds, world, .Spatial, COMPONENT_NAME_SPATIAL_BOUNDS, &b.spatial_bounds, capacity, {.Runtime, .Spatial}) do return false
	if !builtin_table_register(Spatial_State, world, .Spatial, COMPONENT_NAME_SPATIAL_STATE, &b.spatial_state, capacity, {.Runtime, .Spatial, .Replicable}) do return false

	world.builtin_registered = true
	return true
}

// Legacy alias for world_register_builtin_components.
register_built_in_components :: proc(world: ^World) -> bool {
	return world_register_builtin_components(world)
}

@(private = "file")
builtin_table_register :: proc(
	$T: typeid,
	world: ^World,
	database: Database_Kind,
	name: string,
	table: ^ode.Table(T),
	capacity: int,
	flags: Component_Flags,
) -> bool {
	db := world_database(world, database)
	if db == nil || !db.initialized do return false
	if ode.table__init(table, &db.ecs, capacity) != nil do return false
	if world_register_component(T, world, database, name, table, flags) == COMPONENT_INVALID {
		ode.table__terminate(table)
		return false
	}
	return true
}

// Typed access for engine code that already holds the World.
world_builtin_tables :: #force_inline proc(world: ^World) -> ^Builtin_Tables {
	if world == nil || !world.builtin_registered do return nil
	return &world.builtin
}

// world_reserve_builtin grows every built-in table to at least `capacity` rows
// and repairs any attached views. Clamped to the world's entity capacity: a
// table cannot hold more rows than the overbase can index (eid_to_rid is sized
// from it). Call at a frame boundary, not while iterating builtin slices.
world_reserve_builtin :: proc(world: ^World, capacity: int) -> bool {
	if world == nil || !world.builtin_registered do return false
	cap := min(capacity, int(world.settings.entities_capacity))
	if cap <= 0 do return false

	b := &world.builtin
	if ode.table__reserve(&b.transform, cap) != nil do return false
	if ode.table__reserve(&b.parent, cap) != nil do return false
	if ode.table__reserve(&b.render_model, cap) != nil do return false
	if ode.table__reserve(&b.material_override, cap) != nil do return false
	if ode.table__reserve(&b.camera, cap) != nil do return false
	if ode.table__reserve(&b.camera_active, cap) != nil do return false
	if ode.table__reserve(&b.light, cap) != nil do return false
	if ode.table__reserve(&b.chunk_membership, cap) != nil do return false
	if ode.table__reserve(&b.spatial_bounds, cap) != nil do return false
	if ode.table__reserve(&b.spatial_state, cap) != nil do return false

	world.settings.builtin_capacity = cap
	return true
}
