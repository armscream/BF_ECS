// BF_ECS module entry point: owns the World, registers the ECS systems, and
// publishes the World service. Systems read the World from MODULE_STATE_VALUE.
package BF_ECS

import "../../Core"
import "core:log"

// === MODULE_IDENTITY (parsed by rbs) ===
IDENTITY :: Core.Lib_Descriptor {
	api_version      = Core.LIB_API_VERSION,
	name             = "BF_ECS",
	version          = Core.Version{0, 0, 1},
	author           = "armscream",
	description      = "Minimal BF_ECS: entity storage, world partition, and DAG-registered ECS systems.",
	component_kind   = .Module,
	type             = .ECS,
	flags            = {.Runtime, .Provides_Service},
	capabilities     = {.ECS},
	dependencies     = {
		{
			name = "BF_DAG",
			min_version = Core.Version{0, 0, 1},
			max_version = Core.Version{9, 9, 9},
			has_max_version = true,
			has_min_version = true,
			optional = false,
		},
	},
	dependency_count = 1,
}
// === END MODULE_IDENTITY ===

MODULE_API := Core.LIB_API {
	descriptor = IDENTITY,
	load       = module_load,
	register   = module_register,
	activate   = module_activate,
	deactivate = module_deactivate,
	unload     = module_unload,
}

when #config(BUILDING_BF_ECS_DLL, false) {
	@(export)
	bifrost_lib_get_api :: proc() -> ^Core.LIB_API {
		return &MODULE_API
	}
}

// Singleton ECS state; systems read the World pointer from here.
MODULE_STATE :: struct {
	world: ^World,
}
MODULE_STATE_VALUE := MODULE_STATE{}

module_world :: proc() -> ^World {
	return MODULE_STATE_VALUE.world
}

module_load :: proc(ctx: ^Core.Lib_Context) -> bool {
	_ = ctx
	context.logger = log.create_console_logger()
	log.info("[BF_ECS] loaded")
	return true
}

module_register :: proc(ctx: ^Core.Lib_Context) -> bool {
	service_registry_raw := Core.lib_context_query(
		ctx,
		Core.CORE_LIB_INTERFACE_SERVICE_REGISTRY,
		Core.SERVICE_REGISTRY_API_VERSION,
	)
	if service_registry_raw == nil {
		log.error("[BF_ECS] service_registry interface unavailable")
		return false
	}
	service_registry := cast(^Core.Service_Registry)service_registry_raw

	scheduler_handle, scheduler_found := Core.service_find(service_registry, "BF_DAG.Scheduler")
	if !scheduler_found {
		log.error("[BF_ECS] BF_DAG scheduler service unavailable")
		return false
	}
	scheduler_raw := Core.service_get(service_registry, scheduler_handle)
	if scheduler_raw == nil {
		log.error("[BF_ECS] BF_DAG scheduler service instance unavailable")
		return false
	}
	scheduler := cast(^Core.Scheduler_Service)scheduler_raw

	worker_count := scheduler.worker_count(scheduler)
	if worker_count < 1 {
		log.error("[BF_ECS] scheduler.worker_count() returned < 1")
		return false
	}
	settings := WORLD_DEFAULT_SETTINGS
	// Streaming a map spawns one entity per imported instance, so per-component
	// tables must cover the whole entity budget; otherwise camera / light
	// creation fails once the map fills the tables.
	if ps := Core.project_settings_from_lib(ctx); ps != nil {
		if ps.ecs_settings.entity_capacity > 0 {
			settings.entities_capacity = ps.ecs_settings.entity_capacity
		}
		builtin := ps.ecs_settings.builtin_component_capacity
		if builtin == 0 do builtin = settings.entities_capacity
		settings.builtin_capacity = int(max(builtin, settings.entities_capacity))
	} else {
		settings.builtin_capacity = int(settings.entities_capacity)
	}
	log.infof(
		"[BF_ECS] world capacities: entities=%d builtin_component_rows=%d",
		settings.entities_capacity, settings.builtin_capacity,
	)
	// One command buffer per scheduler worker.
	settings.gameplay.command_buffers_capacity = worker_count
	MODULE_STATE_VALUE.world = world_create(settings, allocator = context.allocator)
	if MODULE_STATE_VALUE.world == nil {
		log.error("[BF_ECS] failed to allocate World")
		return false
	}
	assert(
		len(MODULE_STATE_VALUE.world.command_buffers) == worker_count,
		"BF_ECS command buffer count must equal scheduler worker count",
	)

	api_raw := Core.lib_context_query(
		ctx,
		Core.CORE_LIB_INTERFACE_COMPONENT_REGISTRATION,
		Core.COMPONENT_REGISTRATION_API_VERSION,
	)
	if api_raw == nil {
		log.error("[BF_ECS] component_registration interface unavailable")
		return false
	}
	api := cast(^Core.Component_Registration_API)api_raw

	if !ecs_register_builtin_systems(api, ctx) {
		log.error("[BF_ECS] Failed to register builtin ECS systems.")
		world_destroy(MODULE_STATE_VALUE.world)
		return false
	}
	// The Core service registry invokes ecs_world_destroy on unload, so normal
	// teardown frees the World through this callback.
	sreg := Core.Service_Registration {
		name     = ECS_WORLD_SERVICE_NAME,
		instance = cast(rawptr)MODULE_STATE_VALUE.world,
		destroy  = ecs_world_destroy,
	}
	if !api.add_service(ctx, sreg) {
		log.error("[ECS] failed to register world service")
		world_destroy(MODULE_STATE_VALUE.world)
		MODULE_STATE_VALUE.world = nil
		return false
	}

	log.infof("[BF_ECS] registered %d systems (tick + partition-stale) and world service.", 2)
	return true
}

module_activate :: proc(ctx: ^Core.Lib_Context) -> bool {
	_ = ctx
	log.infof("[BF_ECS] activated — world=%p", MODULE_STATE_VALUE.world)
	return MODULE_STATE_VALUE.world != nil
}

module_deactivate :: proc(ctx: ^Core.Lib_Context) {
	_ = ctx
}

module_unload :: proc(ctx: ^Core.Lib_Context) {
	_ = ctx
	// The Core service registry's destroy callback (ecs_world_destroy) owns
	// World teardown; nothing else to free here.
	log.info("[BF_ECS] unloaded")
}

// Stable service name; renaming it is an API break.
ECS_WORLD_SERVICE_NAME :: "BF_ECS.World"

// Core service-registry destroy callback for the World. Nils the singleton so
// later system invocations short-circuit instead of dereferencing freed memory.
ecs_world_destroy :: proc(instance: rawptr) {
	if instance == nil do return
	world := cast(^World)instance
	world_destroy(world)
	if MODULE_STATE_VALUE.world == world {
		MODULE_STATE_VALUE.world = nil
	}
}
