class_name ALSInput
extends RefCounted

## Collision layer ALS movement probes for walkable geometry. The playground
## tags its invisible stair inclines with it.
const SURFACE_LAYER := 3
const SURFACE_LAYER_NAME := "Character Movement Surfaces"


## Names the movement collision layer when the project has not named it.
static func ensure() -> bool:
	var path := "layer_names/3d_physics/layer_%d" % SURFACE_LAYER
	if not ProjectSettings.get_setting(path, "").is_empty():
		return false
	ProjectSettings.set_setting(path, SURFACE_LAYER_NAME)
	return true


static func warn_if_not_jolt() -> void:
	if ProjectSettings.get_setting("physics/3d/physics_engine", "") != "Jolt Physics":
		push_warning("Godot ALS is tuned for Jolt Physics. Set Project Settings > Physics > 3D > Physics Engine to Jolt Physics.")
