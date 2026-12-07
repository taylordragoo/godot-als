class_name ALSPistolOverlay
extends ALSSampledOverlay

const ONE := preload("res://addons/godot_als/character/overlays/PistolOneHanded.res")
const TWO := preload("res://addons/godot_als/character/overlays/PistolTwoHanded.res")
const READY_HOLD := 3.0

@onready var _right := skeleton.find_bone(&"hand_r")
@onready var _left := skeleton.find_bone(&"hand_l")
@onready var _lower := skeleton.get_bone_parent(_left)
@onready var _upper := skeleton.get_bone_parent(_lower)

var two_handed := false
var stance_time := 0.0
var stance_weight := 0.0
var support_grip := Transform3D.IDENTITY
var _ready_timer := 0.0

func _init() -> void:
	_library = ONE

func select(enabled: bool, both_hands: bool) -> void:
	if enabled == equipped and (not enabled or both_hands == two_handed):
		return
	two_handed = both_hands
	select_library((TWO if both_hands else ONE) if enabled else null)
	if equipped:
		locomotion.set_pistol_stance(two_handed)

func _reset_state() -> void:
	super()
	_ready_timer = 0.0
	stance_time = 0.0
	stance_weight = 0.0

func advance_state(delta: float, aiming: bool, relax: bool) -> void:
	super(delta, aiming, relax)
	if not equipped:
		return
	if aiming:
		_ready_timer = READY_HOLD
	elif relax:
		_ready_timer = 0.0
	else:
		_ready_timer = maxf(0.0, _ready_timer - delta)
	var alert := aiming or _ready_timer > 0.0
	_raised = move_toward(_raised, float(alert), delta / (0.2 if alert or relax else 0.75))
	stance_weight = move_toward(stance_weight, 1.0, delta / SWITCH_TIME)
	# Seconds 0..1 enter Aim, 1..2 lower to Ready, and 2..3 return to carry.
	if aiming:
		stance_time = move_toward(stance_time, 1.0, delta)
	elif not alert and stance_time < 1.0:
		stance_time = move_toward(stance_time, 0.0, delta)
	else:
		stance_time = move_toward(stance_time, 2.0 if alert else 3.0, delta)
		if stance_time >= 3.0:
			stance_time = 0.0

func update_pose(delta: float, pitch: float, yaw: float, sprint: float) -> void:
	prepare_pose(delta, pitch, sprint)
	apply_pose(yaw)
	if not equipped:
		return
	var action_mix := locomotion.traversal_blend
	var right := skeleton.get_bone_global_pose(_right)
	var aimed := aim_weight * (1.0 - action_mix)
	if aimed > 0.0:
		var sight := (right.basis * prop.basis.z).normalized()
		var view := Vector3.BACK.rotated(Vector3.LEFT, pitch).rotated(Vector3.UP, yaw)
		right.basis = Basis(Quaternion.IDENTITY.slerp(Quaternion(sight, view), aimed)) * right.basis
		skeleton.set_bone_global_pose(_right, right)
	if two_handed:
		support_grip = _sample_transform(_mount_track + 2)
		var lock := (1.0 - sprint) * (1.0 - action_mix) * smoothstep(0.0, 1.0, _mix)
		if lock > 0.0:
			var palm := skeleton.get_bone_global_pose(_left)
			var target := right * prop.transform * support_grip
			ALSTwoBoneIK.solve(skeleton, _upper, _lower, _left, palm.interpolate_with(target, lock))
