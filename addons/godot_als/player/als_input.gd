class_name ALSInput
extends RefCounted

## Registers the input actions and project settings the ALS player depends on.
##
## The editor plugin calls ensure() when the addon is enabled and saves the
## project, so exported builds keep the bindings. Exported builds never run the
## plugin, so call ALSInput.ensure() once before the player scene loads — from
## an autoload, or from the first scene's _ready(). ensure() is idempotent,
## runs once per session, and never replaces a binding the project already has.

## Collision layer ALS movement probes for walkable geometry. The playground
## tags its invisible stair inclines with it.
const SURFACE_LAYER := 3
const SURFACE_LAYER_NAME := "Character Movement Surfaces"

## [action, deadzone, events]
## Event specs are ["key", device, keycode], ["mouse", device, button],
## ["joy_button", device, button] and ["joy_axis", device, axis, axis_value].
## Controller bindings mirror the ALS defaults: A jump, B roll or sprint,
## X brace, Y overlay menu, D-pad Left rotation mode, D-pad Up rifle.
const ACTIONS: Array[Array] = [
	["move_forward", 0.2, [
		["key", 16, KEY_W],
		["joy_axis", -1, JOY_AXIS_LEFT_Y, -1.0],
	]],
	["move_back", 0.2, [
		["key", 16, KEY_S],
		["joy_axis", -1, JOY_AXIS_LEFT_Y, 1.0],
	]],
	["move_left", 0.2, [
		["key", 16, KEY_A],
		["joy_axis", -1, JOY_AXIS_LEFT_X, -1.0],
	]],
	["move_right", 0.2, [
		["key", 16, KEY_D],
		["joy_axis", -1, JOY_AXIS_LEFT_X, 1.0],
	]],
	["walk_modifier", 0.2, [
		["key", 16, KEY_CTRL],
		["joy_button", -1, JOY_BUTTON_RIGHT_SHOULDER],
	]],
	["sprint_modifier", 0.2, [
		["key", 16, KEY_SHIFT],
	]],
	["jump", 0.2, [
		["key", 16, KEY_SPACE],
		["joy_button", -1, JOY_BUTTON_A],
	]],
	["swap_shoulder", 0.2, [
		["key", 16, KEY_Q],
		["joy_button", -1, JOY_BUTTON_RIGHT_STICK],
	]],
	["respawn", 0.2, [
		["key", 16, KEY_R],
		["joy_button", -1, JOY_BUTTON_BACK],
	]],
	["release_mouse", 0.2, [
		["key", 16, KEY_ESCAPE],
		["joy_button", -1, JOY_BUTTON_START],
	]],
	["look_left", 0.2, [
		["key", 16, KEY_LEFT],
		["joy_axis", -1, JOY_AXIS_RIGHT_X, -1.0],
	]],
	["look_right", 0.2, [
		["key", 16, KEY_RIGHT],
		["joy_axis", -1, JOY_AXIS_RIGHT_X, 1.0],
	]],
	["look_up", 0.2, [
		["key", 16, KEY_UP],
		["joy_axis", -1, JOY_AXIS_RIGHT_Y, -1.0],
	]],
	["look_down", 0.2, [
		["key", 16, KEY_DOWN],
		["joy_axis", -1, JOY_AXIS_RIGHT_Y, 1.0],
	]],
	["toggle_rotation_mode", 0.2, [
		["key", 16, KEY_1],
		["joy_button", -1, JOY_BUTTON_DPAD_LEFT],
	]],
	["brace", 0.2, [
		["key", 16, KEY_F],
		["joy_button", 0, JOY_BUTTON_X],
	]],
	["toggle_crouch", 0.2, [
		["key", 16, KEY_C],
		["joy_button", -1, JOY_BUTTON_LEFT_STICK],
	]],
	["roll_or_sprint", 0.2, [
		["joy_button", -1, JOY_BUTTON_B],
	]],
	["overlay_menu", 0.2, [
		["key", 16, KEY_TAB],
		["joy_button", -1, JOY_BUTTON_Y],
	]],
	["overlay_previous", 0.2, [
		["mouse", 32, MOUSE_BUTTON_WHEEL_UP],
		["key", 16, KEY_UP],
		["joy_button", -1, JOY_BUTTON_DPAD_UP],
	]],
	["overlay_next", 0.2, [
		["mouse", 32, MOUSE_BUTTON_WHEEL_DOWN],
		["key", 16, KEY_DOWN],
		["joy_button", -1, JOY_BUTTON_DPAD_DOWN],
	]],
	["toggle_rifle", 0.2, [
		["key", 16, KEY_2],
		["joy_button", 0, JOY_BUTTON_DPAD_UP],
	]],
	["aim", 0.2, [
		["mouse", 32, MOUSE_BUTTON_RIGHT],
		["joy_axis", 0, JOY_AXIS_TRIGGER_LEFT, 1.0],
	]],
]

