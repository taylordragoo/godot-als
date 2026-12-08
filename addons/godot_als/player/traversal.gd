class_name ALSTraversal
extends Node

enum Action { NONE, MANTLE, ROLL }

const MIN_HEIGHT := 0.50
const MAX_GROUND_HEIGHT := 2.25
const MAX_AIR_HEIGHT := 1.50
const MAX_TOP_SLOPE := deg_to_rad(35.0)
const BRACE_WINDOW := 0.35
const ROLL_IMPACT_SPEED := 7.0
const ROLL_RATE := 1.3
const ROLL_TRANSLATION_SCALE := 1.3 # A_Als_Roll's SetRootMotionScale notify.
const ROLL_BLEND_IN := 0.1
const ROLL_BLEND_OUT := 0.3 # AM_Als_Roll montage blend times are in playback seconds.
const AIR_REACH := 0.70
const GROUND_REACH := 0.75
const TOP_INSET := 0.15
const START_OFFSET := 0.55
const MIN_FLOOR_DIST := 0.019
const MAX_FLOOR_DIST := 0.024
const MAX_LEDGE_SPEED := 0.10
const MANTLE_BLEND_IN := 0.20
const HIGH_MANTLE_RATE := 1.2
# SetLocomotionAction and EarlyBlendOut notify times in the ALS montages (clip seconds).
const LOW_ACTION_END := 29.0 / 30.0
const HIGH_ACTION_END := 62.0 / 30.0
const LOW_BLEND_START := 1.0
const HIGH_BLEND_START := 64.0 / 30.0

## Start the ALS roll on hard landings. When disabled, a buffered brace can still trigger it.
@export var roll_on_hard_landing := true

class Hand:
	var upper: int
	var lower: int
	var wrist: int
	var finger: int

	func _init(skeleton: Skeleton3D, side: String) -> void:
		upper = skeleton.find_bone("upperarm_" + side)
		lower = skeleton.find_bone("lowerarm_" + side)
		wrist = skeleton.find_bone("hand_" + side)
		finger = skeleton.find_bone("middle_03_" + side)

@onready var skeleton: Skeleton3D = $"../Model/ALS/Skeleton3D"
@onready var body: ALSCharacter = get_parent()
@onready var pose: ALSLocomotion = $"../Locomotion"
@onready var capsule: CollisionShape3D = $"../CollisionShape3D"
var action := Action.NONE
var mantle_height := 0.0
var band := ""
var _hands: Array[Hand] = []
var _two_handed := false
var _ledge: CollisionObject3D
var _support: CollisionObject3D
var _support_center := Vector3.ZERO
var _anchor := Vector3.ZERO
var _local_forward := Vector3.ZERO
var _start_error := Vector3.ZERO
var _previous_ledge_transform := Transform3D.IDENTITY
var _carry_velocity := Vector3.ZERO
var _warp_end := 0.0
var _heading_error := 0.0
var _heading := 0.0
var _clip: Animation
var _track := -1
var _time := 0.0
var _entry_time := 0.0
var _brace_left := 0.0
var _roll_platform_velocity := Vector3.ZERO
var _catch_interrupted := false
var _probe := PhysicsShapeQueryParameters3D.new()
var _face_shape := CapsuleShape3D.new()
var _top_shape := SphereShape3D.new()
var _start_shape := CapsuleShape3D.new()
var _ray := PhysicsRayQueryParameters3D.new()
var _platform_layers: int
var _leave_mode: CharacterBody3D.PlatformOnLeave

func _ready() -> void:
	_hands = [Hand.new(skeleton, "l"), Hand.new(skeleton, "r")]
	_probe.exclude = [body.get_rid()]
	_probe.collision_mask = body.collision_mask & ~ALSCharacter.MOVEMENT_SURFACES
	_ray.exclude = [body.get_rid()]
	_ray.collision_mask = _probe.collision_mask
	_platform_layers = body.platform_floor_layers
	_leave_mode = body.platform_on_leave

