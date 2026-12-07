class_name ALSSampledOverlay
extends BoneAttachment3D

## UE still poses and gait deltas share track order and use the ALS foot-contact phase.
const DIRECTIONS := ["f", "b", "l", "r"]
const STANCES := ["carry", "ready", "aim"]
const SWITCH_TIME := 0.20

# Still samples contain absolute rotations. Motion samples hold deltas from their
# own standing or crouched reference so the same stride can follow the view pitch.
class Samples:
	var clips: Array[Animation] = []
	var times := PackedFloat32Array()
	var weights := PackedFloat32Array()
	var total := 0.0

	func clear() -> void:
		clips.clear()
		times.clear()
		weights.clear()
		total = 0.0

	func add(clip: Animation, time: float, weight: float) -> void:
		clips.append(clip)
		times.append(time)
		weights.append(weight)
		total += weight

	func rotation(track: int, additive: bool) -> Quaternion:
		var sum := Quaternion(0.0, 0.0, 0.0, maxf(0.0, 1.0 - total) if additive else 0.0)
		for i in clips.size():
			var q := clips[i].rotation_track_interpolate(track, times[i])
			sum += q * (weights[i] if sum.dot(q) >= 0.0 else -weights[i])
		return sum.normalized()

	func position(track: int) -> Vector3:
		var sum := Vector3.ZERO
		for i in clips.size():
			sum += clips[i].position_track_interpolate(track, times[i]) * weights[i]
		return sum

@onready var skeleton: Skeleton3D = get_node(external_skeleton)
@onready var prop: Node3D = $Prop
@onready var locomotion: ALSLocomotion = $"../Locomotion"
@onready var _body: CharacterBody3D = get_parent()
@onready var _pelvis := skeleton.find_bone(&"pelvis")

@export_storage var equipped: bool:
	get: return _equipped
	set(value):
		if is_node_ready():
			select_library(_library if value else null)
		else:
			_equipped = value

var _equipped := false
var aim_weight := 0.0
var _library: AnimationLibrary
var _idle_phase := 0.0
var _idle_cycle := false
var _raised := 0.0
var _flight := 0.0
var _flight_time := 0.0
var _was_airborne := false
var _mix := 1.0
var _outgoing: Array[Quaternion] = []
var _still := Samples.new()
var _motion := Samples.new()
var _bones := PackedInt32Array()
var _mount_track := -1
var _spine_tracks := PackedInt32Array()

func _ready() -> void:
	var clip := _library.get_animation(&"carry_stand")
	for spine_name: String in ["spine_01", "spine_02", "spine_03"]:
		_spine_tracks.append(clip.find_track(NodePath("Skeleton3D:" + spine_name), Animation.TYPE_ROTATION_3D))
	_mount_track = clip.find_track(^"Mount", Animation.TYPE_ROTATION_3D)
	for i in clip.get_track_count():
		var path := clip.track_get_path(i)
		_bones.append(skeleton.find_bone(path.get_subname(0)) if path.get_concatenated_names() == &"Skeleton3D" else -1)

func select_library(library: AnimationLibrary) -> void:
	if equipped == (library != null) and (library == null or library == _library):
		return
	_capture_pose()
	_equipped = library != null
	if equipped:
		_library = library
		_idle_cycle = library.has_animation(&"carry_stand_breath")
	_reset_state()
	visible = equipped

func _capture_pose() -> void:
	_outgoing.clear()
	for bone in _bones:
		_outgoing.append(skeleton.get_bone_pose_rotation(bone) if bone >= 0 else Quaternion.IDENTITY)
	_mix = 0.0

func yield_upper_pose() -> void:
	# The incoming overlay has captured the visible bones for its own crossfade.
	_outgoing.clear()

func suspend() -> void:
	_reset_state()
	_outgoing.clear()
	_mix = 1.0
	hide()

func _reset_state() -> void:
	aim_weight = 0.0
	_raised = 0.0
	_flight = 0.0
	_flight_time = 0.0
	_was_airborne = false

func advance_state(delta: float, aiming: bool, relax: bool) -> void:
	if equipped and not visible:
		_capture_pose()
	_mix = move_toward(_mix, 1.0, delta / SWITCH_TIME)
	if equipped:
		visible = true
		_advance_aim(delta, aiming, relax)
	elif _mix >= 1.0:
		hide()

func _advance_aim(delta: float, aiming: bool, relax: bool) -> void:
	aim_weight = move_toward(aim_weight, float(aiming), delta / (0.2 if aiming or relax else 1.0))

func prepare_pose(delta: float, pitch: float, sprint: float) -> void:
	if not equipped:
		return
	var airborne := _library.has_animation(&"carry_air") and not _body.is_on_floor() and locomotion.traversal_blend < 0.01
	if airborne and not _was_airborne:
		_flight_time = 0.0 if locomotion.air_phase == ALSLocomotion.AirPhase.TAKEOFF else 0.45
	if airborne:
		_flight_time += delta
	_was_airborne = airborne
	_flight = move_toward(_flight, float(airborne), delta / 0.12)
	# The secondary-motion idle loop in ALS is 80 source frames at 30 fps.
	_idle_phase = fposmod(_idle_phase + delta * 30.0 / 80.0, 1.0)
	_collect_samples(pitch, sprint)

