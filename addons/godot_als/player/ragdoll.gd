class_name ALSRagdoll
extends Node

enum State { INACTIVE, SIMULATING, GETTING_UP }
enum Recovery { WHEN_SETTLED, MANUAL, REQUESTED }

const DrivenBone := preload("ragdoll_joint.gd")
const RIG := preload("res://addons/godot_als/player/ragdoll_rig.tscn")
const IMPACT_SPEED := 10.0
const GET_UP_RATE := 1.2
const GET_UP_UNLOCK_TIME := 35.0 / 30.0 # End of the ALS montage's movement-action notify.
const POSE_BLEND_TIME := 0.4 # AB_Als_Ragdolling blends its final snapshot back to the default pose.
const SETTLE_TIME := 0.30

@onready var motor: CharacterBody3D = get_parent()
@onready var pose: ALSLocomotion = $"../Locomotion"
@onready var model: Node3D = $"../Model"
@onready var skeleton: Skeleton3D = $"../Model/ALS/Skeleton3D"
@onready var capsule: CollisionShape3D = $"../CollisionShape3D"
var simulator: PhysicalBoneSimulator3D
var bodies: Array[PhysicalBone3D] = []
var pelvis: PhysicalBone3D
var head: PhysicalBone3D
var _joints: Array[DrivenBone] = []
var _flail: Animation
var _flail_time := 0.0
var _drive_blend := 0.0
var _entry_speed_limit := 0.0
var _limit_ticks := 0
var _previous_pose: Array[Transform3D] = []
var _pose_delta := 0.0
var _ground_sweep := PhysicsShapeQueryParameters3D.new()
var state := State.INACTIVE
var clip: StringName
var _recovery := Recovery.WHEN_SETTLED
var _air_blend_time := POSE_BLEND_TIME
var _get_up_pose: Array[Transform3D] = []
var _settled := 0.0
var _time := 0.0
var _length := 0.0
var _support: Node3D
var _anchor := Vector3.ZERO
var _forward := Vector3.BACK
var _support_velocity := Vector3.ZERO
var _previous_points := PackedVector3Array()
var _ray := PhysicsRayQueryParameters3D.new()
var _space := PhysicsShapeQueryParameters3D.new()

func _ready() -> void:
	simulator = RIG.instantiate()
	skeleton.add_child(simulator)
	for node: PhysicalBone3D in simulator.get_children():
		node.collision_mask |= motor.collision_mask
		bodies.append(node)
	pelvis = simulator.get_node("pelvis")
	_previous_points.resize(bodies.size())
	head = simulator.get_node("head")
	_previous_pose.resize(bodies.size())
	for bone in bodies:
		if bone is DrivenBone:
			_joints.append(bone)
		for other in bone.get_meta(&"collision_exceptions", PackedStringArray()):
			bone.add_collision_exception_with(simulator.get_node(NodePath(other)))
	var sphere := SphereShape3D.new()
	sphere.radius = (capsule.shape as CapsuleShape3D).radius
	_ground_sweep.shape = sphere
	_ground_sweep.exclude = [motor.get_rid()]
	_ground_sweep.collision_mask = motor.collision_mask
	_ray.collision_mask = motor.collision_mask
	_ray.exclude = [motor.get_rid()]
	_space.collision_mask = motor.collision_mask
	_space.exclude = [motor.get_rid()]
	_space.shape = capsule.shape

func request_recovery() -> void:
	if state == State.SIMULATING:
		_recovery = Recovery.REQUESTED

# Remember animated motion relative to the capsule so a moving limb keeps its
# own velocity when the kinematic skeleton hands over to the physics bodies.
func remember_animation(delta: float) -> void:
	var relative := motor.global_transform.affine_inverse() * skeleton.global_transform
	for i in bodies.size():
		var bone := bodies[i]
		_previous_pose[i] = relative * skeleton.get_bone_global_pose(bone.get_bone_id()) * bone.body_offset
	_pose_delta = delta

