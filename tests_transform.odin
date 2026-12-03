// Pins transform propagation: a dirty parent recomposes its own world, and a
// non-dirty child of a dirty parent still follows it. External writers set
// `Transform.dirty` directly, so the scan path is the source of truth.

package BF_ECS

import "core:testing"
import ode "ode_ecs/src"

@(private)
test_identity_quat :: proc() -> quaternion128 {
	return quaternion(w = 1, x = 0, y = 0, z = 0)
}

@(test)
transform_propagates_parent_and_descendants :: proc(t: ^testing.T) {
	settings := WORLD_DEFAULT_SETTINGS
	settings.entities_capacity = 16
	settings.builtin_capacity = 16
	world := world_create(settings)
	if world == nil {
		testing.fail(t)
		return
	}
	defer world_destroy(world)

	parent := world_create_entity(world)
	child := world_create_entity(world)
	if parent == ENTITY_INVALID || child == ENTITY_INVALID {
		testing.fail(t)
		return
	}

	pt, p_err := ode.add_component(&world.builtin.transform, parent)
	ct, c_err := ode.add_component(&world.builtin.transform, child)
	cp, cp_err := ode.add_component(&world.builtin.parent, child)
	if p_err != nil || c_err != nil || cp_err != nil {
		testing.fail(t)
		return
	}
	cp.entity = parent

	pt.local = Transform_Local {
		position = {10, 0, 0},
		rotation = test_identity_quat(),
		scale    = {1, 1, 1},
	}
	pt.dirty = true

	ct.local = Transform_Local {
		position = {0, 1, 0},
		rotation = test_identity_quat(),
		scale    = {1, 1, 1},
	}
	ct.dirty = true

	transform_propagate(world)
	testing.expectf(t, abs(ct.world[12] - 10) <= 1e-4, "child x=%f", ct.world[12])
	testing.expectf(t, abs(ct.world[13] - 1) <= 1e-4, "child y=%f", ct.world[13])

	// Move only the parent; the child is not dirty but must follow.
	pt.local.position = {20, 0, 0}
	pt.dirty = true
	transform_propagate(world)
	testing.expectf(t, abs(ct.world[12] - 20) <= 1e-4, "child followed x=%f", ct.world[12])
	testing.expectf(t, abs(ct.world[13] - 1) <= 1e-4, "child y=%f", ct.world[13])
	testing.expect(t, !pt.dirty, "parent cleared")
	testing.expect(t, !ct.dirty, "child cleared")
}
