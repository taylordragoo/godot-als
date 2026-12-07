class_name ALSRagdoll
extends Node

enum State { INACTIVE, SIMULATING, GETTING_UP }

const RIG := preload("res://addons/godot_als/player/ragdoll_rig.tscn")
const IMPACT_SPEED := 10.0
const GET_UP_RATE := 1.2
const GET_UP_UNLOCK_TIME := 35.0 / 30.0 # End of the ALS montage's movement-action notify.
const POSE_BLEND_TIME := 0.35
const SETTLE_TIME := 0.30

@onready var motor: CharacterBody3D = get_parent()
@onready var pose: ALSLocomotion = $"../Locomotion"
@onready var model: Node3D = $"../Model"
@onready var skeleton: Skeleton3D = $"../Model/ALS/Skeleton3D"
@onready var capsule: CollisionShape3D = $"../CollisionShape3D"
var simulator: PhysicalBoneSimulator3D
var bodies: Array[PhysicalBone3D] = []
var pelvis: PhysicalBone3D
var state := State.INACTIVE
var clip: StringName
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
	# Adjacent and overlapping bodies in the ALS physics asset share joint space.
	for i in bodies.size():
		var parent := skeleton.get_bone_parent(bodies[i].get_bone_id())
		var grandparent := skeleton.get_bone_parent(parent) if parent >= 0 else -1
		for j in i:
			var other := bodies[j].get_bone_id()
			if other == parent or other == grandparent or skeleton.get_bone_parent(other) == parent:
				bodies[i].add_collision_exception_with(bodies[j])
	_ray.collision_mask = motor.collision_mask
	_ray.exclude = [motor.get_rid()]
	_space.collision_mask = motor.collision_mask
	_space.exclude = [motor.get_rid()]
	_space.shape = capsule.shape

func start(momentum: Vector3) -> void:
	state = State.SIMULATING
	_settled = 0.0
	_time = 0.0
	_support = null
	clip = &""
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
		bone.linear_velocity = momentum
	motor.velocity = Vector3.ZERO

func _stop_simulation() -> void:
	simulator.physical_bones_stop_simulation()
	simulator.active = false
	model.top_level = false
	model.position = Vector3.ZERO
	capsule.disabled = false

func reset() -> void:
	if state == State.SIMULATING:
		_stop_simulation()
	state = State.INACTIVE
	clip = &""
	_support = null
	_settled = 0.0

func _floor_below(point: Vector3) -> Dictionary:
	_ray.from = point + Vector3.UP * 0.05
	_ray.to = point + Vector3.DOWN * 0.52
	return motor.get_world_3d().direct_space_state.intersect_ray(_ray)

func _has_room(origin: Vector3) -> bool:
	_space.transform = Transform3D(motor.global_basis, origin) * capsule.transform
	return motor.get_world_3d().direct_space_state.intersect_shape(_space, 1).is_empty()

func advance(delta: float) -> void:
	if state == State.GETTING_UP:
		_advance_get_up(delta)
		return
	var hips := pelvis.global_transform * pelvis.body_offset.affine_inverse()
	motor.global_position = hips.origin
	var hit := _floor_below(hips.origin)
	if hit.is_empty() or hit.normal.y < cos(motor.floor_max_angle):
		_settled = 0.0
		_support = null
		return
	var support: Node3D = hit.collider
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
		_try_get_up(hips, hit)

func _try_get_up(hips: Transform3D, hit: Dictionary) -> void:
	# In the imported ALS rig pelvis +Z points through the abdomen and +X toward the head.
	var on_back := hips.basis.z.y >= 0.0
	var direction := -hips.basis.x if on_back else hips.basis.x
	if Vector2(direction.x, direction.z).length_squared() < 0.01:
		direction = model.global_basis.z
	var heading := atan2(direction.x, direction.z)
	var floor_origin: Vector3 = hit.position
	# Lift the rounded sole enough to be tangent to the slope.
	var radius := (capsule.shape as CapsuleShape3D).radius
	floor_origin.y += radius * (1.0 / hit.normal.y - 1.0) + 0.009
	if not _has_room(floor_origin):
		return
	var saved: Array[Transform3D] = []
	for bone in bodies:
		saved.append(bone.global_transform * bone.body_offset.affine_inverse())
	_stop_simulation()
	motor.global_position = floor_origin
	pose.reset_pose(heading)
	model.basis = Basis(Quaternion(Vector3.UP, hit.normal)) * Basis(Vector3.UP, heading)
	# Rebuild parent bones before children in the new actor frame. The first rendered
	# get-up pose then has the same world transforms as the last physics pose.
	var inverse := skeleton.global_transform.affine_inverse()
	for i in bodies.size():
		skeleton.set_bone_global_pose(bodies[i].get_bone_id(), inverse * saved[i])
	clip = &"get_up_back" if on_back else &"get_up_front"
	pose.begin_traversal(clip, true)
	pose.sample_traversal(0.0, 0.0, heading, POSE_BLEND_TIME, hit.normal)
	_length = pose.player.get_animation(clip).length
	_anchor = _support.to_local(floor_origin)
	_forward = _support.global_basis.inverse() * Basis(Vector3.UP, heading).z
	_support_velocity = Vector3.ZERO
	_time = 0.0
	state = State.GETTING_UP

func _advance_get_up(delta: float) -> void:
	if not is_instance_valid(_support) or not _support.is_inside_tree():
		start(_support_velocity)
		return
	var target := _support.to_global(_anchor)
	var floor_hit := _floor_below(target)
	if floor_hit.get("collider") != _support or floor_hit.normal.y < cos(motor.floor_max_angle) or not _has_room(target):
		start(_support_velocity)
		return
	_support_velocity = (target - motor.global_position) / delta
	motor.global_position = target
	var direction := _support.global_basis * _forward
	_time += delta * GET_UP_RATE
	# The prone part follows the surface. Unwind the slope as the hips rise.
	var normal: Vector3 = floor_hit.normal.slerp(Vector3.UP, smoothstep(0.35, 1.1, _time))
	pose.sample_traversal(delta, _time, atan2(direction.x, direction.z), POSE_BLEND_TIME, normal)
	if _time >= GET_UP_UNLOCK_TIME:
		pose.end_get_up((_length - _time) / GET_UP_RATE, GET_UP_RATE)
		# Re-establish floor contact before the regular motor handles its next input.
		motor.velocity = Vector3.DOWN * 0.15
		motor.move_and_slide()
		motor.velocity = Vector3.ZERO
		state = State.INACTIVE
