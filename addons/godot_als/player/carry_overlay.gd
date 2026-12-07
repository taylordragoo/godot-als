class_name ALSCarryOverlay
extends ALSSampledOverlay

const TORCH := preload("res://addons/godot_als/character/overlays/Torch.res")
const INJURED := preload("res://addons/godot_als/character/overlays/Injured.res")

const BOX := preload("res://addons/godot_als/character/overlays/Box.res")
const BOW := preload("res://addons/godot_als/character/overlays/Bow.res")
const BINOCULARS := preload("res://addons/godot_als/character/overlays/Binoculars.res")
const BOW_DRAW := &"A_Als_Bow_Draw_0"

@onready var _torch: Node3D = $Prop/Torch
@onready var _box: Node3D = $Prop/Box
@onready var _bow: Node3D = $Prop/Bow
@onready var _binoculars: Node3D = $Prop/Binoculars
@onready var _bow_animation: AnimationPlayer = $Prop/Bow/AnimationPlayer

var mode := ALSCharacter.Overlay.DEFAULT
var can_aim: bool:
	get: return mode in [ALSCharacter.Overlay.TORCH, ALSCharacter.Overlay.BOW, ALSCharacter.Overlay.BINOCULARS]
var torch_equipped: bool:
	get: return equipped and _library == TORCH
var _ready_time := 0.0
var _drawing := false
var _draw_start := 0.0
var _draw_time := 1.0
# ALS uses the same CF_Als_Aim_In and CF_Als_Aim_Out curves for rifle and bow.
var _draw_curve := ALSRifleOverlay.LIBRARY.get_animation(&"aim_blend")
var _last_draw := -1.0
var _grip_track := -1
var _hold_track := -1
var _hold_motion_track := -1
var _holding_hand := -1
var _hold_reference := -1
var _support_hand := -1
var _lower_tracks := PackedInt32Array()
var _lower_bones := PackedInt32Array()
var _position_tracks := PackedInt32Array()
var _last_offsets: Array[Transform3D] = []
var _outgoing_offsets: Array[Transform3D] = []

func _init() -> void:
	_library = TORCH

func _ready() -> void:
	super()
	_bow_animation.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	_bow_animation.assigned_animation = BOW_DRAW
	var still := TORCH.get_animation(&"carry_stand")
	for i in still.get_track_count():
		var path := still.track_get_path(i)
		if path.get_concatenated_names() == &"Lower" and still.track_get_type(i) == Animation.TYPE_ROTATION_3D:
			_lower_tracks.append(i)
			_lower_bones.append(skeleton.find_bone(path.get_subname(0)))
			_position_tracks.append(still.find_track(path, Animation.TYPE_POSITION_3D))
			_last_offsets.append(Transform3D.IDENTITY)
			_outgoing_offsets.append(Transform3D.IDENTITY)

func select(next_mode: ALSCharacter.Overlay) -> void:
	var library: AnimationLibrary
	match next_mode:
		ALSCharacter.Overlay.TORCH: library = TORCH
		ALSCharacter.Overlay.INJURED: library = INJURED
		ALSCharacter.Overlay.BOX: library = BOX
		ALSCharacter.Overlay.BOW: library = BOW
		ALSCharacter.Overlay.BINOCULARS: library = BINOCULARS
	if library == (_library if equipped else null):
		return
	if equipped or _mix < 1.0:
		_outgoing_offsets.assign(_last_offsets)
	else:
		_outgoing_offsets.fill(Transform3D.IDENTITY)
	select_library(library)
	mode = next_mode if equipped else ALSCharacter.Overlay.DEFAULT
	_torch.visible = torch_equipped
	_box.visible = mode == ALSCharacter.Overlay.BOX
	_bow.visible = mode == ALSCharacter.Overlay.BOW
	_binoculars.visible = mode == ALSCharacter.Overlay.BINOCULARS
	prop.visible = _torch.visible or _box.visible or _bow.visible or _binoculars.visible
	var right_handed := _box.visible or _binoculars.visible
	bone_name = &"hand_r" if right_handed else &"hand_l"
	_holding_hand = skeleton.find_bone(bone_name)
	_support_hand = skeleton.find_bone(&"hand_l" if right_handed else &"hand_r")
	_hold_reference = skeleton.find_bone(&"head" if _binoculars.visible else &"spine_03")
	_grip_track = library.get_animation(&"carry_stand").find_track(^"SupportGrip", Animation.TYPE_ROTATION_3D) if equipped else -1
	if _grip_track >= 0:
		_hold_track = library.get_animation(&"carry_stand").find_track(^"Hold", Animation.TYPE_ROTATION_3D)
		_hold_motion_track = library.get_animation(&"carry_walk_f").find_track(^"Hold", Animation.TYPE_ROTATION_3D)

func _reset_state() -> void:
	super()
	_ready_time = 0.0
	_drawing = false
	_draw_start = 0.0
	_draw_time = 1.0
	_last_draw = -1.0

