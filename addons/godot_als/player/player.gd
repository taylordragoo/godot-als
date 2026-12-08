class_name ALSPlayer
extends ALSCharacter

signal debug_display_changed

const SPRINT_HOLD_TIME := 0.2
const MOVE_ACTIONS := [&"move_forward", &"move_back", &"move_left", &"move_right"]
@export var show_playground_hud := false
@export_range(15.0, 240.0, 1.0, "degrees") var sprint_steer_degrees_per_second := 120.0
@onready var rig: ALSShoulderCamera = $ShoulderCamera
@onready var overlay_menu: ALSOverlayMenu = $OverlayUI/Menu
var controlled := true
var _reset_requested := false
var _ragdoll_toggle_requested := false
var _ragdoll_camera_blend := 0.0
var _gamepad_movement := false
var _pad_hold_time := -1.0
var _pad_roll_tap := false
var _roll_camera_aim := 0.0
var _unarmed_camera_blend := 0.0

func _ready() -> void:
	# Bindings the project is missing are added once, so the player works in a
	# project that never enabled the editor plugin.
	ALSInput.ensure()
	overlay_menu.selected.connect(select_overlay)
	add_to_group(&"als_player")
	super()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func _input(event: InputEvent) -> void:
	if event is InputEventKey or event is InputEventJoypadMotion or event is InputEventJoypadButton:
		for action: StringName in MOVE_ACTIONS:
			if event.is_action_pressed(action):
				_gamepad_movement = event is not InputEventKey
				break

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.shift_pressed and rig.camera.is_current():
		var code: Key = event.physical_keycode if event.physical_keycode else event.keycode
		if code >= KEY_KP_0 and code <= KEY_KP_8:
			code = (KEY_0 + (code - KEY_KP_0)) as Key
		if code >= KEY_0 and code <= KEY_8:
			get_viewport().set_input_as_handled()
			if not event.echo:
				if not debug_view:
					debug_view = DebugView.new()
					debug_view.visible = false
					add_child(debug_view)
				debug_view.toggle(code - KEY_0)
				debug_display_changed.emit()
			return
	if overlay_menu.visible:
		if event.is_action_released(&"overlay_menu"):
			overlay_menu.confirm()
		elif event.is_action_pressed(&"overlay_previous"):
			overlay_menu.step(-1)
		elif event.is_action_pressed(&"overlay_next"):
			overlay_menu.step(1)
		elif event.is_action_pressed(&"release_mouse"):
			overlay_menu.hide()
		return
	if controlled and event.is_action_pressed(&"overlay_menu"):
		_clear_pad_gesture()
		overlay_menu.open(current_overlay())
		return
	if controlled and event.is_action_pressed(&"roll_or_sprint"):
		if _pad_hold_time < 0.0 and ragdoll.state == ALSRagdoll.State.INACTIVE and traversal.action != ALSTraversal.Action.ROLL:
			# A press during a mantle can only request sprint, so releasing it cannot queue a roll.
			_pad_hold_time = SPRINT_HOLD_TIME if traversal.action == ALSTraversal.Action.MANTLE else 0.0
	elif event.is_action_released(&"roll_or_sprint"):
		_pad_roll_tap = controlled and _pad_hold_time >= 0.0 and _pad_hold_time < SPRINT_HOLD_TIME and traversal.action == ALSTraversal.Action.NONE
		_pad_hold_time = -1.0
	elif event.is_action_pressed(&"release_mouse"):
		_clear_pad_gesture()
		# Menu can also resume play when the controller is the only input device.
		controlled = event is InputEventJoypadButton and not controlled
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if controlled else Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		controlled = true
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif controlled and event is InputEventMouseMotion:
		rig.orbit(event.screen_relative * rig.mouse_sensitivity)
	elif controlled and event.is_action_pressed(&"swap_shoulder"):
		rig.shoulder *= -1.0
	elif controlled and event.is_action_pressed(&"toggle_rifle"):
		select_overlay(Overlay.DEFAULT if rifle.equipped else Overlay.RIFLE)
	elif controlled and event.is_action_pressed(&"toggle_rotation_mode"):
		desired_rotation_mode = (RotationMode.VELOCITY_DIRECTION if desired_rotation_mode == RotationMode.VIEW_DIRECTION
				else RotationMode.VIEW_DIRECTION)
	elif controlled and event.is_action_pressed(&"toggle_ragdoll"):
		_ragdoll_toggle_requested = true
	elif event.is_action_pressed(&"respawn"):
		_reset_requested = true

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_clear_pad_gesture()
		if is_instance_valid(overlay_menu):
			overlay_menu.hide()