func reset() -> void:
	action = Action.NONE
	_ledge = null
	_brace_left = 0.0
	_catch_interrupted = false
	body.platform_floor_layers = _platform_layers
	body.platform_on_leave = _leave_mode

func poll_air_input(delta: float, brace_pressed: bool) -> void:
	if body.is_on_floor():
		_brace_left = 0.0
		_catch_interrupted = false
	else:
		_brace_left = BRACE_WINDOW if brace_pressed else maxf(_brace_left - delta, 0.0)

func try_mantle(direction: Vector3, jump_pressed: bool) -> bool:
	var in_air := not body.is_on_floor()
	if not jump_pressed and (not in_air or _catch_interrupted):
		return false
	var heading := pose.heading if direction.is_zero_approx() else atan2(direction.x, direction.z)
	var travel := Vector2(body.velocity.x, body.velocity.z)
	if travel.length_squared() >= 0.0001:
		var travel_heading := atan2(travel.x, travel.y)
		heading = travel_heading if direction.is_zero_approx() else travel_heading + clampf(
				angle_difference(travel_heading, heading), -deg_to_rad(50.0), deg_to_rad(50.0))
	var angle := angle_difference(pose.heading, heading)
	if absf(angle) > deg_to_rad(110.0):
		return false
	var reach_basis := Basis(Vector3.UP, pose.heading + clampf(angle, -deg_to_rad(50.0), deg_to_rad(50.0)))
	var reach := AIR_REACH if in_air else GROUND_REACH
	var max_height := MAX_AIR_HEIGHT if in_air else MAX_GROUND_HEIGHT
	var success := _try_ledge(in_air, reach_basis, reach, max_height)
	if body.debug_view and body.debug_view.enabled(ALSCharacter.DebugView.View.MANTLE):
		body.debug_view.keep_mantle_sweeps(success, not in_air)
	return success

