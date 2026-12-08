extends PhysicalBone3D

## PA_Als stores the parent and child joint frames independently. Rebuilding
## the parent frame from the animated entry pose changes the knee and elbow limits.
@export var parent_frame: Transform3D
@export var limit_degrees: Vector3

var joint: RID
var track: int
var entry_rotation: Quaternion
var effective_inertia := Vector3.ZERO
var _driven := false

func connect_bodies(parent: PhysicalBone3D, flail: Animation, local_rotation: Quaternion) -> void:
	var parent_anchor := parent.body_offset.affine_inverse() * parent_frame
	var child_anchor := body_offset.affine_inverse()
	joint = PhysicsServer3D.joint_create()
	PhysicsServer3D.joint_make_generic_6dof(joint, parent.get_rid(), parent_anchor, get_rid(), child_anchor)
	track = flail.find_track(NodePath("ALS/Skeleton3D:" + name), Animation.TYPE_ROTATION_3D)
	entry_rotation = local_rotation
	var parent_state := PhysicsServer3D.body_get_direct_state(parent.get_rid())
	var child_state := PhysicsServer3D.body_get_direct_state(get_rid())
	var frame := parent.global_basis * parent_anchor.basis
	for axis in 3:
		# Chaos uses acceleration drives. Convert to the torque stiffness required by Jolt.
		var direction := frame[axis].normalized()
		effective_inertia[axis] = 1.0 / maxf(direction.dot(parent_state.inverse_inertia_tensor * direction + child_state.inverse_inertia_tensor * direction), 0.00001)
		var limit := deg_to_rad(limit_degrees[axis])
		PhysicsServer3D.generic_6dof_joint_set_flag(joint, axis, PhysicsServer3D.G6DOF_JOINT_FLAG_ENABLE_LINEAR_LIMIT, true)
		PhysicsServer3D.generic_6dof_joint_set_flag(joint, axis, PhysicsServer3D.G6DOF_JOINT_FLAG_ENABLE_ANGULAR_LIMIT, true)
		PhysicsServer3D.generic_6dof_joint_set_param(joint, axis, PhysicsServer3D.G6DOF_JOINT_ANGULAR_LOWER_LIMIT, -limit)
		PhysicsServer3D.generic_6dof_joint_set_param(joint, axis, PhysicsServer3D.G6DOF_JOINT_ANGULAR_UPPER_LIMIT, limit)
		PhysicsServer3D.generic_6dof_joint_set_param(joint, axis, PhysicsServer3D.G6DOF_JOINT_ANGULAR_SPRING_DAMPING, 0.0)

func drive(flail: Animation, time: float, blend: float, stiffness: float) -> void:
	var active := stiffness > 0.0 and track >= 0
	if active:
		var target := entry_rotation.slerp(flail.rotation_track_interpolate(track, time), blend)
		PhysicsServer3D.generic_6dof_joint_set_angular_target_rotation(joint, target)
	for axis in 3:
		if limit_degrees[axis] <= 0:
			continue
		if active:
			PhysicsServer3D.generic_6dof_joint_set_param(joint, axis, PhysicsServer3D.G6DOF_JOINT_ANGULAR_SPRING_STIFFNESS, stiffness * effective_inertia[axis])
		if active != _driven:
			PhysicsServer3D.generic_6dof_joint_set_flag(joint, axis, PhysicsServer3D.G6DOF_JOINT_FLAG_ENABLE_ANGULAR_SPRING, active)
	_driven = active

func disconnect_bodies() -> void:
	if joint.is_valid():
		PhysicsServer3D.free_rid(joint)
		joint = RID()
	_driven = false

func _exit_tree() -> void:
	disconnect_bodies()
