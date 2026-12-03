package BF_ECS

import ode "ode_ecs/src"
import "base:runtime"

World_Database_Settings :: struct {
	tables_capacity:          int,
	views_capacity:           int,
	tiny_tables_capacity:     int,
	pair_tables_capacity:     int,
	command_buffers_capacity: int,
	observers_capacity:       int,
}
World_Settings :: struct {
	// maximum # of simultaneously alive entities.
	entities_capacity:       u32,
	gameplay:                World_Database_Settings,
	spatial:                 World_Database_Settings,
	network:                 World_Database_Settings,
	editor:                  World_Database_Settings,
	// # of cmd buffers allocated up-front. The scheduler overwrites this with its worker count.
	command_buffer_payload:  int,
	command_buffer_commands: int,
	initial_view_capacity:   int,
	// Row capacity of every built-in component table created by
	// world_register_builtin_components.
	builtin_capacity:        int,
	// Optional chunk-index settings; pass nil to use defaults.
	chunk_index:             ^Chunk_Index_Settings,
}
// Sensible first default.
WORLD_DEFAULT_DATABASE_SETTINGS :: World_Database_Settings {
	tables_capacity          = 128,
	views_capacity           = 64,
	tiny_tables_capacity     = 32,
	pair_tables_capacity     = 16,
	command_buffers_capacity = 32,
	observers_capacity       = 16,
}
// Sensible first default.
WORLD_DEFAULT_SETTINGS :: World_Settings {
	entities_capacity       = 65_536,
	gameplay                = WORLD_DEFAULT_DATABASE_SETTINGS,
	spatial                 = WORLD_DEFAULT_DATABASE_SETTINGS,
	network                 = WORLD_DEFAULT_DATABASE_SETTINGS,
	editor                  = WORLD_DEFAULT_DATABASE_SETTINGS,
	// Command buffers are preallocated and never grow: `command_buffer__append`
	// and `command_buffer__record_add` return Container_Is_Full once the fixed
	// `commands`/`payload` slices are exhausted. One buffer is allocated per
	// scheduler worker, so keep the default modest and raise it in project
	// settings for systems that record many structural commands per frame.
	command_buffer_commands = 128,
	command_buffer_payload  = 4 * 1024,
	initial_view_capacity   = 64,
	builtin_capacity        = BUILTIN_COMPONENT_DEFAULT_CAPACITY,
}

World :: struct {
	allocator:       runtime.Allocator,
	settings:        World_Settings,
	// Shared entity namespace.
	overbase:        ode.Overbase,
	entities:        Entity_Store,
	// ECS databases.
	gameplay:        Database,
	spatial:         Database,
	network:         Database,
	editor:          Database,
	custom:          Database,
	// Persistent semantic views.
	views:           World_Views,
	registry:        Component_Registry,
	// Built-in storage owned by the world, published through `registry` by
	// world_register_builtin_components.
	builtin:            Builtin_Tables,
	builtin_registered: bool,
	command_buffers: []ode.Command_Buffer, // 1 per scheduler worker.
	// Runtime chunk index: Chunk_ID -> Chunk_Runtime + entity membership.
	chunk_index:     Chunk_Index,
	// Per-frame transform dirty classification scratch (one byte per transform
	// row). Reused across frames to keep propagation allocation-free.
	transform_dirty_scratch: []u8,
	tick:            u64,
	frame_idx:       u64,
}

World_Views :: struct {
	// Every view created via world_view_create.
	all:              [dynamic]^View,
	transforms:       ^View,
	render_models:    ^View,
	chunk_membership: ^View,
	spatial_bounds:   ^View,
	replication:      ^View,
}

// Initializes one world-owned database against the shared entity namespace.
@(private = "file")
world_init_database :: proc(
	world: ^World,
	db: ^Database,
	kind: Database_Kind,
	name: string,
	settings: World_Database_Settings,
) -> bool {
	return database_init(
		db,
		&world.overbase,
		kind,
		name,
		world.allocator,
		settings.tables_capacity,
		settings.views_capacity,
		settings.tables_capacity,
		settings.pair_tables_capacity,
		settings.command_buffers_capacity,
		settings.observers_capacity,
	)
}