func _try_ledge(in_air: bool, reach_basis: Basis, reach: float, max_height: float) -> bool:
	var debug := body.debug_view
	var draw := debug != null and debug.enabled(ALSCharacter.DebugView.View.MANTLE)
	if draw:
		debug.begin_mantle_probe()
	var shape := capsule.shape as CapsuleShape3D
	var feet := capsule.global_position - Vector3.UP * shape.height * 0.5
	var radius := shape.radius - 0.01
	var height_range := max_height - MIN_HEIGHT
	_face_shape.height = height_range
	_face_shape.radius = radius
	var start := feet - reach_basis.z * shape.radius + Vector3.UP * ((MIN_HEIGHT + max_height) * 0.5 - MAX_FLOOR_DIST)
	var motion := reach_basis.z * (shape.radius + reach + 0.01)
	var face := _sweep(_face_shape, start, motion)
	var wall: CollisionObject3D = instance_from_id(face.collider_id) if face else null
	var valid_face: bool = (wall != null and face.normal.y < cos(body.floor_max_angle)
			and wall.get_meta(&"can_character_step_up", true))
	# ALS's transform-driven meshes report zero component velocity. Jolt infers
	# AnimatableBody3D velocity from their travel so that riders follow them.
	if valid_face and not wall is AnimatableBody3D:
		var state := PhysicsServer3D.body_get_direct_state(face.rid)
		valid_face = state != null and state.linear_velocity.length_squared() <= MAX_LEDGE_SPEED * MAX_LEDGE_SPEED
	if draw:
		debug.record(&"wall", debug.View.MANTLE, Transform3D(reach_basis, start), motion,
				face.get("fraction", 1.0), debug.FORWARD_SWEEP, _face_shape, face.point if valid_face else Vector3.INF, debug.CYAN)
	if not valid_face:
		return false
	var forward := Vector3(-face.normal.x, 0.0, -face.normal.z).normalized()
	var top_start: Vector3 = face.point + forward * TOP_INSET
	top_start.y = feet.y + height_range + 2.5 * radius + MIN_FLOOR_DIST
	var end_y := feet.y + MIN_HEIGHT + radius - MAX_FLOOR_DIST
	var descent := Vector3.UP * (end_y - top_start.y)
	_top_shape.radius = radius
	var top := _sweep(_top_shape, top_start, descent)
	if draw:
		debug.record(&"ledge", debug.View.MANTLE, Transform3D(Basis.IDENTITY, top_start), descent,
				top.get("fraction", 1.0), debug.DOWNWARD_SWEEP, _top_shape)
	if top.is_empty():
		return false
	var center: Vector3 = top_start + descent * top.fraction
	var slope_cos := cos(MAX_TOP_SLOPE)
	if top.normal.y < maxf(slope_cos, cos(body.floor_max_angle)) or Vector3(top.point).direction_to(center).y < slope_cos:
		return false
	var target := Vector3(center.x, top.point.y + MIN_FLOOR_DIST, center.z)
	if not _has_room(target):
		return false
	var start_center: Vector3 = face.point - forward * START_OFFSET
	start_center.y = (center.y + end_y) * 0.5
	_start_shape.height = maxf(2.0 * radius, center.y - end_y + 2.0 * radius)
	_start_shape.radius = radius
	if not _clear_capsule(start_center, _start_shape, &"start_room"):
		return false
	if draw:
		debug.probes[&"ledge"].contact = top.point
	var height := target.y - feet.y
	_ledge = wall
	_support = instance_from_id(top.collider_id)
	_support_center = _ledge.to_local(center)
	_previous_ledge_transform = _ledge.global_transform
	_carry_velocity = Vector3.ZERO
	_anchor = _ledge.to_local(target)
	_local_forward = _ledge.global_basis.inverse() * forward
	mantle_height = height
	band = "Low" if height < 0.90 else ("Mid" if height <= 1.25 else "High")
	_two_handed = in_air or height > 1.25
	var clip_name := &"mantle_high" if _two_handed else &"mantle_low"
	# Entry times and warp windows are from MS_Als_Low, High, and High_InAir.
	if _two_handed:
		_entry_time = (0.80 if in_air else 0.60) * (1.0 - clampf(inverse_lerp(1.25, 2.0, height), 0.0, 1.0))
		_warp_end = 0.60
	else:
		_entry_time = 0.50 * (1.0 - clampf(inverse_lerp(0.50, 1.0, height), 0.0, 1.0))
		_warp_end = 0.70
	_begin_clip(clip_name)
	_heading = atan2(forward.x, forward.z)
	_heading_error = angle_difference(_heading, pose.heading)
	var authored_start := target + Basis(Vector3.UP, _heading) * (_root(_time) - _root(_clip.length))
	_start_error = _ledge.global_basis.inverse() * (body.global_position - authored_start)
	action = Action.MANTLE
	_brace_left = 0.0
	body.velocity = Vector3.ZERO
	# The local anchor supplies all platform motion until the capsule acquires the new floor.
	body.platform_floor_layers = 0
	body.platform_on_leave = CharacterBody3D.PLATFORM_ON_LEAVE_DO_NOTHING
	return true

func _sweep(shape: Shape3D, start: Vector3, motion: Vector3) -> Dictionary:
	var space := body.get_world_3d().direct_space_state
	_probe.shape = shape
	_probe.transform = Transform3D(Basis.IDENTITY, start)
	_probe.motion = Vector3.ZERO
	# cast_motion skips initially overlapping shapes. ALS rejects a penetrating start.
	if not space.intersect_shape(_probe, 1).is_empty():
		return {}
	_probe.motion = motion
	var fractions := space.cast_motion(_probe)
	if fractions[0] >= 1.0:
		return {}
	# Sample just inside the first contact to obtain the surface point and normal.
	_probe.transform.origin = start + motion * fractions[1] + motion.normalized() * 0.0005
	_probe.motion = Vector3.ZERO
	var hit := space.get_rest_info(_probe)
	if hit:
		hit.fraction = fractions[0]
	return hit

