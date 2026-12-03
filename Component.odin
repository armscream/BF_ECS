package BF_ECS

import ode "ode_ecs/src"

// BF_ECS schema id, not an ODE table id. ODE table ids describe storage inside
// one database; Component_ID describes the engine-level type across databases.
Component_ID :: distinct u32
COMPONENT_INVALID :: Component_ID(0)

Component_Storage :: enum u8 {
	Table,
	Compact_Table,
	Tiny_Table,
	Tag_Table,
	Arch_Table,
}

Component_Flags :: bit_set[Component_Flag]
Component_Flag :: enum u8 {
	Runtime,
	Editor_Visible,
	Serializable,
	Replicable,
	Singleton,
	Tag,
	Spatial,
}

// Type-erased component operations. Gameplay code should normally use the typed
// ODE APIs; reflection/editor code drives these through Component_ID.
Component_Add_Proc :: proc(table: rawptr, entity: Entity) -> rawptr
Component_Get_Proc :: proc(table: rawptr, entity: Entity) -> rawptr
Component_Remove_Proc :: proc(table: rawptr, entity: Entity) -> bool
Component_Has_Proc :: proc(table: rawptr, entity: Entity) -> bool

// A component type may have several storage instances (e.g. Gameplay and
// Editor tables). Component_ID identifies the type; Component_Binding
// identifies one concrete storage instance.
Component_Binding :: struct {
	database: Database_Kind,
	storage:  Component_Storage,
	table:    rawptr,
	add:      Component_Add_Proc,
	get:      Component_Get_Proc,
	has:      Component_Has_Proc,
	remove:   Component_Remove_Proc,
}

Component_Descriptor :: struct {
	id:       Component_ID,
	name:     string,
	type_id:  typeid,
	size:     int,
	align:    int,
	flags:    Component_Flags,
	bindings: [dynamic]Component_Binding,
}

component_add_table :: proc($T: typeid, table: rawptr, entity: Entity) -> rawptr {
	t := cast(^ode.Table(T))table
	component, err := ode.add_component(t, entity)
	if err != nil do return nil
	return cast(rawptr)component
}
component_get_table :: proc($T: typeid, table: rawptr, entity: Entity) -> rawptr {
	t := cast(^ode.Table(T))table
	return cast(rawptr)ode.get_component(t, entity)
}

// Direct typed access through a raw table pointer. Unlike the type-erased
// Component_Get_Proc, this is a static call the compiler can inline on the
// extraction hot path.
component_get_typed :: #force_inline proc($T: typeid, table: rawptr, entity: Entity) -> ^T {
	t := cast(^ode.Table(T))table
	return ode.table__get_component_by_entity(t, entity)
}

// Contiguous storage access for systems that walk a whole table. Returned
// slices are only valid until the next structural change to the table.
component_table_slice_typed :: #force_inline proc($T: typeid, table: rawptr) -> []T {
	t := cast(^ode.Table(T))table
	return ode.table__slice(t)
}
component_table_entities_typed :: #force_inline proc($T: typeid, table: rawptr) -> []Entity {
	t := cast(^ode.Table(T))table
	return ode.table__entities_slice(t)
}
component_has_table :: proc($T: typeid, table: rawptr, entity: Entity) -> bool {
	t := cast(^ode.Table(T))table
	return ode.has_component(t, entity)
}
component_remove_table :: proc($T: typeid, table: rawptr, entity: Entity) -> bool {
	t := cast(^ode.Table(T))table
	return ode.remove_component(t, entity) == nil
}
component_find_table :: proc(
	registry: ^Component_Registry,
	id: Component_ID,
	database: Database_Kind,
) -> rawptr {
	return component_table(registry, id, database)
}

component_binding_find :: proc(
	descriptor: ^Component_Descriptor,
	database: Database_Kind,
) -> ^Component_Binding {
	if descriptor == nil do return nil
	for &binding in descriptor.bindings {
		if binding.database == database {
			return &binding
		}
	}
	return nil
}
component_binding_add :: proc(
	descriptor: ^Component_Descriptor,
	binding: Component_Binding,
) -> bool {
	if descriptor == nil do return false
	if component_binding_find(descriptor, binding.database) != nil do return false
	append(&descriptor.bindings, binding)
	return true
}
component_binding_get :: proc(
	registry: ^Component_Registry,
	id: Component_ID,
	database: Database_Kind,
) -> ^Component_Binding {
	if registry == nil do return nil
	descriptor := component_find(registry, id)
	if descriptor == nil do return nil
	return component_binding_find(descriptor, database)
}
component_table :: proc(
	registry: ^Component_Registry,
	id: Component_ID,
	database: Database_Kind,
) -> rawptr {
	binding := component_binding_get(registry, id, database)
	if binding == nil do return nil
	return binding.table
}