world_create :: proc(
	settings: World_Settings = WORLD_DEFAULT_SETTINGS,
	allocator: runtime.Allocator = context.allocator,
) -> ^World {
	world := new(World, allocator)
	world.allocator = allocator
	world.settings = settings
	ode.overbase_init(
		&world.overbase,
		settings.entities_capacity,
		4, // Reserve room for multiple DBs.
		allocator,
	)
	entity_store_init(&world.entities, &world.overbase)
	component_registry_init(&world.registry, allocator, settings.gameplay.tables_capacity)

	if !world_init_database(world, &world.gameplay, .Gameplay, "Gameplay", settings.gameplay) {
		world_destroy(world)
		return nil
	}
	if !world_init_database(world, &world.spatial, .Spatial, "Spatial", settings.spatial) {
		world_destroy(world)
		return nil
	}
	if !world_init_database(world, &world.network, .Network, "Network", settings.network) {
		world_destroy(world)
		return nil
	}
	if !world_init_database(world, &world.editor, .Editor, "Editor", settings.editor) {
		world_destroy(world)
		return nil
	}

	// The scheduler overwrites the cap with its worker count.
	if !world_init_command_buffers(world) {
		world_destroy(world)
		return nil
	}

	chunk_settings := CHUNK_INDEX_DEFAULT_SETTINGS
	if world.settings.chunk_index != nil {
		chunk_settings = world.settings.chunk_index^
	}
	if !chunk_index_init(&world.chunk_index, chunk_settings, allocator) {
		world_destroy(world)
		return nil
	}

	// A non-positive capacity opts out (tests that own their own schema).
	if settings.builtin_capacity > 0 {
		if !world_register_builtin_components(world, settings.builtin_capacity) {
			world_destroy(world)
			return nil
		}
	}

	return world
}

world_destroy :: proc(world: ^World) {
	if world == nil do return
	// ECS-owned objects must go before their databases.
	world_destroy_views(world)
	world_destroy_command_buffers(world)
	chunk_index_destroy(&world.chunk_index)
	if world.transform_dirty_scratch != nil {
		delete(world.transform_dirty_scratch, world.allocator)
	}

	database_destroy(&world.editor)
	database_destroy(&world.network)
	database_destroy(&world.spatial)
	database_destroy(&world.gameplay)
	database_destroy(&world.custom)

	component_registry_destroy(&world.registry)
	entity_store_destroy(&world.entities)
	ode.overbase_terminate(&world.overbase)
	free(world, world.allocator)
}

world_begin_frame :: proc(world: ^World, frame_idx: u64) {
	if world == nil do return
	world.frame_idx = frame_idx
}
world_end_frame :: proc(world: ^World) {
	if world == nil do return
	// Packing policy belongs to the scheduler's ECS stage; not done here yet.
}

world_create_entity :: proc(world: ^World) -> Entity {
	if world == nil do return ENTITY_INVALID
	return entity_create(&world.entities)
}
world_destroy_entity :: proc(world: ^World, entity: ^Entity) -> bool {
	if world == nil || entity == nil do return false
	return entity_destroy(&world.entities, entity^)
}
world_entity_is_alive :: proc(world: ^World, entity: Entity) -> bool {
	if world == nil do return false
	return entity_is_alive(&world.entities, entity)
}
world_entity_count :: proc(world: ^World) -> int {
	if world == nil do return 0
	return entity_count(&world.entities)
}

world_register_component :: proc(
	$T: typeid,
	world: ^World,
	database: Database_Kind,
	name: string,
	table: ^ode.Table(T),
	flags: Component_Flags = {.Runtime},
) -> Component_ID {
	assert(world != nil)
	return component_register_table(T, &world.registry, database, name, table, flags)
}

world_init_command_buffers :: proc(world: ^World) -> bool {
	if world == nil do return false
	count := world.settings.gameplay.command_buffers_capacity
	if count <= 0 do return false
	world.command_buffers = make([]ode.Command_Buffer, count, world.allocator)
	for i in 0 ..< count {
		if err := ode.command_buffer__init(
			&world.command_buffers[i],
			&world.gameplay.ecs,
			world.settings.command_buffer_commands,
			world.settings.command_buffer_payload,
		); err != nil {
			// Terminate everything already initialized.
			for j in 0 ..< i {ode.command_buffer__terminate(&world.command_buffers[j])}
			delete(world.command_buffers, world.allocator)
			world.command_buffers = nil
			return false
		}
	}
	return true
}
world_destroy_command_buffers :: proc(world: ^World) {
	if world == nil do return
	for &buffer in world.command_buffers {ode.command_buffer_terminate(&buffer)}
	if len(world.command_buffers) > 0 {delete(world.command_buffers, world.allocator)}

	world.command_buffers = nil
}
world_command_buffer :: #force_inline proc(world: ^World, worker_id: int) -> ^ode.Command_Buffer {
	if world == nil do return nil
	if worker_id < 0 || worker_id >= len(world.command_buffers) do return nil
	return &world.command_buffers[worker_id]
}
world_reset_command_buffers :: proc(world: ^World) {
	if world == nil do return
	for &buffer in world.command_buffers {ode.command_buffer__clear(&buffer)}
}

world_view_create :: proc(
	world: ^World,
	database: Database_Kind,
	name: string,
	includes: []^ode.Shared_Table,
	excludes: []^ode.Shared_Table = nil,
	any_of: []^ode.Shared_Table = nil,
	filter: proc(row: ^ode.View_Row, user_data: rawptr) -> bool = nil,
) -> ^View {
	if world == nil do return nil
	db := world_database(world, database)
	if db == nil || !db.initialized do return nil
	view := new(View, world.allocator)
	if !view_init(view, db, name, includes, excludes, any_of, filter) {
		free(view, world.allocator)
		return nil
	}
	append(&world.views.all, view)
	return view
}

