extends RefCounted

# BS_Als_Look selects the pitch clip and samples its yaw axis from left to right.
const POSES := preload("../character/unarmed_look.tres")
var pitch := 0.0
var yaw := 0.0
var _yaw_velocity := 0.0
var _last_heading := 0.0
var _initialized := false
var _switching_sides := false
var _skeleton: Skeleton3D
var _bones := PackedInt32Array()

func _init(skeleton: Skeleton3D) -> void:
	_skeleton = skeleton
	var forward := POSES.get_animation(&"Forward")
	for i in forward.get_track_count():
		_bones.append(skeleton.find_bone(forward.track_get_path(i).get_subname(0)))

func reset() -> void:
	_initialized = false

func update(delta: float, view_pitch: float, view_yaw: float, heading: float, driven: bool, weight := 1.0) -> void:
	# Godot's positive yaw turns left. The authored yaw axis increases to the right.
	var target := clampf(-angle_difference(heading, view_yaw), -deg_to_rad(175.0), deg_to_rad(175.0))
	if _initialized:
		pitch = lerpf(pitch, view_pitch, 1.0 - pow(0.5, delta / 0.1))
		yaw = clampf(yaw + angle_difference(_last_heading, heading), -PI, PI)
		# Keep looking over the same shoulder when the target crosses behind
		# a moving character. At rest ALS allows a slower change of sides.
		if absf(yaw) >= PI * 0.5 and absf(target) >= deg_to_rad(160.0) and signf(yaw) != signf(target):
			if driven:
				target = signf(yaw) * deg_to_rad(175.0)
			else:
				_switching_sides = true
		elif absf(angle_difference(yaw, target)) <= deg_to_rad(10.0):
			_switching_sides = false
		var error := yaw - target
		var rate := 2.0 * log(2.0) / (0.2 if _switching_sides else 0.1)
		var step := (_yaw_velocity + rate * error) * delta
		var decay := exp(-rate * delta)
		yaw = target + (error + step) * decay
		_yaw_velocity = (_yaw_velocity - rate * step) * decay
	else:
		pitch = view_pitch
		yaw = target
		_yaw_velocity = 0.0
		_switching_sides = false
		_initialized = true
	_last_heading = heading
	var time := clampf(0.5 + yaw / TAU, 0.0, 1.0)
	var forward := POSES.get_animation(&"Forward")
	var tilted := POSES.get_animation(&"Up" if pitch >= 0.0 else &"Down")
	var amount := clampf(absf(pitch) / (PI * 0.5), 0.0, 1.0)
	var previous := Quaternion.IDENTITY
	for i in _bones.size():
		var offset := forward.rotation_track_interpolate(i, time).slerp(tilted.rotation_track_interpolate(i, time), amount)
		if weight < 1.0:
			offset = Quaternion.IDENTITY.slerp(offset, weight)
		var bone := _bones[i]
		# The samples are cumulative mesh-space offsets. The parent has
		# already rotated this child, so apply only the remaining rotation.
		var parent := _skeleton.get_bone_parent(bone)
		var basis := _skeleton.get_bone_global_pose(parent).basis.get_rotation_quaternion()
		var local := basis.inverse() * offset * previous.inverse() * basis
		_skeleton.set_bone_pose_rotation(bone, (local * _skeleton.get_bone_pose_rotation(bone)).normalized())
		previous = offset
