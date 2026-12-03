// Runtime chunk index: world-space streaming units (not ECS archetypes).
// Accelerates the persistent Chunk_Membership component with per-chunk runtime
// state, dense entity lists, and an entity -> chunk reverse lookup. Membership
// changes funnel through here so the index and component stay in sync.

package BF_ECS

import mth "../../Core/BF_Math"
import "base:runtime"
import "core:math"

// Persistent per-chunk metadata, independent of the runtime lifecycle and
// subsystem state bits below.
Chunk_Flags :: bit_set[Chunk_Flag]
Chunk_Flag :: enum {
	Persistent,
	Streamable,
	Loaded,
	Visible,
	Simulated,
	Replicated,
	Baked,
}

// Serialized into the BMAP metadata section; consumed by BF_MapDB.
Map_Flags :: bit_set[Map_Flag]
Map_Flag :: enum u8 {
	Streaming,
	Persistent,
	Editor,
	Runtime,
}

// Streaming lifecycle, independent of the per-subsystem Chunk_State bits.
Chunk_Runtime_State :: enum u8 {
	Unloaded,
	Loading,
	Loaded,
	Activating,
	Active,
	Unloading,
}

Chunk_State :: enum u8 {
	Loaded,      // chunk assets / entities are resident
	Active,      // participates in regular simulation
	Visible,     // contributes to renderer extraction
	Simulated,   // gameplay systems tick entities in this chunk
	Replicated,  // server replicates chunk to interested clients
	Navigable,   // AI / navigation can pathfind through this chunk
}
Chunk_States :: bit_set[Chunk_State]

// Per-chunk CPU-side state, updated as chunks stream in / out.
Chunk_Runtime :: struct {
	id:             Chunk_ID,
	state:          Chunk_Runtime_State,
	states:         Chunk_States,
	bounds:         mth.AABB,
	flags:          Chunk_Flags,
	entity_count:   u32,
	loaded_tick:    u64,
	last_used_tick: u64,
	// Monotonic, never reused. Bumped by membership changes and by
	// chunk_index_touch[_entity] so per-chunk caches (render extraction) can
	// skip unchanged chunks.
	content_version: u64,
}

Chunk_Index_Settings :: struct {
	// World-space chunk edge; coordinates are floor(pos / chunk_size).
	chunk_size:      f32,
	// Initial dense-array capacity for runtimes and per-chunk entity lists.
	initial_capacity: int,
	// Dense entity reverse-lookup capacity, indexed by entity_id.ix. Grows on
	// demand, so this is only the initial allocation.
	entity_capacity:  int,
}

CHUNK_INDEX_DEFAULT_SETTINGS :: Chunk_Index_Settings {
	chunk_size       = 64.0,
	initial_capacity = 256,
	entity_capacity  = 65_536,
}

// Sentinel for "entity is not in a chunk" in the dense reverse-lookup arrays.
CHUNK_ENTITY_NONE :: i32(-1)

Chunk_Index :: struct {
	allocator: runtime.Allocator,
	settings:  Chunk_Index_Settings,
	// Dense runtimes, parallel to chunk_entities.
	runtimes:       [dynamic]Chunk_Runtime,
	// Chunk_ID -> dense index into `runtimes` / `chunk_entities`.
	runtime_by_id:  map[Chunk_ID]int,
	// Per-chunk entity lists, parallel to `runtimes`.
	chunk_entities: [dynamic][dynamic]Entity,
	// Dense entity reverse lookup: entity_id.ix -> dense index into
	// `chunk_entities` (NOT Chunk_ID), or CHUNK_ENTITY_NONE.
	entity_chunk:   []i32,
	// Dense slot within the owning chunk's entity list, or CHUNK_ENTITY_NONE.
	// Gives O(1) membership removal instead of a per-chunk linear scan.
	entity_slot:    []i32,
	// Generation of the entity that owns each dense slot. Entity ids are
	// recycled with a bumped generation; validating it keeps a stale entry for
	// a destroyed entity from aliasing a new entity that reuses the same ix.
	entity_gen:     []u32,
	// High-water mark for content versions. Every bump hands out a value above
	// this, so a version never repeats even after a chunk is unregistered and
	// registered again (which resets a runtime's version).
	next_content_version: u64,
}

