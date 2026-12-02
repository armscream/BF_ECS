// Pins the per-chunk content version used by render extraction: membership
// changes bump it, and touch helpers invalidate in-place component writes.

package BF_ECS

import "core:testing"
import mth "../../Core/BF_Math"

@(test)
chunk_content_version_tracks_membership_and_touches :: proc(t: ^testing.T) {
	index: Chunk_Index
	if !chunk_index_init(&index) {
		testing.fail(t)
		return
	}
	defer chunk_index_destroy(&index)

	id_a := chunk_calculate_from_position(mth.Vec3{0, 0, 0}, 64)
	id_b := chunk_calculate_from_position(mth.Vec3{128, 0, 0}, 64)
	if id_a == CHUNK_INVALID || id_b == CHUNK_INVALID || id_a == id_b {
		testing.fail(t)
		return
	}

	rt_a := chunk_index_register(&index, id_a, mth.AABB{})
	rt_b := chunk_index_register(&index, id_b, mth.AABB{})
	if rt_a == nil || rt_b == nil {
		testing.fail(t)
		return
	}
	// A fresh chunk must never match a consumer's zero-initialised cache.
	testing.expect_value(t, rt_a.content_version, u64(1))
	testing.expect_value(t, rt_b.content_version, u64(1))

	entity := Entity{ix = 1}

	// Joining a chunk bumps it.
	testing.expect(t, chunk_index_set_entity_chunk(&index, entity, id_a))
	a_after_join := chunk_index_content_version(&index, id_a)
	testing.expect(t, a_after_join > 1)
	testing.expect_value(t, chunk_index_content_version(&index, id_b), u64(1))

	// Explicit touch from a system that wrote a component value in place.
	testing.expect(t, chunk_index_touch(&index, id_a))
	testing.expect(t, chunk_index_content_version(&index, id_a) == a_after_join + 1)

	// Entity-resolved touch.
	before := chunk_index_content_version(&index, id_a)
	testing.expect(t, chunk_index_touch_entity(&index, entity))
	testing.expect(t, chunk_index_content_version(&index, id_a) == before + 1)
	testing.expect(t, chunk_index_touch_entity(&index, Entity{ix = 99}) == false)

	// Moving between chunks invalidates both sides.
	b_before := chunk_index_content_version(&index, id_b)
	testing.expect(t, chunk_index_set_entity_chunk(&index, entity, id_b))
	testing.expect(t, chunk_index_content_version(&index, id_a) > before + 1)
	testing.expect(t, chunk_index_content_version(&index, id_b) > b_before)

	// Leaving the chunk set entirely also bumps the previous owner.
	a_before_clear := chunk_index_content_version(&index, id_a)
	b_before_clear := chunk_index_content_version(&index, id_b)
	testing.expect(t, chunk_index_clear_entity(&index, entity))
	testing.expect(t, chunk_index_content_version(&index, id_a) == a_before_clear)
	testing.expect(t, chunk_index_content_version(&index, id_b) > b_before_clear)

	// Invalid ids are rejected, not silently accepted.
	testing.expect(t, chunk_index_touch(&index, CHUNK_INVALID) == false)
	testing.expect_value(t, chunk_index_content_version(&index, CHUNK_INVALID), u64(0))
}

// A chunk the streamer unregisters and rebuilds (an editor transform edit)
// must never hand out a content version a consumer already cached, even when
// the rebuilt chunk ends up with the same entity count.
@(test)
chunk_content_version_never_repeats_after_rebuild :: proc(t: ^testing.T) {
	index: Chunk_Index
	if !chunk_index_init(&index) {
		testing.fail(t)
		return
	}
	defer chunk_index_destroy(&index)

	id := chunk_calculate_from_position(mth.Vec3{0, 0, 0}, 64)

	_ = chunk_index_register(&index, id, mth.AABB{})
	for i in 0 ..< 4 {
		_ = chunk_index_set_entity_chunk(&index, Entity{ix = i + 1}, id)
	}
	first := chunk_index_content_version(&index, id)

	if !chunk_index_unregister(&index, id) {
		testing.fail(t)
		return
	}
	_ = chunk_index_register(&index, id, mth.AABB{})
	for i in 0 ..< 4 {
		_ = chunk_index_set_entity_chunk(&index, Entity{ix = i + 1}, id)
	}
	rebuild := chunk_index_content_version(&index, id)

	testing.expect(t, rebuild != first)
}
