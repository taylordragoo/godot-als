class_name ALSRifleOverlay
extends ALSSampledOverlay

## Right-hand attachment and upper-body poses sampled from AB_Als_Rifle.
const LIBRARY := preload("res://addons/godot_als/character/overlays/Rifle.res")
const AirMotion := preload("res://addons/godot_als/player/rifle_air_motion.gd")
# Local contributions measured with the view 45 degrees off a diagonal stride.
const JOG_LOOK := {&"spine_01": 3.7 / 45.0, &"spine_02": 2.5 / 45.0, &"spine_03": 2.6 / 45.0,
		&"neck_01": 9.4 / 45.0, &"head": 17.0 / 45.0}
const HIGH_MANTLE_CARRY_TIME := 2.30 # The trailing foot plants in mantle_high.
const READY_HOLD := 3.0
const STANCE_HOLD := 1.0 # Boundary between the two authored foot transitions.
enum State { RELAXED, READY, AIMING }

@onready var _hand := skeleton.find_bone(&"hand_l")
@onready var _lower := skeleton.get_bone_parent(_hand)
@onready var _upper := skeleton.get_bone_parent(_lower)
@onready var _right := skeleton.find_bone(&"hand_r")
@onready var _right_lower := skeleton.get_bone_parent(_right)
@onready var _spine := skeleton.find_bone(&"spine_01")
@onready var _middle := skeleton.find_bone(&"spine_02")
@onready var _chest := skeleton.find_bone(&"spine_03")
@onready var _traversal: ALSTraversal = $"../Traversal"
var state := State.RELAXED
var stance_time := 0.0
var _ready_time := 0.0
var _aim_from := 0.0
var _aim_time := 1.0
var _blend := LIBRARY.get_animation(&"aim_blend")
var _aim := LIBRARY.get_animation(&"aim_stand")
var _air := AirMotion.new(LIBRARY)
var _air_tracks := PackedInt32Array()
var _level_aim: Array[Quaternion] = []
var _jog_look := PackedFloat32Array()
var _look_turn := 0.0
var _pitch := 0.0
var _sprint := 0.0
var _sight_track := -1
var _grip_track := -1
var _aim_axis := Vector3.BACK
var _carry_grip := Transform3D.IDENTITY

func _init() -> void:
	_library = LIBRARY

func _validate_property(property: Dictionary) -> void:
	if property.name == &"equipped":
		property.usage |= PROPERTY_USAGE_EDITOR

func select_library(library: AnimationLibrary) -> void:
	var putting_away := equipped and library == null and prop.is_visible_in_tree()
	super(library)
	if putting_away:
		show() # Keep the prop on the hand through the fade to unarmed.

func _ready() -> void:
	super()
	var carry := _library.get_animation(&"carry_stand")
	_grip_track = carry.find_track(^"Grip", Animation.TYPE_ROTATION_3D)
	_sight_track = carry.find_track(^"Sight", Animation.TYPE_ROTATION_3D)
	_carry_grip = Transform3D(Basis(carry.rotation_track_interpolate(_grip_track, 0)),
			carry.position_track_interpolate(_grip_track + 1, 0))
	_aim_axis = Basis(_aim.rotation_track_interpolate(_mount_track, 0.5)).z
	for i in _bones.size():
		var path := carry.track_get_path(i)
		_air_tracks.append(_air.find_track(path))
		_level_aim.append(_aim.rotation_track_interpolate(i, 0.5) if _bones[i] >= 0 else Quaternion.IDENTITY)
		_jog_look.append(JOG_LOOK.get(path.get_subname(0), 0.0) if _bones[i] >= 0 else 0.0)

func _reset_state() -> void:
	super()
	_air.reset()
	state = State.RELAXED
	_aim_from = 0.0
	_aim_time = 1.0
	_ready_time = 0.0
	stance_time = 0.0

func _aim_pose_weight() -> float:
	return aim_weight

func _advance_aim(delta: float, aiming: bool, relax_immediately: bool) -> void:
	var previous := state
	if aiming:
		state = State.AIMING
	elif relax_immediately:
		state = State.RELAXED
	elif previous == State.AIMING:
		state = State.READY
		_ready_time = 0.0
	elif state == State.READY:
		_ready_time += delta
		if _ready_time >= READY_HOLD and (locomotion.previous_speed > 0.1 or locomotion.can_adjust_stance()):
			state = State.RELAXED
	var raising := state == State.AIMING
	if raising != (previous == State.AIMING):
		_aim_from = aim_weight
		_aim_time = 0.0
	# AB_Als_Rifle lowers from Aim over one second, then relaxes the grip
	# over 0.75 s when the Ready state's three-second timer expires.
	var duration := SWITCH_TIME if raising or relax_immediately else 1.0
	_aim_time = minf(1.0, _aim_time + delta / duration)
	var blend: float = _blend.value_track_interpolate(0 if raising else 1, _aim_time)
	aim_weight = lerpf(_aim_from, float(raising), clampf(blend, 0.0, 1.0))
	var alert := state != State.RELAXED
	var grip_duration := SWITCH_TIME if alert or relax_immediately else 0.75
	_raised = move_toward(_raised, float(alert), delta / grip_duration)
	if alert:
		stance_time = move_toward(stance_time, STANCE_HOLD, delta)
	elif stance_time >= STANCE_HOLD:
		stance_time += delta
		if stance_time >= 2.0:
			stance_time = 0.0
	else:
		stance_time = move_toward(stance_time, 0.0, delta)