static var _registered := false


## Adds every ALS action and project setting that is missing. Returns true when
## anything changed, so callers can decide whether the project needs saving.
static func ensure() -> bool:
	if _registered:
		return false
	_registered = true
	var changed := _ensure_actions()
	changed = _ensure_settings() or changed
	return changed


## Reports the engine setting the ALS tuning assumes. Never changes the project.
static func warn_if_not_jolt() -> void:
	if ProjectSettings.get_setting("physics/3d/physics_engine", "") != "Jolt Physics":
		push_warning("Godot ALS is tuned for Jolt Physics. Set Project Settings > Physics > 3D > Physics Engine to Jolt Physics.")


static func _ensure_actions() -> bool:
	var changed := false
	for entry: Array in ACTIONS:
		var action := StringName(entry[0])
		var known: Array = InputMap.action_get_events(action) if InputMap.has_action(action) else []
		if not InputMap.has_action(action):
			InputMap.add_action(action, float(entry[1]))
			changed = true
		for spec: Array in entry[2]:
			var event := _build_event(spec)
			if _is_bound(known, event):
				continue
			InputMap.action_add_event(action, event)
			known.append(event)
			changed = true
	return changed


static func _ensure_settings() -> bool:
	var path := "layer_names/3d_physics/layer_%d" % SURFACE_LAYER
	if not ProjectSettings.get_setting(path, "").is_empty():
		return false
	ProjectSettings.set_setting(path, SURFACE_LAYER_NAME)
	return true


static func _build_event(spec: Array) -> InputEvent:
	match String(spec[0]):
		"key":
			var event := InputEventKey.new()
			event.device = int(spec[1])
			event.physical_keycode = int(spec[2])
			return event
		"mouse":
			var event := InputEventMouseButton.new()
			event.device = int(spec[1])
			event.button_index = int(spec[2])
			return event
		"joy_button":
			var event := InputEventJoypadButton.new()
			event.device = int(spec[1])
			event.button_index = int(spec[2])
			return event
		"joy_axis":
			var event := InputEventJoypadMotion.new()
			event.device = int(spec[1])
			event.axis = int(spec[2])
			event.axis_value = float(spec[3])
			return event
	push_error("Godot ALS: unknown input event spec %s" % str(spec))
	return InputEventKey.new()


## Bindings are compared by what they trigger, not by device id, so an existing
## binding for the same key or button is left alone.
static func _is_bound(events: Array, event: InputEvent) -> bool:
	var wanted := _signature(event)
	for existing: InputEvent in events:
		if _signature(existing) == wanted:
			return true
	return false


static func _signature(event: InputEvent) -> String:
	if event is InputEventKey:
		return "key:%d" % event.physical_keycode
	if event is InputEventMouseButton:
		return "mouse:%d" % event.button_index
	if event is InputEventJoypadButton:
		return "joy_button:%d" % event.button_index
	if event is InputEventJoypadMotion:
		return "joy_axis:%d:%.2f" % [event.axis, event.axis_value]
	return ""