func apply_pose(yaw: float) -> void:
	if not equipped and (_outgoing.is_empty() or _mix >= 1.0):
		return
	var action := locomotion.traversal_clip
	var action_mix := _action_weight()
	if equipped:
		if prop.visible:
			prop.transform = _sample_transform(_mount_track)
		_layer_body(yaw, action_mix)
	if _mix < 1.0 and not _outgoing.is_empty():
		for i in _bones.size():
			var bone := _bones[i]
			if bone >= 0:
				var rotation := _outgoing[i].slerp(skeleton.get_bone_pose_rotation(bone), smoothstep(0.0, 1.0, _mix))
				skeleton.set_bone_pose_rotation(bone, rotation)
	if not equipped:
		return
	if action_mix > 0.0 and _library.has_animation(action):
		_apply_action(_library.get_animation(action), locomotion.traversal_time, action_mix)

func _action_weight() -> float:
	return locomotion.traversal_blend

func _collect_samples(pitch: float, sprint: float) -> void:
	_still.clear()
	_motion.clear()
	var pitch_time := clampf(inverse_lerp(-PI / 2, PI / 2, pitch), 0.0, 1.0)
	var directions := locomotion.stride_directions
	var aim := _aim_pose_weight()
	var ready := smoothstep(0.0, 1.0, _raised) * (1.0 - aim)
	var stances := Vector3(1.0 - aim - ready, ready, aim)
	var crouch := locomotion.crouch_weight
	for s in 3:
		var state: String = STANCES[s]
		var weight := stances[s]
		if weight <= 0.00001:
			continue
		for low in [false, true]:
			var w := weight * (crouch if low else 1.0 - crouch)
			if w <= 0.00001:
				continue
			# Single-key poses are pitch independent. Binoculars also have a
			# look-up/down range in carry, when the head can move above the prop.
			_still.add(_library.get_animation(state + ("_low" if low else "_stand")), pitch_time, w)
			w *= (1.0 - _flight) * (1.0 - sprint)
			if _idle_cycle:
				var idle_weight := w * (1.0 - clampf(directions.dot(Vector4.ONE), 0.0, 1.0))
				if idle_weight > 0.00001:
					var breath := state + ("_low_breath" if low else "_stand_breath")
					_motion.add(_library.get_animation(breath), _idle_phase, idle_weight)
			for i in 4:
				if directions[i] * w <= 0.00001:
					continue
				var leg := w * directions[i]
				var suffix: String = "_" + DIRECTIONS[i]
				if low:
					_motion.add(_library.get_animation(state + "_crouch" + suffix), locomotion.phase, leg)
				else:
					_add_gait(state + "_walk" + suffix, leg * (1.0 - locomotion.running_blend))
					_add_gait(state + "_run" + suffix, leg * locomotion.running_blend)
		if _flight > 0.0:
			var flight_pose := "aim_air" if s == 2 else "carry_air"
			_motion.add(_library.get_animation(flight_pose), minf(_flight_time, 0.8), weight * _flight)
	_add_gait("carry_sprint_f", sprint * (1.0 - _flight))

func _aim_pose_weight() -> float:
	return smoothstep(0.0, 1.0, aim_weight)

func _add_gait(clip: String, weight: float) -> void:
	if weight > 0.00001:
		_motion.add(_library.get_animation(clip), locomotion.phase, weight)

func _layer_body(yaw: float, action_mix: float) -> void:
	var weight := 1.0 - action_mix
	if weight <= 0.0:
		return
	for i in _bones.size():
		var bone := _bones[i]
		if bone < 0:
			continue
		var rotation := _bone_rotation(i, bone, yaw)
		skeleton.set_bone_pose_rotation(bone, skeleton.get_bone_pose_rotation(bone).slerp(rotation.normalized(), weight))

func _bone_rotation(i: int, bone: int, yaw: float) -> Quaternion:
	var rotation := _still.rotation(i, false)
	if i < _mount_track:
		rotation *= _motion.rotation(i, true)
	if i in _spine_tracks:
		var parent := skeleton.get_bone_parent(bone)
		var parent_rotation := skeleton.get_bone_global_pose(parent).basis.get_rotation_quaternion()
		# The first spine track is mesh-relative. The others are parent-local.
		if parent != _pelvis:
			rotation = parent_rotation * rotation
		rotation = parent_rotation.inverse() * Quaternion(Vector3.UP, yaw * aim_weight / 3.0) * rotation
	return rotation

func _sample_transform(track: int) -> Transform3D:
	var rot := _still.rotation(track, false) * _motion.rotation(track, true)
	return Transform3D(Basis(rot.normalized()), _still.position(track + 1) + _motion.position(track + 1))

func _apply_action(clip: Animation, time: float, weight: float) -> void:
	for track in clip.get_track_count():
		var path := clip.track_get_path(track)
		if path == ^"Mount":
			if clip.track_get_type(track) == Animation.TYPE_POSITION_3D:
				prop.position = prop.position.lerp(clip.position_track_interpolate(track, time), weight)
			else:
				prop.quaternion = prop.quaternion.slerp(clip.rotation_track_interpolate(track, time), weight)
		else:
			var bone := skeleton.find_bone(path.get_subname(0))
			var rotation := clip.rotation_track_interpolate(track, time)
			skeleton.set_bone_pose_rotation(bone, skeleton.get_bone_pose_rotation(bone).slerp(rotation, weight))
