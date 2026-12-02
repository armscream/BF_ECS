package BF_ECS

import ode "ode_ecs/src"

// Thin engine-facing wrapper over ODE's deferred structural command buffer.
Command_Buffer :: struct {
	name:        string,
	ecs:         ode.Command_Buffer,
	database:    ^Database,
	initialized: bool,
}

command_buffer_init :: proc(
	buffer: ^Command_Buffer,
	database: ^Database,
	name: string,
	commands_capacity: int = 4096,
	payload_capacity: int = 256 * 1024,
) -> bool {
	assert(buffer != nil)
	assert(database != nil)
	assert(database.initialized)
	if buffer.initialized do return false

	err := ode.command_buffer_init(&buffer.ecs, &database.ecs, commands_capacity, payload_capacity)
	if err != nil do return false

	buffer.name = name
	buffer.database = database
	buffer.initialized = true
	return true
}

command_buffer_destroy :: proc(buffer: ^Command_Buffer) {
	if !command_buffer_is_valid(buffer) do return
	ode.command_buffer_terminate(&buffer.ecs)
	buffer^ = {}
}

command_buffer_is_valid :: #force_inline proc(buffer: ^Command_Buffer) -> bool {
	if buffer == nil || !buffer.initialized do return false
	return true
}
command_buffer_len :: #force_inline proc(buffer: ^Command_Buffer) -> int {
	if !command_buffer_is_valid(buffer) do return 0
	return ode.command_buffer_len(&buffer.ecs)
}
command_buffer_cap :: #force_inline proc(buffer: ^Command_Buffer) -> int {
	if !command_buffer_is_valid(buffer) do return 0
	return ode.command_buffer_cap(&buffer.ecs)
}

command_buffer_clear :: proc(buffer: ^Command_Buffer) {
	if !command_buffer_is_valid(buffer) do return
	ode.clear(&buffer.ecs)
}

// Entity creation is immediate: allocating an id does not mutate tables/views,
// so it is safe during iteration. Add components through the buffer instead.
@(deprecated = "will be moved to entity_create(world) as entity creation is immediate")
command_buffer_create_entity :: proc(buffer: ^Command_Buffer) -> Entity {
	if !command_buffer_is_valid(buffer) do return ENTITY_INVALID
	entity, err := ode.create_entity(buffer.database.ecs.overbase)
	if err != nil do return ENTITY_INVALID
	return entity
}

command_buffer_destroy_entity :: proc(
	buffer: ^Command_Buffer,
	entity: Entity,
	destroy_children: bool = false,
) -> bool {
	if !command_buffer_is_valid(buffer) do return false
	return ode.cmd_destroy_entity(&buffer.ecs, entity, destroy_children) == nil
}

command_buffer_add :: proc(
	$T: typeid,
	buffer: ^Command_Buffer,
	table: ^ode.Table(T),
	entity: Entity,
	value: T,
) -> bool {
	if !command_buffer_is_valid(buffer) || table == nil do return false
	return ode.cmd_add_component(&buffer.ecs, table, entity, value) == nil
}

command_buffer_remove :: proc(
	$T: typeid,
	buffer: ^Command_Buffer,
	table: ^ode.Table(T),
	entity: Entity,
) -> bool {
	if !command_buffer_is_valid(buffer) || table == nil do return false
	return ode.cmd_remove_component(&buffer.ecs, table, entity) == nil
}

command_buffer_add_tag :: proc(
	buffer: ^Command_Buffer,
	table: ^ode.Tag_Table,
	entity: Entity,
) -> bool {
	if !command_buffer_is_valid(buffer) || table == nil do return false
	return ode.cmd_add_tag(&buffer.ecs, table, entity) == nil
}

command_buffer_remove_tag :: proc(
	buffer: ^Command_Buffer,
	table: ^ode.Tag_Table,
	entity: Entity,
) -> bool {
	if !command_buffer_is_valid(buffer) || table == nil do return false
	return ode.cmd_remove_tag(&buffer.ecs, table, entity) == nil
}

command_buffer_set_parent :: proc(buffer: ^Command_Buffer, child: Entity, parent: Entity) -> bool {
	if !command_buffer_is_valid(buffer) do return false
	return ode.cmd_set_parent(&buffer.ecs, child, parent) == nil
}

command_buffer_remove_parent :: proc(buffer: ^Command_Buffer, child: Entity) -> bool {
	if !command_buffer_is_valid(buffer) do return false
	return ode.cmd_remove_parent(&buffer.ecs, child) == nil
}

// Synchronization point: all structural operations recorded into this buffer
// become visible here.
command_buffer_replay :: proc(buffer: ^Command_Buffer) -> (skipped: int, success: bool) {
	if !command_buffer_is_valid(buffer) do return 0, false
	count, err := ode.replay(&buffer.ecs)
	return count, err == nil
}