chunk_index_init :: proc(
	index: ^Chunk_Index,
	settings: Chunk_Index_Settings = CHUNK_INDEX_DEFAULT_SETTINGS,
	allocator: runtime.Allocator = context.allocator,
) -> bool {
	if index == nil do return false
	if index.allocator.procedure != nil do return false
	if settings.initial_capacity < 0 do return false
	if settings.entity_capacity < 0 do return false
	if settings.chunk_size < 0 do return false

	index.allocator = allocator
	index.settings = settings
	index.runtimes = make([dynamic]Chunk_Runtime, 0, settings.initial_capacity, allocator)
	index.runtime_by_id = make(map[Chunk_ID]int, allocator)
	index.chunk_entities = make([dynamic][dynamic]Entity, 0, settings.initial_capacity, allocator)
	index.entity_chunk = make([]i32, settings.entity_capacity, allocator)
	index.entity_slot = make([]i32, settings.entity_capacity, allocator)
	index.entity_gen = make([]u32, settings.entity_capacity, allocator)
	for &value in index.entity_chunk do value = CHUNK_ENTITY_NONE
	for &value in index.entity_slot do value = CHUNK_ENTITY_NONE
	index.next_content_version = 1
	return true
}

// Grows the dense reverse-lookup arrays so `eid_ix` is addressable. Idempotent
// and allocation-free once the capacity covers the id.
@(private = "file")
chunk_index_ensure_entity_capacity :: proc(index: ^Chunk_Index, eid_ix: int) -> bool {
	if eid_ix < 0 do return false
	if eid_ix < len(index.entity_chunk) do return true

	new_cap := max(len(index.entity_chunk), 64)
	for new_cap <= eid_ix do new_cap *= 2

	new_chunk := make([]i32, new_cap, index.allocator)
	new_slot := make([]i32, new_cap, index.allocator)
	new_gen := make([]u32, new_cap, index.allocator)
	for &value in new_chunk do value = CHUNK_ENTITY_NONE
	for &value in new_slot do value = CHUNK_ENTITY_NONE
	copy(new_chunk, index.entity_chunk)
	copy(new_slot, index.entity_slot)
	copy(new_gen, index.entity_gen)
	delete(index.entity_chunk, index.allocator)
	delete(index.entity_slot, index.allocator)
	delete(index.entity_gen, index.allocator)
	index.entity_chunk = new_chunk
	index.entity_slot = new_slot
	index.entity_gen = new_gen
	return true
}

chunk_index_destroy :: proc(index: ^Chunk_Index) {
	if index == nil do return
	if index.allocator.procedure == nil do return
	for &list in index.chunk_entities {
		delete(list)
	}
	delete(index.chunk_entities)
	delete(index.runtimes)
	delete(index.runtime_by_id)
	delete(index.entity_chunk, index.allocator)
	delete(index.entity_slot, index.allocator)
	delete(index.entity_gen, index.allocator)
	index^ = {}
}

chunk_index_is_valid :: #force_inline proc(index: ^Chunk_Index) -> bool {
	if index == nil do return false
	return index.allocator.procedure != nil
}

// Declares a chunk at runtime. Returns the dense runtime pointer (stable for
// the index's lifetime) or nil on failure (invalid id, duplicate).
chunk_index_register :: proc(
	index: ^Chunk_Index,
	id: Chunk_ID,
	bounds: mth.AABB,
	flags: Chunk_Flags = {},
) -> ^Chunk_Runtime {
	if !chunk_index_is_valid(index) do return nil
	if id == CHUNK_INVALID do return nil
	if id in index.runtime_by_id do return nil

	dense := len(index.runtimes)
	append(&index.runtimes, Chunk_Runtime {
		id              = id,
		bounds          = bounds,
		flags           = flags,
		content_version = 1,
	})
	list := make([dynamic]Entity, 0, 16, index.allocator)
	append(&index.chunk_entities, list)
	index.runtime_by_id[id] = dense
	return &index.runtimes[dense]
}

