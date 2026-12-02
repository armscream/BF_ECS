// BF_ECS systems declare data access and execution stage; BF_DAG decides
// ordering, parallelism, worker assignment, and work stealing. The callback
// receives Core.Scheduler_System_Context; worker_id is the executing worker.
package BF_ECS

import "../../Core"
import ode "ode_ecs/src"
import "core:log"

ecs_system_world :: #force_inline proc(ctx: ^Core.Scheduler_System_Context) -> ^World {
	if ctx == nil || ctx.frame == nil do return nil
	return cast(^World)ctx.frame.world.ptr
}

ecs_system_frame :: #force_inline proc(
	ctx: ^Core.Scheduler_System_Context,
) -> ^Core.Scheduler_Frame {
	if ctx == nil do return nil
	return ctx.frame
}

ecs_system_dt :: #force_inline proc(ctx: ^Core.Scheduler_System_Context) -> f32 {
	if ctx == nil || ctx.frame == nil do return 0
	return ctx.frame.dt
}

ecs_system_frame_index :: #force_inline proc(ctx: ^Core.Scheduler_System_Context) -> u64 {
	if ctx == nil || ctx.frame == nil do return 0
	return ctx.frame.frame_index
}

ecs_system_worker_id :: #force_inline proc(ctx: ^Core.Scheduler_System_Context) -> int {
	if ctx == nil do return -1
	return ctx.worker_id
}

ecs_system_command_buffer :: #force_inline proc(
	ctx: ^Core.Scheduler_System_Context,
) -> ^ode.Command_Buffer {
	if ctx == nil || ctx.frame == nil do return nil
	world := cast(^World)ctx.frame.world.ptr
	if world == nil do return nil
	return world_command_buffer(world, ctx.worker_id)
}

ECS_System_Description :: struct {
	name:       string,
	execute:    ECS_System_Proc,
	read_mask:  Core.Access_Mask,
	write_mask: Core.Access_Mask,
	stage:      Core.System_Stage,
}
ECS_System_Proc :: proc(_: rawptr)

ecs_register_system :: proc(
	api: ^Core.Component_Registration_API,
	ctx: ^Core.Lib_Context,
	description: ECS_System_Description,
) -> bool {
	if api == nil || ctx == nil do return false
	return api.add_system(
		ctx,
		Core.System_Registration {
			name = description.name,
			execute = description.execute,
			info = Core.System_Info {
				read_mask = description.read_mask,
				write_mask = description.write_mask,
				stage = description.stage,
			},
		},
	)
}

access_none :: #force_inline proc() -> Core.Access_Mask {
	return Core.access_mask_empty()
}
ecs_access_mask :: #force_inline proc(component: Component_ID) -> Core.Access_Mask {
	id := u32(component)
	assert(id != 0, "Invalid component ID")

	// Component IDs are 1-based; access-mask bits are 0-based.
	return Core.access_mask_from_bit(id - 1)
}

ecs_access_mask_from_components :: proc(components: []Component_ID) -> Core.Access_Mask {
	mask := Core.access_mask_empty()
	for component in components {
		Core.access_mask_or(&mask, ecs_access_mask(component))
	}
	return mask
}

ecs_system_read_access :: proc(components: []Component_ID) -> Core.Access_Mask {
	return ecs_access_mask_from_components(components)
}

ecs_system_write_access :: proc(components: []Component_ID) -> Core.Access_Mask {
	return ecs_access_mask_from_components(components)
}

ECS_SYSTEM_NAME_TICK :: "ECS.WorldTick"
ecs_system_world_tick :: proc(rawptr_ctx: rawptr) {
	if rawptr_ctx == nil do return

	ctx := cast(^Core.Scheduler_System_Context)rawptr_ctx
	world := ecs_system_world(ctx)
	if world == nil do return

	world.tick += 1
	world.frame_idx = ecs_system_frame_index(ctx)

	when BF_ECS_LOG_TICK {
		log.infof(
			"[BF_ECS] tick=%d frame=%d dt=%.4f worker=%d",
			world.tick,
			world.frame_idx,
			ecs_system_dt(ctx),
			ecs_system_worker_id(ctx),
		)
	}
}

// Replay is not a normal DAG system: buffers are recorded concurrently by
// workers and must replay only after all recording systems complete. Until
// BF_DAG has an explicit barrier node, the engine's frame sync point drives it.
ecs_replay_command_buffers :: proc(world: ^World) {
	if world == nil do return
	for i in 0 ..< len(world.command_buffers) {
		ode.command_buffer__replay(&world.command_buffers[i])
	}
}

ecs_register_builtin_systems :: proc(
	api: ^Core.Component_Registration_API,
	ctx: ^Core.Lib_Context,
) -> bool {
	if api == nil || ctx == nil do return false

	tick := ECS_System_Description {
		name       = ECS_SYSTEM_NAME_TICK,
		execute    = ecs_system_world_tick,
		read_mask  = Core.access_mask_empty(),
		write_mask = Core.access_mask_empty(),
		stage      = .PreUpdate,
	}
	if !ecs_register_system(api, ctx, tick) {
		log.error("[BF_ECS] failed to register ECS.WorldTick")
		return false
	}

	propagate := ECS_System_Description {
		name       = ECS_SYSTEM_NAME_TRANSFORM,
		execute    = ecs_system_transform_propagation,
		read_mask  = Core.access_mask_empty(),
		write_mask = Core.access_mask_empty(),
		stage      = .Update,
	}
	if !ecs_register_system(api, ctx, propagate) {
		log.error("[BF_ECS] failed to register ECS.TransformPropagation")
		return false
	}

	return true
}

BF_ECS_LOG_TICK :: false