func _surface_at(point: Vector3, top_y: float, bottom_y: float) -> Dictionary:
	_ray.from = Vector3(point.x, top_y, point.z)
	_ray.to = Vector3(point.x, bottom_y, point.z)
	return body.get_world_3d().direct_space_state.intersect_ray(_ray)

func _has_room(feet: Vector3) -> bool:
	var shape := capsule.shape as CapsuleShape3D
	return _clear_capsule(feet + Vector3.UP * shape.height * 0.5, shape, &"target_room")

func _clear_capsule(center: Vector3, shape: CapsuleShape3D, probe_name: StringName) -> bool:
	_probe.shape = shape
	_probe.transform = Transform3D(Basis.IDENTITY, center)
	_probe.motion = Vector3.ZERO
	var clear := body.get_world_3d().direct_space_state.intersect_shape(_probe, 1).is_empty()
	if not clear and action == Action.NONE and body.debug_view and body.debug_view.enabled(ALSCharacter.DebugView.View.MANTLE):
		body.debug_view.record(probe_name, ALSCharacter.DebugView.View.MANTLE, _probe.transform, Vector3.ZERO,
				1.0, Color.ORANGE if probe_name == &"start_room" else Color.RED, shape)
	return clear

func try_landing_roll(impact_speed: float, travel: Vector3, delta: float) -> bool:
	if impact_speed < ROLL_IMPACT_SPEED or pose.has_roll_pose() or (not roll_on_hard_landing and _brace_left <= 0.0):
		return false
	start_roll(travel)
	# The landing sweep already moved the capsule this tick. Start the montage at contact.
	_time = delta * ROLL_RATE
	pose.sample_traversal(delta, _time, pose.heading, ROLL_BLEND_IN)
	return true

func start_roll(travel: Vector3) -> void:
	_brace_left = 0.0
	_roll_platform_velocity = Vector3.ZERO
	_entry_time = 0.0
	_begin_clip(&"roll")
	# Use the requested direction, falling back to the current facing at rest.
	_heading = pose.heading if travel.length_squared() < 0.0001 else atan2(travel.x, travel.z)
	action = Action.ROLL


func _begin_clip(clip_name: StringName) -> void:
	_clip = pose.player.get_animation(clip_name)
	_track = _clip.find_track(ALSLocomotion.ROOT_TRACK, Animation.TYPE_POSITION_3D)
	_time = _entry_time
	pose.begin_traversal(clip_name)

func _root(at_time: float) -> Vector3:
	return _clip.position_track_interpolate(_track, at_time)

func advance_action(delta: float, driven: bool) -> void:
	var previous := _time
	if action == Action.MANTLE:
		_time = minf(_time + delta * _mantle_rate(), _clip.length)
		_advance_mantle(delta, previous, driven)
	else:
		_time = minf(_time + delta * ROLL_RATE, _clip.length)
		_advance_roll(delta, previous, driven)

func _mantle_rate() -> float:
	return HIGH_MANTLE_RATE if _two_handed else 1.0

func mantle_camera_lag() -> Vector3:
	var time := pose.traversal_time
	var age := (time - _entry_time) / _mantle_rate()
	# The ALS camera eases out of its mantle lag over 0.4 playback seconds.
	var release := 2.06 if _two_handed else 0.95
	var weight := smoothstep(0.0, MANTLE_BLEND_IN, age) * (1.0 - smoothstep(release, release + 0.4 * _mantle_rate(), time))
	return Vector3(0.10, 0.05, 0.10).lerp(Vector3(0.15, 0.25, 0.15), weight)