// Removes a chunk and clears its entities' reverse-lookup entries; callers are
// expected to also clear/replace the Chunk_Membership component.
chunk_index_unregister :: proc(index: ^Chunk_Index, id: Chunk_ID) -> bool {
	if !chunk_index_is_valid(index) do return false
	dense, ok := index.runtime_by_id[id]
	if !ok do return false

	list := index.chunk_entities[dense]
	for entity in list {
		if entity.ix >= 0 && entity.ix < len(index.entity_chunk) {
			if int(index.entity_chunk[entity.ix]) == dense {
				index.entity_chunk[entity.ix] = CHUNK_ENTITY_NONE
				index.entity_slot[entity.ix] = CHUNK_ENTITY_NONE
			}
		}
	}
	delete(list)

	// swap-remove from dense arrays to keep them packed
	last := len(index.runtimes) - 1
	if dense != last {
		index.runtimes[dense] = index.runtimes[last]
		index.chunk_entities[dense] = index.chunk_entities[last]
		moved_id := index.runtimes[dense].id
		index.runtime_by_id[moved_id] = dense
		// The moved chunk's entities must now resolve to `dense`, not `last`.
		// Guard on the old dense index so a stale entry for a recycled id is not
		// rewritten.
		for entity in index.chunk_entities[dense] {
			if entity.ix >= 0 && entity.ix < len(index.entity_chunk) {
				if int(index.entity_chunk[entity.ix]) == last {
					index.entity_chunk[entity.ix] = i32(dense)
				}
			}
		}
	}
	pop(&index.runtimes)
	pop(&index.chunk_entities)
	delete_key(&index.runtime_by_id, id)
	return true
}

chunk_index_contains :: #force_inline proc(index: ^Chunk_Index, id: Chunk_ID) -> bool {
	if !chunk_index_is_valid(index) do return false
	_, ok := index.runtime_by_id[id]
	return ok
}

chunk_index_get :: #force_inline proc(index: ^Chunk_Index, id: Chunk_ID) -> ^Chunk_Runtime {
	if !chunk_index_is_valid(index) do return nil
	dense, ok := index.runtime_by_id[id]
	if !ok do return nil
	return &index.runtimes[dense]
}

chunk_index_set_state :: proc(index: ^Chunk_Index, id: Chunk_ID, state: Chunk_Runtime_State) -> bool {
	rt := chunk_index_get(index, id)
	if rt == nil do return false
	rt.state = state
	return true
}

// Subsystem-state bits are independent of the streaming lifecycle set by
// chunk_index_set_state.
chunk_index_set_states :: proc(
	index: ^Chunk_Index,
	id: Chunk_ID,
	states: Chunk_States,
) -> bool {
	rt := chunk_index_get(index, id)
	if rt == nil do return false
	rt.states = states
	return true
}

chunk_index_toggle_state :: proc(
	index: ^Chunk_Index,
	id: Chunk_ID,
	state: Chunk_State,
	on: bool,
) -> bool {
	rt := chunk_index_get(index, id)
	if rt == nil do return false
	if on {
		rt.states |= {state}
	} else {
		rt.states -= {state}
	}
	return true
}

chunk_index_clear_states :: proc(index: ^Chunk_Index, id: Chunk_ID) -> bool {
	rt := chunk_index_get(index, id)
	if rt == nil do return false
	rt.states = {}
	return true
}

chunk_index_has_state :: proc(
	index: ^Chunk_Index,
	id: Chunk_ID,
	state: Chunk_State,
) -> bool {
	rt := chunk_index_get(index, id)
	if rt == nil do return false
	return state in rt.states
}

chunk_index_states :: #force_inline proc(
	index: ^Chunk_Index,
	id: Chunk_ID,
) -> Chunk_States {
	rt := chunk_index_get(index, id)
	if rt == nil do return {}
	return rt.states
}

