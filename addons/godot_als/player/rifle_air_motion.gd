extends RefCounted

## Component-space lower spine and sight wrist, with parent-local rotations everywhere else.
## Samples from AB_Als_Rifle during standing, running and strafing jumps at 60 Hz.
const JUMP_CONTACT := 52.0 / 60.0
var wrist_track: int
var weight := 0.0
var _jumps: Array[Animation] = []
var _falls: Array[Animation] = []
var _elapsed := 0.0
var _jump_time := 0.0
var _fall_time := 0.0
var _fall_mix := 0.0
var _run := 0.0
var _velocity := Vector2.ZERO
var _blend := 0.0
var _jumped := false

func _init(library: AnimationLibrary) -> void:
	wrist_track = library.get_animation(&"jump_aim_stand").find_track(^"Skeleton3D:ik_hand_gun", Animation.TYPE_ROTATION_3D)
	for stance in ["carry", "aim"]:
		for gait in ["stand", "run", "back", "left", "right"]:
			_jumps.append(library.get_animation("jump_%s_%s" % [stance, gait]))
		for gait in ["stand", "run"]:
			_falls.append(library.get_animation("fall_%s_%s" % [stance, gait]))

func find_track(path: NodePath) -> int:
	return _jumps[0].find_track(path, Animation.TYPE_ROTATION_3D)

func reset() -> void:
	_elapsed = 0.0
	_blend = 0.0
	weight = 0.0

func advance(delta: float, airborne: bool, taking_off: bool, velocity: Vector2) -> void:
	if airborne:
		if _elapsed == 0.0:
			_jumped = taking_off
			_velocity = velocity
		else:
			_velocity = _velocity.lerp(velocity, 1.0 - exp(-5.0 * delta))
		_run = clampf(inverse_lerp(2.0, 5.0, _velocity.length()), 0.0, 1.0)
		_elapsed += delta
		_jump_time = minf(_elapsed, JUMP_CONTACT)
		_fall_time = maxf(0.0, _elapsed - JUMP_CONTACT * 0.5) if _jumped else _elapsed
		_fall_mix = smoothstep(JUMP_CONTACT, JUMP_CONTACT + 0.20, _elapsed) if _jumped else 1.0
		_blend = move_toward(_blend, 1.0, delta / 0.10)
	elif _blend > 0.0:
		_elapsed = 0.0
		# The impact samples start on floor contact. Catch up gently for a raised landing.
		_jump_time += delta * (2.0 if _jump_time < JUMP_CONTACT else 1.0)
		var recovery := lerpf(lerpf(0.55, 0.25, _run), 0.16, _fall_mix)
		_blend = move_toward(_blend, 0.0, delta / recovery)
	weight = smoothstep(0.0, 1.0, _blend)

func sample(track: int, aimed: bool) -> Quaternion:
	var jump := Quaternion.IDENTITY
	if _fall_mix < 1.0:
		var start := 5 if aimed else 0
		jump = _jumps[start].rotation_track_interpolate(track, _jump_time)
		if _run > 0.0:
			var longitudinal := start + (1 if _velocity.y >= 0.0 else 2)
			var lateral := start + (3 if _velocity.x >= 0.0 else 4)
			var side := absf(_velocity.x) / (absf(_velocity.x) + absf(_velocity.y))
			var moving := _jumps[longitudinal].rotation_track_interpolate(track, _jump_time).slerp(
					_jumps[lateral].rotation_track_interpolate(track, _jump_time), side)
			jump = jump.slerp(moving, _run)
	if _fall_mix == 0.0:
		return jump
	var start := 2 if aimed else 0
	var fall := _falls[start].rotation_track_interpolate(track, _fall_time).slerp(
			_falls[start + 1].rotation_track_interpolate(track, _fall_time), _run)
	return jump.slerp(fall, _fall_mix)