func _advance_mantle(delta: float, previous: float, driven: bool) -> void:
	if not is_instance_valid(_ledge) or not _ledge.is_inside_tree() or _ledge.is_queued_for_deletion():
		_end_mantle(false)
		return
	var local_feet := _previous_ledge_transform.affine_inverse() * body.global_position
	var carry := _ledge.to_global(local_feet) - body.global_position
	if carry.length() > AIR_REACH:
		_end_mantle(false)
		return
	_carry_velocity = carry / delta
	_previous_ledge_transform = _ledge.global_transform
	var target := _ledge.to_global(_anchor)
	var support := _sweep(_top_shape, _ledge.to_global(_support_center) + Vector3.UP * 0.06, Vector3.DOWN * 0.21)
	if not is_instance_valid(_support) or support.get("collider_id") != _support.get_instance_id() or support.normal.y < cos(MAX_TOP_SLOPE) or not _has_room(target):
		_end_mantle(false)
		return
	var forward := _ledge.global_basis * _local_forward
	_heading = atan2(forward.x, forward.z)
	var age := (_time - _entry_time) / _mantle_rate()
	var warp := clampf(inverse_lerp(0.30, _warp_end, _time), 0.0, 1.0) * smoothstep(0.0, MANTLE_BLEND_IN, age)
	var remaining_error := (_ledge.global_basis * _start_error) * (1.0 - warp)
	var desired := target + Basis(Vector3.UP, _heading) * (_root(_time) - _root(_clip.length)) + remaining_error
	if age < MANTLE_BLEND_IN:
		var travel := desired - pose.model.global_position - carry
		var speed := Vector2(travel.x, travel.z).length() / delta
		pose.advance_traversal_entry_stride(delta, speed, 0.0, speed >= body.walk_speed + 0.10, driven)
	# The folded pose can put the animated root inside the face. Keep the standing
	# capsule outside until its rounded base clears the lip, then close the gap.
	var lift := Vector3.UP * (desired.y - body.global_position.y)
	var hit := body.move_and_collide(lift) if lift.length_squared() > 0.0000001 else null
	if hit and hit.get_collider() != _ledge and hit.get_collider() != _support and lift.y > 0.0:
		_end_mantle(false)
		return
	var reach := desired - body.global_position
	reach.y = 0.0
	var planar_carry := Vector3(carry.x, 0.0, carry.z)
	var sweep := planar_carry + (reach - planar_carry).limit_length(3.5 * delta)
	hit = body.move_and_collide(sweep) if sweep.length_squared() > 0.0000001 else null
	if hit and hit.get_collider() != _ledge and hit.get_collider() != _support:
		_end_mantle(false)
		return
	pose.model.global_position = desired
	pose.sample_traversal(delta, _time, _heading + _heading_error * (1.0 - smoothstep(0.0, 0.22, age)), MANTLE_BLEND_IN)
	_fit_hands(target, remaining_error, age)
	var at_target := body.global_position.distance_to(target) < 0.06
	if driven and at_target and previous >= (HIGH_ACTION_END if _two_handed else LOW_ACTION_END):
		_end_mantle(true, true)
	elif is_equal_approx(_time, _clip.length):
		_end_mantle(at_target)

func _fit_hands(target: Vector3, remaining_error: Vector3, age: float) -> void:
	# The low clip plants the left palm. The high clip plants both for the pull-up.
	var contact := smoothstep(0.45, 0.60, _time) if _two_handed else smoothstep(0.18, 0.32, _time)
	var release := smoothstep(1.27, 1.60, _time) if _two_handed else smoothstep(0.76, 0.92, _time)
	var weight := contact * (1.0 - release) * smoothstep(0.04, 0.14, age)
	if weight <= 0.0:
		return
	for i in (2 if _two_handed else 1):
		var hand := _hands[i]
		var wrist := skeleton.global_transform * skeleton.get_bone_global_pose(hand.wrist)
		var finger := skeleton.to_global(skeleton.get_bone_global_pose(hand.finger).origin)
		var grip := finger - remaining_error
		var top := _surface_at(grip, target.y + 0.35, target.y - 0.35)
		if top.get("collider") != _support or top.normal.y < cos(MAX_TOP_SLOPE):
			continue
		var tilt := Basis(Quaternion(Vector3.UP, Vector3(top.normal)))
		# The distal finger joint sits 2 cm above the surface when the palm is flat.
		grip.y = top.position.y + 0.02
		var goal := Transform3D(tilt * wrist.basis, grip - tilt * (finger - wrist.origin))
		var local_goal := skeleton.global_transform.affine_inverse() * wrist.interpolate_with(goal, weight)
		ALSTwoBoneIK.solve(skeleton, hand.upper, hand.lower, hand.wrist, local_goal)

