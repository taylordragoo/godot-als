class_name ALSShoulderCamera
extends Node3D

@export var boom_length := 2.80
@export var shoulder_distance := 0.70
@export var centered_boom_length := 3.25
## One-second ALS rotation-mode transition, sampled every 1/12 s in the reference level.
const MODE_BLEND := [0.0, 0.01, 0.055, 0.15, 0.32, 0.485, 0.625, 0.74, 0.835, 0.91, 0.96, 0.99, 1.0]
## Level-view offsets from the standing ALS rifle aim camera, in metres.
@export var aim_boom_length := 1.93
@export var aim_shoulder_distance := 0.70
@export var mouse_sensitivity := 0.0025
@export var lag_half_lives := Vector3(0.055, 0.10, 0.075)
@onready var motor: CharacterBody3D = get_parent()
@onready var _als_motor := motor as ALSCharacter
@onready var camera: Camera3D = $Camera3D
var yaw := 0.0
var pitch := deg_to_rad(-10)
var shoulder := 1.0
var centered := false
var unarmed := false
var _center_weight := 0.0
var _blend_start := 0.0
var _blend_target := 0.0
var _blend_time := 1.0
var _shoulder_sign := 1.0
var _side := 0.0
var _pivot := Vector3.ZERO
var _lagged_height_offset := 0.0
# Unobstructed framing. Keep the previous values so crossing between the
# head-tracked and locomotion cameras is continuous, including while aiming.
var _target := Vector3.ZERO
var _boom_local := Vector3.ZERO
var _head_tracked := false
var _target_correction := Vector3.ZERO
var _boom_correction := Vector3.ZERO
var _handoff_progress := 1.0
var _distance := 0.0
var _trace_fraction := 1.0
var _shape := SphereShape3D.new()
var _expanded_shape := SphereShape3D.new()
var _query := PhysicsShapeQueryParameters3D.new()

func _ready() -> void:
	top_level = true
	_shape.radius = 0.15
	_expanded_shape.radius = _shape.radius + 0.01
	_query.shape = _shape
	_query.exclude = [motor.get_rid()]
	_query.collision_mask = motor.collision_mask & ~ALSPlayer.MOVEMENT_SURFACES
	reset_rig()

func reset_rig() -> void:
	if _als_motor and _als_motor.debug_view:
		_als_motor.debug_view.reset_camera_samples()
	_center_weight = float(centered)
	_blend_target = _center_weight
	_blend_time = 1.0
	_shoulder_sign = shoulder
	_pivot = motor.global_position + Vector3.UP * lerpf(1.57, 1.52, _center_weight)
	_lagged_height_offset = lerpf(0.09, 0.04, _center_weight)
	_side = shoulder * shoulder_distance * (1.0 - _center_weight)
	var boom := lerpf(boom_length, centered_boom_length, _center_weight)
	_target = _pivot
	_boom_local = Vector3(_side, 0.0, boom)
	_head_tracked = false
	_handoff_progress = 1.0
	_distance = Vector2(_side, boom).length()
	_trace_fraction = 1.0
	var aim := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch)
	global_transform = Transform3D(aim, _pivot + aim.x * _side + aim.z * boom)
	reset_physics_interpolation()

func orbit(radians: Vector2) -> void:
	yaw = wrapf(yaw - radians.x, -PI, PI)
	pitch = clampf(pitch - radians.y, deg_to_rad(-63), deg_to_rad(55))