// Chunk accessors delegate to the index so World stays the single entry point.
world_chunk_index :: #force_inline proc(world: ^World) -> ^Chunk_Index {
	if world == nil do return nil
	if !chunk_index_is_valid(&world.chunk_index) do return nil
	return &world.chunk_index
}

world_chunk_set_states :: proc(
	world: ^World,
	id: Chunk_ID,
	states: Chunk_States,
) -> bool {
	idx := world_chunk_index(world)
	if idx == nil do return false
	return chunk_index_set_states(idx, id, states)
}

world_chunk_toggle_state :: proc(
	world: ^World,
	id: Chunk_ID,
	state: Chunk_State,
	on: bool,
) -> bool {
	idx := world_chunk_index(world)
	if idx == nil do return false
	return chunk_index_toggle_state(idx, id, state, on)
}

world_chunk_has_state :: proc(
	world: ^World,
	id: Chunk_ID,
	state: Chunk_State,
) -> bool {
	idx := world_chunk_index(world)
	if idx == nil do return false
	return chunk_index_has_state(idx, id, state)
}

world_chunk_states :: proc(
	world: ^World,
	id: Chunk_ID,
) -> Chunk_States {
	idx := world_chunk_index(world)
	if idx == nil do return {}
	return chunk_index_states(idx, id)
}

// Systems that mutate a chunk-resident component in place call this so render
// extraction drops its cached chunk. Transform writes and membership changes
// invalidate automatically.
world_chunk_touch_entity :: proc(world: ^World, entity: Entity) -> bool {
	idx := world_chunk_index(world)
	if idx == nil do return false
	return chunk_index_touch_entity(idx, entity)
}

// Turns .Active and .Visible on or off together; streaming state is untouched.
world_chunk_set_visible :: proc(
	world: ^World,
	id: Chunk_ID,
	on: bool,
) -> bool {
	idx := world_chunk_index(world)
	if idx == nil do return false
	ok_a := chunk_index_toggle_state(idx, id, .Active, on)
	ok_v := chunk_index_toggle_state(idx, id, .Visible, on)
	return ok_a && ok_v
}

world_chunk_set_simulated :: proc(
	world: ^World,
	id: Chunk_ID,
	on: bool,
) -> bool {
	return world_chunk_toggle_state(world, id, .Simulated, on)
}

world_chunk_set_replicated :: proc(
	world: ^World,
	id: Chunk_ID,
	on: bool,
) -> bool {
	return world_chunk_toggle_state(world, id, .Replicated, on)
}

world_chunk_set_navigable :: proc(
	world: ^World,
	id: Chunk_ID,
	on: bool,
) -> bool {
	return world_chunk_toggle_state(world, id, .Navigable, on)
}

world_chunk_active_count :: #force_inline proc(world: ^World) -> int {
	idx := world_chunk_index(world)
	if idx == nil do return 0
	return chunk_index_active_count(idx)
}

world_chunk_visible_count :: #force_inline proc(world: ^World) -> int {
	idx := world_chunk_index(world)
	if idx == nil do return 0
	return chunk_index_visible_count(idx)
}

world_chunk_for_each_active :: proc(
	world: ^World,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	idx := world_chunk_index(world)
	if idx == nil do return false
	return chunk_index_for_each_active(idx, visit, user_data)
}

world_chunk_for_each_visible :: proc(
	world: ^World,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	idx := world_chunk_index(world)
	if idx == nil do return false
	return chunk_index_for_each_visible(idx, visit, user_data)
}

world_chunk_collect_visible :: #force_inline proc(world: ^World) -> []Chunk_ID {
	idx := world_chunk_index(world)
	if idx == nil do return nil
	return chunk_index_collect_visible(idx)
}

world_chunk_collect_active :: #force_inline proc(world: ^World) -> []Chunk_ID {
	idx := world_chunk_index(world)
	if idx == nil do return nil
	return chunk_index_collect_active(idx)
}
world_destroy_views :: proc(world: ^World) {
	if world == nil do return
	views := &world.views

	for v in world.views.all {
		view_destroy(v)
		if v != nil do free(v, world.allocator)
	}
	delete(world.views.all)

	view_destroy(views.chunk_membership)
	view_destroy(views.render_models)
	view_destroy(views.replication)
	view_destroy(views.spatial_bounds)
	view_destroy(views.transforms)

	if world.views.transforms != nil {free(world.views.transforms, world.allocator)}
	if world.views.render_models != nil {free(world.views.render_models, world.allocator)}
	if world.views.chunk_membership != nil {free(world.views.chunk_membership, world.allocator)}
	if world.views.spatial_bounds != nil {free(world.views.spatial_bounds, world.allocator)}
	if world.views.replication != nil {free(world.views.replication, world.allocator)}

	views^ = {}
}