// Counters are O(N) but allocation-free; iteration uses a callback so consumers
// can avoid per-frame allocation.
chunk_index_state_count :: proc(index: ^Chunk_Index, state: Chunk_State) -> int {
	if !chunk_index_is_valid(index) do return 0
	n := 0
	for &rt in index.runtimes {
		if state in rt.states do n += 1
	}
	return n
}

chunk_index_active_count :: #force_inline proc(index: ^Chunk_Index) -> int {
	return chunk_index_state_count(index, .Active)
}

chunk_index_visible_count :: #force_inline proc(index: ^Chunk_Index) -> int {
	return chunk_index_state_count(index, .Visible)
}

chunk_index_simulated_count :: #force_inline proc(index: ^Chunk_Index) -> int {
	return chunk_index_state_count(index, .Simulated)
}

chunk_index_replicated_count :: #force_inline proc(index: ^Chunk_Index) -> int {
	return chunk_index_state_count(index, .Replicated)
}

chunk_index_navigable_count :: #force_inline proc(index: ^Chunk_Index) -> int {
	return chunk_index_state_count(index, .Navigable)
}

chunk_index_loaded_state_count :: #force_inline proc(index: ^Chunk_Index) -> int {
	return chunk_index_state_count(index, .Loaded)
}

// Iterator callback: receives the chunk id and a stable pointer to the
// chunk runtime. Returning false stops iteration. The runtime pointer
// stays valid for the lifetime of the index, so consumers can read
// bounds / entity_count / entity list without copying.
Chunk_Visit_Proc :: proc(id: Chunk_ID, runtime: ^Chunk_Runtime, user_data: rawptr) -> bool

chunk_index_for_each_state :: proc(
	index: ^Chunk_Index,
	state: Chunk_State,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	if !chunk_index_is_valid(index) || visit == nil do return false
	for &rt in index.runtimes {
		if state in rt.states {
			if !visit(rt.id, &rt, user_data) do return false
		}
	}
	return true
}

chunk_index_for_each_active :: proc(
	index: ^Chunk_Index,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	return chunk_index_for_each_state(index, .Active, visit, user_data)
}

chunk_index_for_each_visible :: proc(
	index: ^Chunk_Index,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	return chunk_index_for_each_state(index, .Visible, visit, user_data)
}

chunk_index_for_each_simulated :: proc(
	index: ^Chunk_Index,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	return chunk_index_for_each_state(index, .Simulated, visit, user_data)
}

chunk_index_for_each_replicated :: proc(
	index: ^Chunk_Index,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	return chunk_index_for_each_state(index, .Replicated, visit, user_data)
}

chunk_index_for_each_navigable :: proc(
	index: ^Chunk_Index,
	visit: Chunk_Visit_Proc,
	user_data: rawptr = nil,
) -> bool {
	return chunk_index_for_each_state(index, .Navigable, visit, user_data)
}

// Allocate a snapshot of the chunks currently flagged with `state`.
// Caller owns the returned slice and must `delete` it. The Chunk_ID
// values are dense runtime indices that stay valid for the index's
// lifetime; consumers that need long-lived snapshots should resolve
// them before mutating the index further.
chunk_index_collect_state :: proc(
	index: ^Chunk_Index,
	state: Chunk_State,
	allocator: runtime.Allocator = context.allocator,
) -> []Chunk_ID {
	if !chunk_index_is_valid(index) do return nil
	out := make([dynamic]Chunk_ID, 0, chunk_index_state_count(index, state), allocator)
	for &rt in index.runtimes {
		if state in rt.states do append(&out, rt.id)
	}
	return out[:]
}

chunk_index_collect_active :: #force_inline proc(
	index: ^Chunk_Index,
	allocator: runtime.Allocator = context.allocator,
) -> []Chunk_ID {
	return chunk_index_collect_state(index, .Active, allocator)
}

chunk_index_collect_visible :: #force_inline proc(
	index: ^Chunk_Index,
	allocator: runtime.Allocator = context.allocator,
) -> []Chunk_ID {
	return chunk_index_collect_state(index, .Visible, allocator)
}