func update_camera(delta: float, pivot_height := 1.48, aim_weight := 0.0,
		pivot_offset := Vector3.ZERO, half_lives := lag_half_lives, ragdoll_weight := -1.0) -> void:
	if float(centered) != _blend_target:
		_blend_start = _center_weight
		_blend_target = float(centered)
		_blend_time = 0.0
	if _blend_time < 1.0:
		_blend_time = minf(1.0, _blend_time + delta)
		var sample := _blend_time * (MODE_BLEND.size() - 1)
		var i := mini(floori(sample), MODE_BLEND.size() - 2)
		var alpha := lerpf(MODE_BLEND[i], MODE_BLEND[i + 1], sample - i)
		_center_weight = lerpf(_blend_start, _blend_target, alpha)
	var level := Basis(Vector3.UP, yaw)
	# The default overlay's aimed camera settles 2 m behind the character,
	# around 1.52 m above the floor on level ground.
	var height_offset := lerpf(lerpf(0.09, 0.04, _center_weight), 0.04 if unarmed else -0.03, aim_weight)
	if ragdoll_weight >= 0.0:
		height_offset = lerpf(0.40, 0.25, ragdoll_weight)
	var desired := motor.global_position + Vector3.UP * (pivot_height + height_offset) + pivot_offset
	var aim := level * Basis(Vector3.RIGHT, pitch)
	_shoulder_sign = lerpf(_shoulder_sign, shoulder, 1.0 - exp(-10.0 * delta))
	var side := _shoulder_sign * lerpf(shoulder_distance * (1.0 - _center_weight), aim_shoulder_distance, aim_weight)
	var boom := lerpf(boom_length, centered_boom_length, _center_weight)
	var local_offset := Vector3(side, 0.0, lerpf(boom, 2.0 if unarmed else aim_boom_length, aim_weight))
	var head_tracked := ragdoll_weight >= 0.0
	if head_tracked:
		local_offset = Vector3(side * (1.0 - ragdoll_weight), lerpf(0.35, 0.50, ragdoll_weight), lerpf(boom, 3.20, ragdoll_weight))

	if head_tracked != _head_tracked:
		_head_tracked = head_tracked
		_target_correction = _target - desired
		_boom_correction = _boom_local - local_offset
		_handoff_progress = 0.0
	_target = desired
	_boom_local = local_offset
	if _handoff_progress < 1.0:
		var remaining := 1.0 - smoothstep(0.0, 1.0, _handoff_progress)
		_target += _target_correction * remaining
		_boom_local += _boom_correction * remaining
		_handoff_progress = minf(1.0, _handoff_progress + delta / (1.0 if head_tracked else 0.4))

	var error := level.inverse() * (_target - _pivot)
	for i in 3:
		error[i] *= 1.0 - pow(0.5, delta / maxf(0.001, half_lives[i]))
	_pivot += level * error
	# Decompose the same vertical lag for the camera pivot readout. Both pieces
	# add back to the exact pivot used by the collision sweep.
	_lagged_height_offset = lerpf(_lagged_height_offset, height_offset, 1.0 - pow(0.5, delta / maxf(0.001, half_lives.y)))
	_side = _boom_local.x
	var offset := aim * _boom_local
	var trace_origin := _target + Vector3.UP * (0.40 * maxf(0.0, ragdoll_weight))
	# Start at the character even if the lagged pivot is already behind a wall.
	var trace_end := _pivot + offset
	var space := motor.get_world_3d().direct_space_state
	var debug := _als_motor.debug_view if _als_motor else null
	_query.transform = Transform3D(Basis.IDENTITY, trace_origin)
	_query.motion = Vector3.ZERO
	var clear_start := space.intersect_shape(_query, 1).is_empty()
	if not clear_start:
		var adjustment := _overlap_adjustment(space, trace_origin)
		var owner_center := _als_motor._collider.global_position if _als_motor else motor.global_position
		if not adjustment.is_zero_approx() and trace_origin.direction_to(owner_center).dot(adjustment.normalized()) >= -0.0001:
			if debug and debug.enabled(ALSCharacter.DebugView.View.CAMERA_TRACES):
				debug.record_camera_adjustment(trace_origin, adjustment)
			trace_origin += adjustment
			_query.transform.origin = trace_origin
			clear_start = space.intersect_shape(_query, 1).is_empty()
	var arm := trace_end - trace_origin
	var fraction := 0.0
	if clear_start:
		_query.motion = arm
		fraction = space.cast_motion(_query)[0]
	var blocked := clear_start and fraction < 1.0
	if debug and debug.visible:
		# UE names camera axes forward, right and up, and expresses offsets in cm.
		# Report the evaluated Godot rig, including aim and ragdoll handoffs.
		if debug.enabled(ALSCharacter.DebugView.View.CAMERA_VALUES):
			debug.camera_curves = {
				"CameraOffsetX": -_boom_local.z * 100.0, "CameraOffsetY": _boom_local.x * 100.0,
				"CameraOffsetZ": _boom_local.y * 100.0, "PivotOffsetZ": height_offset * 100.0,
				"LocationLagX": half_lives.z, "LocationLagY": half_lives.x, "LocationLagZ": half_lives.y,
				# This third-person rig uses the input rotation directly.
				"FirstPersonOverride": 0.0, "RotationLag": 0.0,
			}
		debug.camera_fraction = fraction
		if debug.enabled(ALSCharacter.DebugView.View.CAMERA_SHAPES) or debug.enabled(ALSCharacter.DebugView.View.CAMERA_TRACES):
			var pivot_offset_y := Vector3.UP * height_offset
			debug.record_camera(_target - pivot_offset_y, _pivot - Vector3.UP * _lagged_height_offset, _pivot,
					trace_origin, trace_origin + arm * fraction, blocked, _shape)
	# Recover the obstructed fraction of the boom. Free changes in the distance
	# between the trace origin and the lagged pivot should pass through directly.
	_trace_fraction = minf(fraction, lerpf(_trace_fraction, fraction, 1.0 - pow(0.5, delta / 0.2)))
	_distance = arm.length() * _trace_fraction
	global_transform = Transform3D(aim, trace_origin + arm.normalized() * _distance)

func _overlap_adjustment(space: PhysicsDirectSpaceState3D, origin: Vector3) -> Vector3:
	# get_rest_info returns the deepest contact on the remaining bodies. For a sphere
	# the signed distance to its contact plane gives the translation along the normal.
	var original_exclusions := _query.exclude
	var excluded := original_exclusions.duplicate()
	_query.shape = _expanded_shape
	var adjustment := Vector3.ZERO
	var hit := space.get_rest_info(_query)
	while not hit.is_empty():
		var normal: Vector3 = hit.normal
		var depth := _expanded_shape.radius - (origin - Vector3(hit.point)).dot(normal)
		adjustment += normal * maxf(depth, 0.0)
		excluded.append(hit.rid)
		_query.exclude = excluded
		hit = space.get_rest_info(_query)
	_query.exclude = original_exclusions
	_query.shape = _shape
	return adjustment