func _action_weight() -> float:
	var weight := super()
	var time := locomotion.traversal_time
	match locomotion.traversal_clip:
		&"roll": return weight * smoothstep(0.0, 0.10, time)
		&"mantle_high": return weight * (1.0 - smoothstep(1.82, HIGH_MANTLE_CARRY_TIME, time))
	return weight

func update_pose(delta: float, pitch: float, yaw: float, sprint: float) -> void:
	if not equipped:
		apply_pose(yaw)
		return
	var action := locomotion.traversal_clip
	if action == &"mantle_high" and (_traversal.action == ALSTraversal.Action.MANTLE or locomotion.is_exiting_mantle()):
		prop.visible = locomotion.traversal_time >= HIGH_MANTLE_CARRY_TIME
	elif _traversal.action == ALSTraversal.Action.NONE and _body.is_on_floor():
		prop.show()
	var airborne := _traversal.action == ALSTraversal.Action.NONE and not _body.is_on_floor()
	var velocity := Basis(Vector3.UP, -locomotion.heading) * _body.velocity
	_air.advance(delta, airborne, locomotion.air_phase == ALSLocomotion.AirPhase.TAKEOFF, Vector2(velocity.x, velocity.z))
	_pitch = pitch
	_sprint = sprint * (1.0 - locomotion.crouch_weight)
	var stride := clampf(locomotion.stride_directions.dot(Vector4.ONE), 0.0, 1.0)
	var standing_jog := locomotion.running_blend * (1.0 - locomotion.crouch_weight)
	_look_turn = clampf(locomotion.jog_look_yaw, -PI / 2, PI / 2) * stride * standing_jog * (1.0 - aim_weight)
	prepare_pose(delta, pitch, _sprint)
	apply_pose(yaw)

	var action_mix := _action_weight()
	var grip := _sample_transform(_grip_track)
	grip = grip.interpolate_with(_carry_grip, action_mix)
	var lock := smoothstep(0.0, 1.0, _mix)
	if action == &"mantle_low" or action == &"mantle_high":
		lock *= 1.0 - action_mix
	if lock > 0.0:
		var target := skeleton.get_bone_global_pose(_right) * prop.transform * grip
		var palm := skeleton.get_bone_global_pose(_hand)
		ALSTwoBoneIK.solve(skeleton, _upper, _lower, _hand, palm.interpolate_with(target, lock))

func _bone_rotation(i: int, bone: int, yaw: float) -> Quaternion:
	var rotation := super(i, bone, yaw)
	# The sprint capture keeps the spine parent-local so it banks with the pelvis.
	if bone == _spine and _sprint > 0.0:
		var pelvis := skeleton.get_bone_global_pose(_pelvis).basis.get_rotation_quaternion()
		rotation = Quaternion.IDENTITY.slerp(pelvis, _sprint) * rotation
	var turn := _look_turn * _jog_look[i] * (1.0 - _sprint)
	if not is_zero_approx(turn):
		var parent := skeleton.get_bone_global_pose(skeleton.get_bone_parent(bone)).basis.get_rotation_quaternion()
		rotation = parent.inverse() * Quaternion(Vector3.UP, turn) * parent * rotation
	if bone == _right and aim_weight > 0.0:
		var view := Quaternion(Vector3.UP, yaw) * Quaternion(Vector3.LEFT, _pitch)
		var sight := _motion.rotation(_sight_track, true)
		rotation = _align_wrist(rotation, view * (sight * Vector3.BACK), aim_weight)
	if _air.weight > 0.0 and _air_tracks[i] >= 0:
		var pitch_time := clampf(inverse_lerp(-PI / 2, PI / 2, _pitch), 0.0, 1.0)
		rotation = _air_pose(i, bone, rotation, pitch_time, _pitch, yaw)
	return rotation

func _air_pose(track: int, bone: int, rotation: Quaternion, pitch_time: float, pitch: float, view_yaw: float) -> Quaternion:
	var flight := _air.sample(_air_tracks[track], false)
	if aim_weight > 0.0:
		var raised := _air.sample(_air_tracks[track], true)
		raised *= _level_aim[track].inverse() * _aim.rotation_track_interpolate(track, pitch_time)
		if bone == _spine:
			raised = Quaternion(Vector3.UP, view_yaw / 3.0) * raised
		elif bone == _middle or bone == _chest:
			var parent := skeleton.get_bone_global_pose(skeleton.get_bone_parent(bone)).basis.get_rotation_quaternion()
			raised = parent.inverse() * Quaternion(Vector3.UP, view_yaw / 3.0) * parent * raised
		flight = flight.slerp(raised.normalized(), aim_weight)
	if bone == _spine:
		var pelvis := skeleton.get_bone_global_pose(skeleton.get_bone_parent(bone)).basis.get_rotation_quaternion()
		flight = pelvis.inverse() * flight
	rotation = rotation.slerp(flight.normalized(), _air.weight)
	if bone == _right and aim_weight > 0.0:
		var wrist := _air.sample(_air.wrist_track, true)
		var view := Quaternion(Vector3.UP, view_yaw) * Quaternion(Vector3.LEFT, pitch)
		var target := view * Vector3.BACK.slerp(wrist * _aim_axis, _air.weight)
		rotation = _align_wrist(rotation, target, aim_weight)
	return rotation

func _align_wrist(rotation: Quaternion, target_axis: Vector3, weight: float) -> Quaternion:
	var parent := skeleton.get_bone_global_pose(_right_lower).basis.get_rotation_quaternion()
	var axis := (parent * rotation) * prop.basis.z
	var correction := Quaternion(axis.normalized(), target_axis.normalized())
	return rotation.slerp(parent.inverse() * correction * parent * rotation, weight)