// new_chunk == CHUNK_INVALID clears membership. An unregistered new_chunk fails
// without touching the entity's prior membership.
chunk_index_set_entity_chunk :: proc(
	index: ^Chunk_Index,
	entity: Entity,
	new_chunk: Chunk_ID,
) -> bool {
	if !chunk_index_is_valid(index) do return false
	if entity == ENTITY_INVALID do return false

	if new_chunk == CHUNK_INVALID {
		chunk_index_remove_from_prev(index, entity)
		return true
	}

	dense, ok := index.runtime_by_id[new_chunk]
	if !ok do return false
	if !chunk_index_ensure_entity_capacity(index, entity.ix) do return false

	// Validate the new chunk before mutating the old one.
	chunk_index_remove_from_prev(index, entity)

	list := &index.chunk_entities[dense]
	slot := len(list)
	append(list, entity)
	index.runtimes[dense].entity_count += 1
	index.runtimes[dense].content_version = chunk_index_bump_version(index)
	index.entity_chunk[entity.ix] = i32(dense)
	index.entity_slot[entity.ix] = i32(slot)
	index.entity_gen[entity.ix] = u32(entity.gen)
	return true
}

// Systems that mutate a chunk-resident component in place must call one of
// these helpers so per-chunk caches re-read the chunk; membership changes bump
// the version automatically.
chunk_index_touch :: proc(index: ^Chunk_Index, id: Chunk_ID) -> bool {
	rt := chunk_index_get(index, id)
	if rt == nil do return false
	rt.content_version = chunk_index_bump_version(index)
	return true
}

chunk_index_touch_entity :: proc(index: ^Chunk_Index, entity: Entity) -> bool {
	if !chunk_index_is_valid(index) do return false
	if entity.ix < 0 || entity.ix >= len(index.entity_chunk) do return false
	dense := int(index.entity_chunk[entity.ix])
	if dense < 0 || dense >= len(index.runtimes) do return false
	if index.entity_gen[entity.ix] != u32(entity.gen) do return false
	index.runtimes[dense].content_version = chunk_index_bump_version(index)
	return true
}

chunk_index_content_version :: #force_inline proc(
	index: ^Chunk_Index,
	id: Chunk_ID,
) -> u64 {
	rt := chunk_index_get(index, id)
	if rt == nil do return 0
	return rt.content_version
}

// Hands out a value above the global high-water mark, so a version cached for a
// chunk id is never reused by a rebuilt chunk.
@(private = "file")
chunk_index_bump_version :: #force_inline proc(index: ^Chunk_Index) -> u64 {
	index.next_content_version += 1
	return index.next_content_version
}

@(private = "file")
chunk_index_remove_from_prev :: proc(index: ^Chunk_Index, entity: Entity) {
	if entity.ix < 0 || entity.ix >= len(index.entity_chunk) do return
	prev_dense := int(index.entity_chunk[entity.ix])
	if prev_dense < 0 do return
	if prev_dense >= len(index.chunk_entities) {
		index.entity_chunk[entity.ix] = CHUNK_ENTITY_NONE
		index.entity_slot[entity.ix] = CHUNK_ENTITY_NONE
		return
	}

	prev_list := &index.chunk_entities[prev_dense]
	slot := int(index.entity_slot[entity.ix])
	if slot < 0 || slot >= len(prev_list) || prev_list[slot].ix != entity.ix {
		// Defensive fallback for a corrupt/stale slot cache. Membership is per
		// dense index, so compare ix (not generation): a destroyed entity's
		// stale entry must still be removed when its ix is reused.
		slot = -1
		for i in 0 ..< len(prev_list) {
			if prev_list[i].ix == entity.ix {
				slot = i
				break
			}
		}
	}

	if slot >= 0 {
		last := len(prev_list) - 1
		if slot != last {
			moved := prev_list[last]
			prev_list[slot] = moved
			if moved.ix >= 0 && moved.ix < len(index.entity_slot) {
				index.entity_slot[moved.ix] = i32(slot)
			}
		}
		pop(prev_list)
		if index.runtimes[prev_dense].entity_count > 0 {
			index.runtimes[prev_dense].entity_count -= 1
		}
		index.runtimes[prev_dense].content_version = chunk_index_bump_version(index)
	}

	index.entity_chunk[entity.ix] = CHUNK_ENTITY_NONE
	index.entity_slot[entity.ix] = CHUNK_ENTITY_NONE
}

