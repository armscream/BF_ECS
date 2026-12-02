package BF_ECS

import ode "ode_ecs/src"

// A persistent query object created during world/database setup and reused
// every frame; do not create views inside the frame loop. ODE updates views on
// structural changes automatically.
View :: struct {
    name: string,
    ecs: ode.View,
    database: ^Database,
    initialized: bool,
}

view_init :: proc(view: ^View, database: ^Database, name: string, includes: []^ode.Shared_Table, excludes: []^ode.Shared_Table = nil, any_of: []^ode.Shared_Table = nil, filter: proc(row: ^ode.View_Row, user_data: rawptr)->bool = nil) -> bool {
    assert(view != nil)
    assert(database != nil)
    assert(database.initialized)
    if view.initialized do return false
    if includes == nil || len(includes) == 0 do return false
    err := ode.view__init(&view.ecs, &database.ecs, includes, excludes, any_of, filter)
    if err != nil do return false
    view.name = name
    view.database = database
    view.initialized = true
    return true
}

view_destroy :: proc(view: ^View) {
    if view == nil || !view.initialized do return
    ode.view_terminate(&view.ecs)
    view^ = {}
}

view_is_valid :: proc(view: ^View) -> bool {
    if view == nil || !view.initialized do return false
    return view.ecs.state == ode.Object_State.Normal
}
view_len :: #force_inline proc(view: ^View) -> int {
    if view == nil || !view.initialized do return 0
    return ode.view_len(&view.ecs)
}
view_cap :: #force_inline proc(view: ^View) -> int {
    if view == nil || !view.initialized do return 0
    return ode.view_cap(&view.ecs)
}
view_database_kind :: #force_inline proc(view: ^View) -> Database_Kind {
    if view == nil || !view.initialized || view.database == nil do return .Custom
    return view.database.kind
}

// Returns the view's current dense entity array. Structural changes can
// invalidate row ordering, so do not retain this slice across sync points.
view_entities :: #force_inline proc(view: ^View) -> []Entity {
    if view == nil || !view.initialized do return nil
    return ode.view_entities_slice(&view.ecs)
}

// Typed per-column slice via ODE's pointer cache; prefer view_try_dense when
// the view is known to be aligned with the table.
view_column :: #force_inline proc($T: typeid, view: ^View) -> []^T {
    if view == nil || !view.initialized do return nil
    return ode.view_column_slice(&view.ecs, T)
}

// Returns the table's actual []T storage when the view is aligned with it,
// removing the per-row pointer indirection; nil otherwise.
view_try_dense :: #force_inline proc($T: typeid, view: ^View, table: ^ode.Table(T)) -> []T {
    if view == nil || !view.initialized || table == nil do return nil
    return ode.view__try_dense_slice(&view.ecs, table)
}

view_rebuild :: proc(view: ^View) -> bool {
    if view == nil || !view.initialized do return false
    err:= ode.rebuild(&view.ecs)
    return err == nil
}
view_refilter :: proc(view: ^View) -> bool {
    if view == nil || !view.initialized do return false
    err:= ode.refilter(&view.ecs)
    return err == nil
}
view_rerun_filter :: proc(view: ^View, entity: Entity)  -> bool {
    if view == nil || !view.initialized do return false
    err:= ode.rerun_filter(&view.ecs, entity)
    return err == nil
}

// Suspending stops automatic structural updates; after resume ODE may need to
// rebuild/refill the view depending on what changed while suspended.
view_suspend :: proc(view: ^View) {
    if view == nil || !view.initialized do return
    ode.suspend(&view.ecs)
}
view_resume :: proc(view: ^View) {
    if view == nil || !view.initialized do return
    ode.resume(&view.ecs)
}
