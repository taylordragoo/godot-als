class_name ALSTwoBoneIK
extends RefCounted

static func reach_squared(upper: float, lower: float, bend: float) -> float:
	return upper * upper + lower * lower + 2.0 * upper * lower * cos(bend)

static func solve(skeleton: Skeleton3D, upper_bone: int, lower_bone: int, tip_bone: int, target: Transform3D,
		bend_direction := Vector3.ZERO, minimum_bend := 0.0) -> void:
	var start := skeleton.get_bone_global_pose(upper_bone)
	var joint := skeleton.get_bone_global_pose(lower_bone)
	var tip := skeleton.get_bone_global_pose(tip_bone)
	var upper := start.origin.distance_to(joint.origin)
	var lower := joint.origin.distance_to(tip.origin)
	var axis := start.origin.direction_to(target.origin)
	if axis.is_zero_approx():
		return
	var max_reach := upper + lower - 0.0001
	if minimum_bend > 0.0:
		max_reach = sqrt(reach_squared(upper, lower, minimum_bend))
	var reach := clampf(start.origin.distance_to(target.origin), absf(upper - lower) + 0.0001, max_reach)
	# Keep the elbow or knee in its animated bend plane.
	var pole := (joint.origin - start.origin).slide(axis) if bend_direction.is_zero_approx() else bend_direction.slide(axis)
	if pole.length_squared() < 0.000001:
		pole = Vector3.BACK.slide(axis)
	var along := (upper * upper - lower * lower + reach * reach) / (2.0 * reach)
	var bend := sqrt(maxf(0.0, upper * upper - along * along))
	var joint_goal := start.origin + axis * along + pole.normalized() * bend
	var tip_goal := start.origin + axis * reach
	start.basis = Basis(Quaternion(start.origin.direction_to(joint.origin), start.origin.direction_to(joint_goal))) * start.basis
	skeleton.set_bone_global_pose(upper_bone, start)
	joint = skeleton.get_bone_global_pose(lower_bone)
	tip = skeleton.get_bone_global_pose(tip_bone)
	joint.basis = Basis(Quaternion(joint.origin.direction_to(tip.origin), joint.origin.direction_to(tip_goal))) * joint.basis
	skeleton.set_bone_global_pose(lower_bone, joint)
	tip = skeleton.get_bone_global_pose(tip_bone)
	tip.basis = target.basis
	skeleton.set_bone_global_pose(tip_bone, tip)