func advance_state(delta: float, aiming: bool, relax: bool) -> void:
	var previous_aim := aim_weight
	super(delta, aiming, relax)
	if mode == ALSCharacter.Overlay.BINOCULARS:
		# AB_Als_Binoculars blends directly between carry and the eye pose.
		aim_weight = move_toward(previous_aim, float(aiming), delta / (0.2 if aiming else 0.75))
		return
	if mode != ALSCharacter.Overlay.BOW:
		return
	if aiming:
		_ready_time = 3.0
	elif relax:
		_ready_time = 0.0
	else:
		_ready_time = maxf(0.0, _ready_time - delta)
	var ready := aiming or _ready_time > 0.0
	_raised = move_toward(_raised, float(ready), delta / (0.2 if ready else 0.75))
	if aiming != _drawing:
		_drawing = aiming
		_draw_start = previous_aim
		_draw_time = 0.0
	_draw_time = minf(1.0, _draw_time + delta / (0.5 if aiming else 1.0))
	var blend: float = _draw_curve.value_track_interpolate(0 if aiming else 1, _draw_time)
	aim_weight = lerpf(_draw_start, float(aiming), clampf(blend, 0.0, 1.0))

func _aim_pose_weight() -> float:
	return aim_weight if mode == ALSCharacter.Overlay.BOW else super()

func apply_pose(yaw: float) -> void:
	super(yaw)
	if _grip_track < 0 or not equipped:
		return
	var weight := smoothstep(0.0, 1.0, _mix) * (1.0 - locomotion.traversal_blend)
	if weight > 0.0:
		# Binocular wrist samples follow the head so the eyepieces follow its bob
		# and tilt. Box and bow samples follow the chest.
		var rot := _still.rotation(_hold_track, false) * _motion.rotation(_hold_motion_track, true)
		var pos := _still.position(_hold_track + 1) + _motion.position(_hold_motion_track + 1)
		var wrist := skeleton.get_bone_global_pose(_hold_reference) * Transform3D(Basis(rot.normalized()), pos)
		var wrist_weight := weight
		if mode == ALSCharacter.Overlay.BINOCULARS:
			# Let the elbows carry the eyepieces around the face as the poses
			# crossfade, then settle onto the sampled head-relative position.
			var endpoint := 2.0 * _aim_pose_weight() - 1.0
			wrist_weight *= endpoint * endpoint
		_align_hand(_holding_hand, wrist, wrist_weight)
	# The box has different standing and crouched grips. Bow carry leaves the
	# right arm free, then Ready and Aim bring it onto the string.
	var contact := smoothstep(0.0, 1.0, _raised) if mode == ALSCharacter.Overlay.BOW else 1.0
	if contact * weight > 0.0:
		var grip := Transform3D(Basis(_still.rotation(_grip_track, false)), _still.position(_grip_track + 1))
		var target := skeleton.get_bone_global_pose(_holding_hand) * prop.transform * grip
		_align_hand(_support_hand, target, contact * weight)
	if mode == ALSCharacter.Overlay.BOW:
		var draw := aim_weight
		if not is_equal_approx(draw, _last_draw):
			_bow_animation.seek(draw, true)
			_last_draw = draw

func _align_hand(hand: int, target: Transform3D, weight: float) -> void:
	var forearm := skeleton.get_bone_parent(hand)
	var palm := skeleton.get_bone_global_pose(hand)
	ALSTwoBoneIK.solve(skeleton, skeleton.get_bone_parent(forearm), forearm, hand, palm.interpolate_with(target, weight))

func suspend() -> void:
	super()
	_last_offsets.fill(Transform3D.IDENTITY)
	_outgoing_offsets.fill(Transform3D.IDENTITY)

func apply_ground_pose() -> void:
	# UE overlay minus Default at the same foot contact. Apply before terrain
	# IK so stops, steps and slopes can still place each sole on the ground.
	if not equipped and _mix >= 1.0:
		return
	if not _body.is_on_floor() or locomotion.is_standing_up():
		_last_offsets.fill(Transform3D.IDENTITY)
		return
	var mix_weight := smoothstep(0.0, 1.0, _mix)
	var ground_weight := (1.0 - locomotion.traversal_blend) * (1.0 - _flight)
	for i in _lower_tracks.size():
		var track := _lower_tracks[i]
		var bone := _lower_bones[i]
		var pos := _position_tracks[i]
		var target := Transform3D.IDENTITY
		if equipped:
			target.basis = Basis((_still.rotation(track, false) * _motion.rotation(track, true)).normalized())
			if pos >= 0:
				target.origin = _still.position(pos) + _motion.position(pos)
		var offset := _outgoing_offsets[i].interpolate_with(target, mix_weight) if _mix < 1.0 else target
		if ground_weight < 1.0:
			offset = Transform3D.IDENTITY.interpolate_with(offset, ground_weight)
		_last_offsets[i] = offset
		if pos >= 0:
			skeleton.set_bone_pose_position(bone, skeleton.get_bone_pose_position(bone) + offset.origin)
		var rotation := skeleton.get_bone_pose_rotation(bone) * offset.basis.get_rotation_quaternion()
		skeleton.set_bone_pose_rotation(bone, rotation.normalized())