func start(momentum: Vector3, recovery := Recovery.MANUAL) -> void:
	_air_blend_time = POSE_BLEND_TIME
	_recovery = recovery
	state = State.SIMULATING
	_settled = 0.0
	_time = 0.0
	_support = null
	clip = &""
	_flail = pose.player.get_animation(&"flail")
	_flail_time = 0.0
	_drive_blend = 0.0
	_entry_speed_limit = maxf(2.0, momentum.length())
	_limit_ticks = 8
	model.top_level = true
	capsule.disabled = true
	# Skeleton modifiers can still be holding last frame's animation. Seed every body
	# from the evaluated world-space pose, including foot placement on the impact tick.
	var initial: Array[Transform3D] = []
	for bone in bodies:
		initial.append(skeleton.global_transform * skeleton.get_bone_global_pose(bone.get_bone_id()) * bone.body_offset)
	simulator.active = true
	simulator.physical_bones_start_simulation()
	for i in bodies.size():
		var bone := bodies[i]
		bone.global_transform = initial[i]
		PhysicsServer3D.body_set_state(bone.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, initial[i])
		bone.angular_velocity = Vector3.ZERO
		var linear := momentum
		if _pose_delta > 0.0:
			var previous := motor.global_transform * _previous_pose[i]
			linear += (initial[i].origin - previous.origin) / _pose_delta
			var turn := (initial[i].basis * previous.basis.inverse()).get_rotation_quaternion().normalized()
			if turn.w < 0.0:
				turn = -turn
			if turn.get_angle() > 0.0001:
				bone.angular_velocity = turn.get_axis() * (turn.get_angle() / _pose_delta)
		bone.linear_velocity = linear.limit_length(_entry_speed_limit)
	_pose_delta = 0.0
	for joint in _joints:
		var parent_id := skeleton.get_bone_parent(joint.get_bone_id())
		var parent := simulator.get_node(NodePath(skeleton.get_bone_name(parent_id))) as PhysicalBone3D
		joint.connect_bodies(parent, _flail, skeleton.get_bone_pose_rotation(joint.get_bone_id()))
	motor.velocity = Vector3.ZERO

func _stop_simulation() -> void:
	for joint in _joints:
		joint.disconnect_bodies()
	simulator.physical_bones_stop_simulation()
	simulator.active = false
	model.top_level = false
	model.position = Vector3.ZERO
	capsule.disabled = false

func reset() -> void:
	_air_blend_time = POSE_BLEND_TIME
	_pose_delta = 0.0
	if state == State.SIMULATING:
		_stop_simulation()
	state = State.INACTIVE
	clip = &""
	_support = null
	_settled = 0.0

func _floor_below(point: Vector3, depth := 0.52) -> Dictionary:
	_ray.from = point + Vector3.UP * 0.05
	_ray.to = point + Vector3.DOWN * depth
	return motor.get_world_3d().direct_space_state.intersect_ray(_ray)

func _has_room(origin: Vector3) -> bool:
	_space.transform = Transform3D(motor.global_basis, origin) * capsule.transform
	return motor.get_world_3d().direct_space_state.intersect_shape(_space, 1).is_empty()

func advance(delta: float) -> void:
	if state == State.GETTING_UP:
		_advance_get_up(delta)
		return
	var speed_weight := clampf(pelvis.linear_velocity.length() / 10.0, 0.0, 1.0)
	_flail_time = fmod(_flail_time + delta * speed_weight, _flail.length)
	_drive_blend = minf(1.0, _drive_blend + delta / 0.5)
	for joint in _joints:
		joint.drive(_flail, _flail_time, _drive_blend, speed_weight * 25000.0)
	if _limit_ticks > 0:
		_limit_ticks -= 1
		for bone in bodies:
			if bone.linear_velocity.length_squared() > _entry_speed_limit * _entry_speed_limit:
				bone.linear_velocity = bone.linear_velocity.limit_length(_entry_speed_limit)
	var hips := pelvis.global_transform * pelvis.body_offset.affine_inverse()
	var hit := _trace_ground(hips.origin)
	if _recovery == Recovery.MANUAL:
		return
	if hit.is_empty():
		_settled = 0.0
		_support = null
		if _recovery == Recovery.REQUESTED:
			_try_resume_fall(hips, motor.global_position)
		return
	var support := instance_from_id(hit.collider_id) as Node3D
	if _recovery == Recovery.REQUESTED:
		_support = support
		_try_get_up(hips)
		return
	var still := support == _support and pelvis.angular_velocity.length() < 1.15
	var inverse := support.global_transform.affine_inverse()
	var max_travel_squared := (0.40 * delta) ** 2
	for i in bodies.size():
		var point := inverse * bodies[i].global_position
		still = still and point.distance_squared_to(_previous_points[i]) < max_travel_squared
		_previous_points[i] = point
	_support = support
	_settled = _settled + delta if still else 0.0
	if _settled >= SETTLE_TIME:
		_try_get_up(hips)

# UE centers the capsule on the pelvis in air and sweeps its rounded base
# onto the ground. The Godot character origin is at the feet.
func _trace_ground(hips: Vector3) -> Dictionary:
	var shape := capsule.shape as CapsuleShape3D
	var start_point := hips + Vector3.UP * (2.0 * shape.radius)
	var motion := Vector3.DOWN * (shape.height * 0.5 + shape.radius)
	var space := motor.get_world_3d().direct_space_state
	_ground_sweep.transform = Transform3D(Basis.IDENTITY, start_point)
	_ground_sweep.motion = motion
	var fractions := space.cast_motion(_ground_sweep)
	var center := start_point + motion * fractions[1]
	_ground_sweep.motion = Vector3.ZERO
	_ground_sweep.transform.origin = center + Vector3.DOWN * 0.001
	var hit := space.get_rest_info(_ground_sweep)
	if hit.is_empty():
		motor.global_position = hips - Vector3.UP * (shape.height * 0.5)
	else:
		motor.global_position = center + Vector3.UP * (0.019 - shape.radius)
	return hit