func _end_mantle(completed: bool, moving_exit := false) -> void:
	_ledge = null
	# Refresh CharacterBody's floor information even when the old ledge disappeared.
	body.velocity = Vector3.DOWN * 0.15
	body.move_and_slide()
	body.apply_floor_snap()
	body.platform_floor_layers = _platform_layers
	body.platform_on_leave = _leave_mode
	if not completed and not body.is_on_floor():
		body.velocity += _carry_velocity
	_catch_interrupted = not completed
	if moving_exit and body.is_on_floor():
		action = Action.NONE
		pose.end_moving_mantle(HIGH_BLEND_START if _two_handed else LOW_BLEND_START,
				0.40 if _two_handed else 0.35, _mantle_rate())
	else:
		_finish()

func _advance_roll(delta: float, previous: float, driven: bool) -> void:
	if _time < ROLL_BLEND_IN * ROLL_RATE - 0.00001:
		var travel := body.get_real_velocity() - body.get_platform_velocity()
		var speed := Vector2(travel.x, travel.z).length()
		pose.advance_traversal_entry_stride(delta, speed, smoothstep(body.run_speed, body.sprint_speed, speed),
				speed >= body.walk_speed + 0.10)
	var facing := lerp_angle(pose.heading, _heading, 1.0 - pow(0.5, delta / 0.10))
	var direction := Basis(Vector3.UP, facing) * Vector3.BACK
	# The clip drives planar travel. Gravity keeps running between the lip and the landing.
	var was_grounded := body.is_on_floor()
	var incoming := direction * ((_root(_time).z - _root(previous).z) * ROLL_TRANSLATION_SCALE / delta)
	var half_gravity_step := 0.0
	if was_grounded:
		_roll_platform_velocity = body.get_platform_velocity().slide(Vector3.UP)
		incoming.y = -0.15
	else:
		if body.platform_on_leave != CharacterBody3D.PLATFORM_ON_LEAVE_DO_NOTHING:
			incoming += _roll_platform_velocity
		half_gravity_step = body.get_gravity().y * delta * 0.5
		incoming.y = body.velocity.y + half_gravity_step
	body.velocity = incoming
	body.move_and_slide()
	pose.sample_traversal(delta, _time, facing, ROLL_BLEND_IN)
	if not body.is_on_floor():
		body.velocity.y += half_gravity_step
	elif not was_grounded:
		incoming.y += half_gravity_step
		if body.try_impact_ragdoll(body.get_platform_velocity().y - incoming.y, incoming):
			action = Action.NONE
			return
	if _time < _clip.length - ROLL_BLEND_OUT * ROLL_RATE:
		return
	action = Action.NONE
	if body.is_on_floor():
		var travel := (body.get_real_velocity() - body.get_platform_velocity()).slide(Vector3.UP)
		var blocked := body.is_on_wall() and travel.length() < 0.10
		pose.end_roll(ROLL_BLEND_OUT, ROLL_RATE, driven, blocked)
	else:
		pose.end_traversal(ROLL_BLEND_OUT, ROLL_RATE)

func _finish() -> void:
	action = Action.NONE
	pose.end_traversal()
