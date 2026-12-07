extends RefCounted

## Carry the outgoing pose and joint velocities across the ALS fall and touchdown transitions.

var _rig: Skeleton3D
var _previous: Array[Transform3D] = []
var _outgoing: Array[Transform3D] = []
var _translation := PackedVector3Array()
var _rotation := PackedVector3Array()
var _speed := PackedVector2Array()
var _duration := 0.0
var _elapsed := 0.0
var _history_delta := 0.0

func _init(rig: Skeleton3D) -> void:
	_rig = rig
	var count := rig.get_bone_count()
	_previous.resize(count)
	_outgoing.resize(count)
	_translation.resize(count)
	_rotation.resize(count)
	_speed.resize(count)

func reset() -> void:
	_elapsed = _duration
	_history_delta = 0.0

func remember_pose(delta: float) -> void:
	# The live skeleton still holds the previous physics tick, including its foot placement.
	for i in _previous.size():
		_previous[i] = _rig.get_bone_pose(i)
	_history_delta = delta

func capture_outgoing() -> void:
	for i in _outgoing.size():
		_outgoing[i] = _rig.get_bone_pose(i)

func remember_air_pose(delta: float) -> void:
	# The floor solver keeps its own spring across touchdown. Cache the animation before IK.
	var older := _previous
	_previous = _outgoing
	_outgoing = older
	capture_outgoing()
	_history_delta = delta

func begin(duration: float) -> void:
	_duration = duration
	for i in _outgoing.size():
		var target := _rig.get_bone_pose(i)
		var offset := _outgoing[i].origin - target.origin
		var prior_pose := _previous[i] if _history_delta > 0.0 else _outgoing[i]
		var travel := _outgoing[i].origin - prior_pose.origin
		_translation[i] = offset
		var to_pose := target.basis.get_rotation_quaternion().inverse()
		var relative := (_outgoing[i].basis.get_rotation_quaternion() * to_pose).normalized()
		if relative.w < 0.0:
			relative = -relative
		var axis := Vector3(relative.x, relative.y, relative.z).normalized()
		var angle := 2.0 * atan2(Vector3(relative.x, relative.y, relative.z).length(), relative.w)
		_rotation[i] = axis * angle
		var prior := prior_pose.basis.get_rotation_quaternion() * to_pose
		var twist := 2.0 * atan2(Vector3(prior.x, prior.y, prior.z).dot(axis), prior.w)
		_speed[i] = Vector2(travel.dot(offset.normalized()), angle_difference(twist, angle)) / maxf(_history_delta, 0.0001)
	_elapsed = 0.0
	_history_delta = 0.0

func advance(delta: float, weight: float) -> void:
	_elapsed = minf(_elapsed + delta, _duration)
	if _elapsed >= _duration or weight <= 0.0:
		return
	for i in _rotation.size():
		var offset := _translation[i]
		if offset.length_squared() > 0.00000001:
			var distance := _remaining(offset.length(), _speed[i].x) * weight
			_rig.set_bone_pose_position(i, _rig.get_bone_pose_position(i) + offset.normalized() * distance)
		var rotation := _rotation[i]
		if rotation.length_squared() > 0.00000001:
			var angle := _remaining(rotation.length(), _speed[i].y) * weight
			var correction := Quaternion(rotation.normalized(), angle)
			_rig.set_bone_pose_rotation(i, (correction * _rig.get_bone_pose_rotation(i)).normalized())

func _remaining(distance: float, velocity: float) -> float:
	# A quintic Hermite curve reaches zero offset, speed and acceleration together.
	# Only retain velocity toward the new pose, and shorten fast joints' settle time.
	var speed := minf(velocity, 0.0)
	var duration := minf(_duration, -5.0 * distance / speed) if speed < -0.0001 else _duration
	if _elapsed >= duration:
		return 0.0
	var u := _elapsed / duration
	var slope := speed * duration
	var curvature := maxf(0.0, -8.0 * slope - 20.0 * distance)
	var linear := 3.0 * distance + slope
	var quadratic := 6.0 * distance + 3.0 * slope + curvature * 0.5
	return pow(1.0 - u, 3.0) * (distance + u * (linear + u * quadratic))
