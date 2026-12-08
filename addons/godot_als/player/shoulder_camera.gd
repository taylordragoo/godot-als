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
var _distance := 0.0
var _trace_fraction := 1.0
var _shape := SphereShape3D.new()
var _query := PhysicsShapeQueryParameters3D.new()

func _ready() -> void:
	top_level = true
	_shape.radius = 0.16
	_query.shape = _shape
	_query.exclude = [motor.get_rid()]
	_query.collision_mask = motor.collision_mask & ~ALSPlayer.MOVEMENT_SURFACES
	reset_rig()

func reset_rig() -> void:
	_center_weight = float(centered)
	_blend_target = _center_weight
	_blend_time = 1.0
	_shoulder_sign = shoulder
	_pivot = motor.global_position + Vector3.UP * lerpf(1.57, 1.52, _center_weight)
	_side = shoulder * shoulder_distance * (1.0 - _center_weight)
	var boom := lerpf(boom_length, centered_boom_length, _center_weight)
	_distance = Vector2(_side, boom).length()
	_trace_fraction = 1.0
	var aim := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch)
	global_transform = Transform3D(aim, _pivot + aim.x * _side + aim.z * boom)
	reset_physics_interpolation()

func orbit(radians: Vector2) -> void:
	yaw = wrapf(yaw - radians.x, -PI, PI)
	pitch = clampf(pitch - radians.y, deg_to_rad(-63), deg_to_rad(55))

func update_camera(delta: float, pivot_height := 1.48, aim_weight := 0.0,
		pivot_offset := Vector3.ZERO, half_lives := lag_half_lives) -> void:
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
	var desired := motor.global_position + Vector3.UP * (pivot_height + height_offset) + pivot_offset
	var error := level.inverse() * (desired - _pivot)
	for i in 3:
		error[i] *= 1.0 - pow(0.5, delta / maxf(0.001, half_lives[i]))
	_pivot += level * error
	var aim := level * Basis(Vector3.RIGHT, pitch)
	_shoulder_sign = lerpf(_shoulder_sign, shoulder, 1.0 - exp(-10.0 * delta))
	_side = _shoulder_sign * lerpf(shoulder_distance * (1.0 - _center_weight), aim_shoulder_distance, aim_weight)
	var boom := lerpf(boom_length, centered_boom_length, _center_weight)
	var offset := aim.x * _side + aim.z * lerpf(boom, 2.0 if unarmed else aim_boom_length, aim_weight)
	# Start at the character even if the lagged pivot is already behind a wall.
	var arm := _pivot + offset - desired
	_query.transform = Transform3D(Basis.IDENTITY, desired)
	_query.motion = arm
	var ratios := motor.get_world_3d().direct_space_state.cast_motion(_query)
	# Recover the obstructed fraction of the boom. Free changes in the distance
	# between the trace origin and the lagged pivot should pass through directly.
	_trace_fraction = minf(ratios[0], lerpf(_trace_fraction, ratios[0], 1.0 - exp(-7.5 * delta)))
	_distance = maxf(0.0, arm.length() * _trace_fraction - 0.025)
	global_transform = Transform3D(aim, desired + arm.normalized() * _distance)