func _clear_pad_gesture() -> void:
	_pad_hold_time = -1.0
	_pad_roll_tap = false

func respawn() -> void:
	_ragdoll_camera_blend = 0.0
	_ragdoll_toggle_requested = false
	_clear_pad_gesture()
	_roll_camera_aim = 0.0
	_unarmed_camera_blend = 0.0
	overlay_menu.hide()
	rig.pitch = deg_to_rad(-10)
	rig.shoulder = 1.0
	super()

func _reset_spawn_facing() -> void:
	rig.yaw = _spawn_yaw
	rig.centered = desired_rotation_mode == RotationMode.VELOCITY_DIRECTION
	super()
	rig.reset_rig()

func _physics_process(delta: float) -> void:
	if _reset_requested or global_position.y < -8.0:
		respawn()
		_reset_requested = false
	if _ragdoll_toggle_requested:
		_ragdoll_toggle_requested = false
		toggle_ragdoll()
	var stick := Vector2.ZERO
	if controlled:
		stick = Input.get_vector(&"move_left", &"move_right", &"move_forward", &"move_back")
		if stick.is_zero_approx():
			_gamepad_movement = false
		var orbit := Input.get_vector(&"look_left", &"look_right", &"look_up", &"look_down")
		if not overlay_menu.visible:
			rig.orbit(orbit * delta * 1.9)
	if ragdoll.state != ALSRagdoll.State.INACTIVE or traversal.action == ALSTraversal.Action.ROLL:
		_clear_pad_gesture()
	view_heading = wrapf(rig.yaw + PI, -PI, PI)
	view_pitch = rig.pitch
	if _advance_ragdoll(delta):
		_update_camera(delta)
		return
	var direction := Basis(Vector3.UP, rig.yaw) * Vector3(stick.x, 0, stick.y)
	var jump_pressed := controlled and Input.is_action_just_pressed(&"jump")
	var mantle_pressed := jump_pressed
	if _pad_hold_time >= 0.0:
		if Input.is_action_pressed(&"roll_or_sprint"):
			_pad_hold_time += delta
		else:
			_pad_hold_time = -1.0
	var pad_sprint := _pad_hold_time >= SPRINT_HOLD_TIME
	var roll_pressed := controlled and _pad_roll_tap
	var toggle := controlled and Input.is_action_just_pressed(&"toggle_crouch")
	_pad_roll_tap = false
	var walking := Input.is_action_pressed(&"walk_modifier")
	var aiming := _wants_aim()
	if traversal.action == ALSTraversal.Action.NONE and not locomotion.is_standing_up():
		var stand_to_sprint := pad_sprint and not stick.is_zero_approx() and not aiming and not walking
		if locomotion.crouched and (toggle or jump_pressed or stand_to_sprint or not is_on_floor()):
			jump_pressed = false
			if _can_stand():
				_set_crouched(false)
		elif toggle and not jump_pressed and is_on_floor():
			_set_crouched(true)
	var wants_sprint := controlled and (pad_sprint or Input.is_action_pressed(&"sprint_modifier")) and not walking and not aiming and not locomotion.crouched
	var planar := Vector3(velocity.x, 0, velocity.z)
	# The stick selects a camera-relative heading. Shift+W with A/D steers the keyboard sprint by turn rate.
	var keyboard_steering := wants_sprint and not _gamepad_movement and stick.is_normalized() and stick.y < -0.01
	if keyboard_steering:
		if _sprint_course.is_zero_approx():
			_sprint_course = planar.normalized() if planar.length_squared() > 0.01 else Basis(Vector3.UP, rig.yaw) * Vector3.FORWARD
		elif not is_on_floor() and planar.length_squared() > 0.01:
			_sprint_course = planar.normalized()
		var turn := -stick.x * deg_to_rad(sprint_steer_degrees_per_second) * delta
		_sprint_course = _sprint_course.rotated(Vector3.UP, turn).normalized()
		direction = _sprint_course * stick.length()
	else:
		_sprint_course = Vector3.ZERO
	if traversal.action == ALSTraversal.Action.NONE:
		traversal.poll_air_input(delta, controlled and Input.is_action_just_pressed(&"brace"))
		if roll_pressed and is_on_floor() and not locomotion.is_standing_up():
			traversal.start_roll(direction)
		elif controlled and not locomotion.crouched:
			traversal.try_mantle(direction, mantle_pressed)
	_advance_locomotion(delta, direction, walking, wants_sprint, aiming, jump_pressed, keyboard_steering)
	ragdoll.blend_air_release(delta)
	_update_camera(delta)