// Idempotent.
chunk_index_clear_entity :: proc(index: ^Chunk_Index, entity: Entity) -> bool {
	if !chunk_index_is_valid(index) do return false
	return chunk_index_set_entity_chunk(index, entity, CHUNK_INVALID)
}

chunk_index_entity_chunk :: #force_inline proc(index: ^Chunk_Index, entity: Entity) -> Chunk_ID {
	if !chunk_index_is_valid(index) do return CHUNK_INVALID
	if entity.ix < 0 || entity.ix >= len(index.entity_chunk) do return CHUNK_INVALID
	dense := int(index.entity_chunk[entity.ix])
	if dense < 0 || dense >= len(index.runtimes) do return CHUNK_INVALID
	if index.entity_gen[entity.ix] != u32(entity.gen) do return CHUNK_INVALID
	return index.runtimes[dense].id
}

chunk_index_chunk_entities :: #force_inline proc(index: ^Chunk_Index, id: Chunk_ID) -> []Entity {
	if !chunk_index_is_valid(index) do return nil
	dense, ok := index.runtime_by_id[id]
	if !ok do return nil
	return index.chunk_entities[dense][:]
}

chunk_index_chunk_entity_count :: #force_inline proc(index: ^Chunk_Index, id: Chunk_ID) -> int {
	if !chunk_index_is_valid(index) do return 0
	dense, ok := index.runtime_by_id[id]
	if !ok do return 0
	return len(index.chunk_entities[dense])
}

// See Chunk_ID in Schema.odin for the bit layout. Coordinates are clamped one
// cell short of CHUNK_XZ_MAX / CHUNK_Y_MAX so the encoder never emits
// CHUNK_INVALID.
chunk_calculate_from_position :: proc(world_pos: mth.Vec3, chunk_size: f32) -> Chunk_ID {
	if chunk_size <= 0 do return CHUNK_INVALID
	cell := 1.0 / chunk_size
	cx := i64(math.floor(world_pos.x * cell))
	cy := i64(math.floor(world_pos.y * cell))
	cz := i64(math.floor(world_pos.z * cell))
	if cx > CHUNK_XZ_MAX - 1 do cx = CHUNK_XZ_MAX - 1
	if cx < CHUNK_XZ_MIN     do cx = CHUNK_XZ_MIN
	if cz > CHUNK_XZ_MAX - 1 do cz = CHUNK_XZ_MAX - 1
	if cz < CHUNK_XZ_MIN     do cz = CHUNK_XZ_MIN
	if cy > CHUNK_Y_MAX - 1  do cy = CHUNK_Y_MAX - 1
	if cy < CHUNK_Y_MIN      do cy = CHUNK_Y_MIN
	xu := u64(cx) & 0x3FFFFF
	zu := u64(cz) & 0x3FFFFF
	yu := u64(cy) & 0xFFFFF
	return Chunk_ID(xu | (zu << 22) | (yu << 44))
}

// Inverse of chunk_calculate_from_position.
chunk_calculate_bounds :: proc(id: Chunk_ID, chunk_size: f32) -> mth.AABB {
	if chunk_size <= 0 do return mth.AABB{}
	xu := u64(id) & 0x3FFFFF
	zu := (u64(id) >> 22) & 0x3FFFFF
	yu := (u64(id) >> 44) & 0xFFFFF
	cx := i64(xu) - (i64(xu & (u64(1) << 21)) << 1)
	cz := i64(zu) - (i64(zu & (u64(1) << 21)) << 1)
	cy := i64(yu) - (i64(yu & (u64(1) << 19)) << 1)
	return mth.AABB {
		min = {f32(cx) * chunk_size, f32(cy) * chunk_size, f32(cz) * chunk_size},
		max = {f32(cx + 1) * chunk_size, f32(cy + 1) * chunk_size, f32(cz + 1) * chunk_size},
	}
}