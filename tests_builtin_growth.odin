// Pins world_reserve_builtin: growing the built-in tables must preserve live
// rows, grow attached view capacity, and keep the view's cached row pointers
// valid after the table's backing store moves.

package BF_ECS

import "core:testing"
import ode "ode_ecs/src"

@(test)
builtin_tables_grow_and_repair_views :: proc(t: ^testing.T) {
	settings := WORLD_DEFAULT_SETTINGS
	settings.entities_capacity = 64
	settings.builtin_capacity = 4
	world := world_create(settings)
	if world == nil {
		testing.fail(t)
		return
	}
	defer world_destroy(world)

	includes := []^ode.Shared_Table {
		cast(^ode.Shared_Table) &world.builtin.transform,
		cast(^ode.Shared_Table) &world.builtin.render_model,
	}
	view := world_view_create(world, .Gameplay, "growth", includes)
	if view == nil {
		testing.fail(t)
		return
	}

	for _ in 0 ..< 4 {
		e := world_create_entity(world)
		if e == ENTITY_INVALID {
			testing.fail(t)
			return
		}
		if _, err := ode.add_component(&world.builtin.transform, e); err != nil {
			testing.fail(t)
			return
		}
		if _, err := ode.add_component(&world.builtin.render_model, e); err != nil {
			testing.fail(t)
			return
		}
	}
	testing.expect_value(t, view_len(view), 4)

	testing.expect(t, world_reserve_builtin(world, 32))
	testing.expect_value(t, world.builtin.transform.cap, 32)
	testing.expect_value(t, world.builtin.render_model.cap, 32)
	testing.expect_value(t, view_cap(view), 32)
	// Existing rows survived the reallocation.
	testing.expect_value(t, len(ode.table__slice(&world.builtin.transform)), 4)

	// Rows beyond the old capacity are accepted and the view sees them.
	for _ in 0 ..< 12 {
		e := world_create_entity(world)
		if e == ENTITY_INVALID {
			testing.fail(t)
			return
		}
		if _, err := ode.add_component(&world.builtin.transform, e); err != nil {
			testing.fail(t)
			return
		}
		if _, err := ode.add_component(&world.builtin.render_model, e); err != nil {
			testing.fail(t)
			return
		}
	}
	testing.expect_value(t, view_len(view), 16)
}

@(test)
builtin_reserve_clamps_to_entity_capacity :: proc(t: ^testing.T) {
	settings := WORLD_DEFAULT_SETTINGS
	settings.entities_capacity = 8
	settings.builtin_capacity = 4
	world := world_create(settings)
	if world == nil {
		testing.fail(t)
		return
	}
	defer world_destroy(world)

	testing.expect(t, world_reserve_builtin(world, 1024))
	testing.expect_value(t, world.builtin.transform.cap, 8)
}