func _wants_aim() -> bool:
	return controlled and Input.is_action_pressed(&"aim") and not locomotion.is_standing_up() and (
			not carry_overlay.equipped or carry_overlay.can_aim)

func _camera_aim_weight(delta: float) -> float:
	var pose_aim := maxf(rifle.aim_weight, maxf(pistol.aim_weight, carry_overlay.aim_weight))
	var aiming := _wants_aim()
	var unarmed := rig.unarmed and aiming and traversal.action == ALSTraversal.Action.NONE
	_unarmed_camera_blend = move_toward(_unarmed_camera_blend, float(unarmed), delta / (0.25 if unarmed else 0.80))
	pose_aim = maxf(pose_aim, smoothstep(0.0, 1.0, _unarmed_camera_blend))
	# The roll lowers the prop. Keep the camera on held aim until the returning pose catches up.
	if traversal.action == ALSTraversal.Action.ROLL and aiming:
		_roll_camera_aim = move_toward(maxf(_roll_camera_aim, pose_aim), 1.0, delta / 0.2)
	elif pose_aim >= _roll_camera_aim or traversal.action == ALSTraversal.Action.MANTLE:
		_roll_camera_aim = 0.0
	elif not aiming:
		_roll_camera_aim = move_toward(_roll_camera_aim, 0.0, delta)
	return maxf(pose_aim, _roll_camera_aim)

func _update_camera(delta: float) -> void:
	rig.unarmed = current_overlay() == Overlay.DEFAULT
	# The sprint override uses velocity framing too. Rifle aim blends over the selected framing.
	var framing_mode := rotation_mode
	if framing_mode == RotationMode.AIMING or traversal.action != ALSTraversal.Action.NONE or ragdoll.state != ALSRagdoll.State.INACTIVE:
		framing_mode = desired_rotation_mode
	rig.centered = framing_mode == RotationMode.VELOCITY_DIRECTION
	var simulating := ragdoll.state == ALSRagdoll.State.SIMULATING
	# AB_Als_Camera blends into its ragdoll curves over 1 s and out over 0.4 s.
	_ragdoll_camera_blend = move_toward(_ragdoll_camera_blend, float(simulating), delta / (1.0 if simulating else 0.4))
	if _ragdoll_camera_blend > 0.0 or ragdoll.state == ALSRagdoll.State.GETTING_UP or locomotion.is_standing_up():
		_unarmed_camera_blend = 0.0
		_roll_camera_aim = 0.0
		var head := feet.skeleton.to_global(feet.skeleton.get_bone_global_pose(ragdoll.head.get_bone_id()).origin)
		if simulating:
			head = (ragdoll.head.global_transform * ragdoll.head.body_offset.affine_inverse()).origin
		var midpoint := (head - global_position) * 0.5
		var weight := smoothstep(0.0, 1.0, _ragdoll_camera_blend)
		var half_lives := Vector3(0.1, 0.05, 0.1).lerp(Vector3(0.15, 0.05, 0.15), weight)
		rig.update_camera(delta, 0.0, 0.0, midpoint, half_lives, weight)
	elif traversal.action == ALSTraversal.Action.MANTLE or locomotion.is_exiting_mantle():
		# ALS frames the midpoint of the animated root and head through the pull-up.
		var skeleton := feet.skeleton
		var head := skeleton.to_global(skeleton.get_bone_global_pose(skeleton.find_bone(&"head")).origin)
		var midpoint := locomotion.model.global_position.lerp(head, 0.5)
		var offset := midpoint - (global_position + Vector3.UP * 0.82)
		if locomotion.is_exiting_mantle():
			offset *= locomotion.traversal_blend
		rig.update_camera(delta, 1.48, _camera_aim_weight(delta), offset, traversal.mantle_camera_lag())
	else:
		rig.update_camera(delta, 1.48 - 0.43 * locomotion.crouch_weight, _camera_aim_weight(delta))