func _try_resume_fall(hips: Transform3D, feet: Vector3) -> void:
	if not _has_room(feet):
		return
	var momentum := pelvis.linear_velocity
	var heading := _recovery_heading(hips)
	_restore_capsule(feet, heading)
	_air_blend_time = 0.0
	# Refresh the motor's floor contact after following the simulated hips.
	motor.velocity = Vector3.ZERO
	motor.move_and_slide()
	motor.velocity = momentum
	state = State.INACTIVE

func _recovery_heading(hips: Transform3D) -> float:
	# In the imported ALS rig pelvis +Z points through the abdomen and +X toward the head.
	var on_back := hips.basis.z.y >= 0.0
	var direction := -hips.basis.x if on_back else hips.basis.x
	if Vector2(direction.x, direction.z).length_squared() < 0.01:
		direction = model.global_basis.z
	return atan2(direction.x, direction.z)

func _try_get_up(hips: Transform3D) -> void:
	var heading := _recovery_heading(hips)
	var floor_origin := motor.global_position
	if not _has_room(floor_origin):
		return
	_restore_capsule(floor_origin, heading, true)
	clip = &"get_up_back" if hips.basis.z.y >= 0.0 else &"get_up_front"
	pose.begin_traversal(clip, true)
	_sample_get_up(0.0, heading)
	_length = pose.player.get_animation(clip).length
	_anchor = _support.to_local(motor.global_position)
	_forward = _support.global_basis.inverse() * Basis(Vector3.UP, heading).z
	_support_velocity = Vector3.ZERO
	_time = 0.0
	state = State.GETTING_UP

func _restore_capsule(floor_origin: Vector3, heading: float, grounded := false) -> void:
	var saved: Array[Transform3D] = []
	for bone in bodies:
		saved.append(bone.global_transform * bone.body_offset.affine_inverse())
	_stop_simulation()
	motor.global_position = floor_origin
	if grounded:
		# The pelvis sweep leaves clearance above the floor. Seat the capsule before
		# rebuilding the snapshot so the mesh stays put as its origin moves.
		motor.velocity = Vector3.ZERO
		motor.move_and_slide()
		motor.apply_floor_snap()
	pose.reset_pose(heading)
	model.basis = Basis(Vector3.UP, heading)
	# Rebuild parent bones before children in the new actor frame. The first rendered
	# get-up pose then has the same world transforms as the last physics pose.
	var inverse := skeleton.global_transform.affine_inverse()
	for i in bodies.size():
		skeleton.set_bone_global_pose(bodies[i].get_bone_id(), inverse * saved[i])
	_get_up_pose.resize(skeleton.get_bone_count())
	for bone in _get_up_pose.size():
		_get_up_pose[bone] = skeleton.get_bone_pose(bone)
	# The snapshot already keeps the mesh in place across the change of parent space.
	motor.reset_physics_interpolation()

func _sample_get_up(delta: float, heading: float) -> void:
	pose.sample_traversal(delta, _time, heading, POSE_BLEND_TIME)
	_blend_snapshot(_time / (GET_UP_RATE * POSE_BLEND_TIME))

func blend_air_release(delta: float) -> void:
	if _air_blend_time < POSE_BLEND_TIME:
		_air_blend_time += delta
		_blend_snapshot(_air_blend_time / POSE_BLEND_TIME)

func _blend_snapshot(weight: float) -> void:
	if weight < 1.0:
		for bone in _get_up_pose.size():
			var animated := skeleton.get_bone_pose(bone)
			skeleton.set_bone_pose(bone, _get_up_pose[bone].interpolate_with(animated, weight))

func _advance_get_up(delta: float) -> void:
	var heading := pose.heading
	if is_instance_valid(_support) and _support.is_inside_tree():
		var target := _support.to_global(_anchor)
		var floor_hit := _floor_below(target)
		if floor_hit.get("collider") == _support and _has_room(target):
			_support_velocity = (target - motor.global_position) / delta
			motor.global_position = target
			var direction := _support.global_basis * _forward
			heading = atan2(direction.x, direction.z)
		else:
			_support = null
	if not is_instance_valid(_support):
		# Walking/falling movement is unlocked when the UE montage starts.
		# If the base disappears, carry its velocity and finish the montage in motion.
		motor.velocity = _support_velocity + motor.get_gravity() * delta
		motor.move_and_slide()
		_support_velocity = motor.velocity
	_time += delta * GET_UP_RATE
	_sample_get_up(delta, heading)
	if _time >= GET_UP_UNLOCK_TIME:
		pose.end_get_up((_length - _time) / GET_UP_RATE, GET_UP_RATE)
		# Re-establish floor contact before the regular motor handles its next input.
		if is_instance_valid(_support):
			motor.velocity = Vector3.ZERO
			motor.move_and_slide()
			motor.apply_floor_snap()
		state = State.INACTIVE
