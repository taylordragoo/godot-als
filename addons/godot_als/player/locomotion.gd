class_name ALSLocomotion
extends AnimationTree

## The visual rig faces +Z. The motor supplies velocity relative to the floor.
const DIRECTIONS := ["forward", "backward", "left_forward", "right_forward", "left_backward", "right_backward"]
# Movement sync-group priority when two directional players have equal weight.
const STRIDE_LEADERS := ["left_backward", "backward", "left_forward", "right_forward", "right_backward", "forward"]
const ROOT_TRACK := NodePath("ALS/Skeleton3D:root")
const AIM_PIVOT_THRESHOLD := deg_to_rad(50)
const HALF_TURN_BIAS := deg_to_rad(175.0) # ALS favors counterclockwise turns within 5 degrees of a reversal.
const STANDING_TURN_RATE := 1.2
const TURN_THRESHOLD := deg_to_rad(45)
const HIP_SETTLE_TIME := 0.75 # ALS side-backward to side-forward transition.
const YAW_FORWARD_BACKWARD := preload("res://addons/godot_als/player/yaw_offset_forward_backward.tres")
const YAW_RIGHT := preload("res://addons/godot_als/player/yaw_offset_right.tres")
const WALK_JUMP_START_TIME := 0.12 # ALS walk jumps enter here. Run jumps start at zero.
const FallTransition := preload("res://addons/godot_als/player/fall_transition.gd")
const AIR_LEAN := preload("res://addons/godot_als/player/air_lean.tres")
const STRIDE_WALK := preload("res://addons/godot_als/player/stride_walk.tres")
const STRIDE_RUN := preload("res://addons/godot_als/player/stride_run.tres")
const LAND_CONTACT_TIME := 0.08 # Both ankles reach the floor in A_Als_Land_Light.
const LAND_BLEND_TIME := 0.10
const FALL_BLEND_TIME := 0.60
const LIGHT_LAND_RATE := 1.75
const HEAVY_LAND_RATE := 1.5
const MOVING_LAND_FADE := 0.3
const ADJUSTMENT_PLANTED_TIME := 0.54 # Both dynamic transition curves relock the stepping foot at 0.533 s.
# Authored speed of the ALS crouch cycles. Playback scales with measured travel.
const ANIMATED_CROUCH_SPEED := 1.5
const STOP_SPEED := 1.5 # ALS MovingSmoothSpeedThreshold in m/s when input is released.
const STOP_START_TIME := 0.4
const STOP_PLAY_RATE := 1.5
const MOVE_BLEND_TIME := 0.2
const STOP_BLEND_TIME := 0.2
const STOP_TO_IDLE_TIME := 0.3
const CROUCH_STOP_PLANT_TIME := 0.10
const CROUCH_STOP_IDLE_BLEND := 0.50
const ROLL_TO_STANDING_TIME := 0.6
# Frames from the ALS standing stop graph, in DIRECTIONS order at 30 fps.
const PLANT_FRAMES := [[4, 4, 6, 7, 4, 7], [21, 21, 24, 23, 24, 21]]
const RunDetail := preload("run_detail.gd")
const ACCELERATION_LIBRARY := preload("res://addons/godot_als/character/run_acceleration.res")
const ACCELERATION_DIRECTIONS := [&"forward", &"backward", &"left", &"right"]

enum AirPhase { GROUNDED, TAKEOFF, FALLING, LANDING }
enum Direction { FORWARD, BACKWARD, LEFT, RIGHT }

@onready var motor: ALSCharacter = get_parent()
@onready var model: Node3D = $"../Model"
@onready var player: AnimationPlayer = $"../Model/AnimationPlayer"
@onready var _fall_transition := FallTransition.new($"../Model/ALS/Skeleton3D")
@onready var curves: Node = $"../Model/ALSCurves"
var graph := AnimationNodeBlendTree.new()
var cycles: Dictionary[StringName, Vector3] = {} # Duration and left/right contact times.
var _traversal_weight := 0.0
var traversal_time := 0.0
var traversal_clip: StringName
var traversal_blend: float:
	get:
		return smoothstep(0.0, 1.0, _traversal_weight)
var crouched := false
var crouch_weight := 0.0
var crouch_foot_stride_weight := 0.0
var _stance_progress := 0.0
var _action_crouched := false
var rifle_stance_time := 0.0
var pistol_stance_time := 0.0
var pistol_stance_weight := 0.0
var _pistol_feet: Animation
var _pistol_ankles := PackedInt32Array()
var _previous_pistol_time := 0.0
var _traversal_exit_duration := 0.18
var _traversal_exit_play_rate := 0.0
var _mantle_blend_start := -1.0
var _mantle_sprint_from := -1.0
var _sprint_blend_from := 0.0
var _sprint_target := false
var _sprint_progress := 0.0
var _sprint_time := 0.0
var _blend_traversal_entry := false
var _roll_recovery_left := 0.0
var _blocked_roll_recovery := false
var _traversal_resume_phase := -1.0
var _roll_stride_time := -1.0
var _roll_sprint_entry := 0.0
var _sprint_acceleration := 0.0
var _standing_up_time := -1.0
var _standing_up_weight := 0.0
var action_node := AnimationNodeAnimation.new()
var _adjust_clip := AnimationNodeAnimation.new()
var _additive_action := false
var action: StringName
var action_time := 0.0
var action_weight := 0.0
var turn_start := 0.0
var turn_delta := 0.0
var turn_track := -1
var _turn_root_start := Quaternion.IDENTITY
var _turn_interrupted := false
var phase := 0.0
var _walk_run_phases: Dictionary[String, float] = {}
var _crouch_phases: Dictionary[String, float] = {}
var previous_speed := 0.0
var local_direction := Vector3.BACK
var jog_look_yaw := 0.0
var _stride_direction_active := false
var _velocity_blend := Vector4.ZERO # Forward, backward, left, right.
var running_blend := 0.0
@onready var _run_detail := RunDetail.new($"../Model/ALS/Skeleton3D")
var stride_directions: Vector4:
	get:
		return _velocity_blend * (_stride_weight * (1.0 - _flight_weight))
var _direction := Direction.FORWARD
var _trailing_hip := false
# X/Y select the left/right backward step variants. Z/W weight the left/right yaw curves.
# Each ALS movement state sets all four together, including during interrupted transitions.
var _hip_blend := Vector4.ZERO
var _variant_start := Vector4.ZERO
var _variant_target := Vector4.ZERO
var _variant_via := Vector4.ZERO
var _via_duration := 0.0
var _variant_time := 0.0
var _variant_duration := 0.0
var ground_turn_rate := 0.0
var heading := PI
var aiming := false
var _smooth_yaw_target := PI
var _velocity_yaw_target := PI
var _stride_yaw_offset := 0.0
var contacts := Vector2.ONE
var foot_locks := Vector2.ONE
var moving_smooth := false # ALS moving-foot release, including fast coasting after input ends.
var _moving_lock_source := Vector2.ONE
var _moving_lock_time := 0.0
var _idle_time := 0.0
var opening_support := -1
var turn_entry_ik := 0.0
var _stride_entry := 0.0
var _stride_weight := 0.0
var _stride_inputs: Array[Vector3] = [] # Stride length, gait, and sample age in seconds.
var sprint_bank := 0.0
var air_phase := AirPhase.GROUNDED
var landing_ik_weight: float:
	get:
		if air_phase in [AirPhase.TAKEOFF, AirPhase.FALLING]:
			return _prediction_weight
		return 1.0 - _flight_weight if air_phase == AirPhase.LANDING else 0.0
var moving_landing := false
var crouch_stop_ik_weight: float:
	get:
		if _stop_clip.animation != &"crouch_stop_overlay":
			return 0.0
		return 1.0 if is_stopping() else _stop_weight
var stride_ik_weight: float:
	get:
		return 1.0 - _landing_fade if moving_landing else 0.0
var recovery_lean_weight := 0.0
var mantle_sprint_ik: float:
	get:
		if _mantle_sprint_from < 0.0 or _mantle_blend_start < 0.0:
			return 0.0
		return maxf(traversal_blend, minf(1.0, _sprint_acceleration))
var diagonal_foot_scale := 1.0
var _air_time := 0.0
var _directional_jump := false
var _takeoff_rate := 1.2
var _takeoff_length := 0.0
var _takeoff_time := 0.0
var _takeoff_run_weight := 0.0
var _landing_time := 0.0
var _landing_fade := 0.0
var _landing_weight := 0.0
var _land_length := 0.0
var _inertial_landing := false
var _stationary_mix := 0.0
var _moving_land_rate := LIGHT_LAND_RATE
var _moving_land_weight := 0.0
var _landing_strength := 0.0
var _flight_weight := 0.0
var _normal_fall_weight := 0.0
var _flail_weight := 0.0
var _prediction_weight := 0.0
var _air_lean := Vector2.ZERO
var _fall_time := 0.0
var _fall_mix := 0.0
var has_movement_input := false
var _pending_stop := false
var _quick_stop_rate := 0.0
var _stop_age := -1.0
var _standing_stop_time := -1.0
var _stop_weight := 0.0
var stop_settle := Vector2.ZERO
var _stop_interrupted := false
var _stop_side := 0
var _stop_stride_weight := 0.0
var _needs_plant := false
var _stop_clip := AnimationNodeAnimation.new()
var _plant_filter := AnimationNodeBlend2.new()
var _previous_view := PI
var _air_view_offset := 0.0
var _turn_delay := 0.0
var _hold_sprint_facing := false

func _ready() -> void:
	callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	root_motion_track = ROOT_TRACK
	for gait in ["walk", "run", "crouch"]:
		_add_gait(gait, gait)
	_add_gait("plant", "walk")
	_add_clip("sprint", &"sprint", true)
	_add_clip("sprint_acceleration", &"sprint_acceleration", true)
	_mix("sprint_push", "sprint_time", "sprint_acceleration_time")
	for side in ["left", "right"]:
		var lean_pose := AnimationNodeAnimation.new()
		lean_pose.animation = "sprint_lean_" + side
		graph.add_node("lean_" + side, lean_pose)
	graph.add_node("sprint_lean", AnimationNodeAdd3.new())
	graph.connect_node("sprint_lean", 0, "lean_left")
	graph.connect_node("sprint_lean", 1, "sprint_push")
	graph.connect_node("sprint_lean", 2, "lean_right")
	_add_clip("idle", &"idle")
	var stance_library := AnimationLibrary.new()
	var stance := preload("res://addons/godot_als/character/overlays/Rifle.res").get_animation(&"stance")
	stance_library.add_animation(&"stance", stance)
	player.add_animation_library(&"rifle", stance_library)
	_add_clip("rifle_stance", &"rifle/stance")
	_mix("rifle_idle", "idle_time", "rifle_stance_time")
	var stance_filter := graph.get_node("rifle_idle") as AnimationNodeBlend2
	stance_filter.filter_enabled = true
	for track in stance.get_track_count():
		stance_filter.set_filter_path(stance.track_get_path(track), true)
	var pistol_stances := AnimationLibrary.new()
	pistol_stances.add_animation(&"one", preload("res://addons/godot_als/character/overlays/PistolOneHanded.res").get_animation(&"feet"))
	pistol_stances.add_animation(&"two", preload("res://addons/godot_als/character/overlays/PistolTwoHanded.res").get_animation(&"feet"))
	player.add_animation_library(&"pistols", pistol_stances)
	_add_clip("pistol_stance", &"pistols/one")
	_mix("pistol_idle", "rifle_idle", "pistol_stance_time")
	var pistol_filter := graph.get_node("pistol_idle") as AnimationNodeBlend2
	pistol_filter.filter_enabled = true
	for track in stance.get_track_count():
		pistol_filter.set_filter_path(stance.track_get_path(track), true)
	_add_clip("takeoff", &"jump_walk_left")
	_add_clip("takeoff_run", &"jump_run_left")
	_mix("takeoff_gait", "takeoff_time", "takeoff_run_time")
	_build_air_graph()
	for impact in ["light", "heavy"]:
		_add_clip("land_" + impact, "land_" + impact)
		_add_clip("moving_land_" + impact, "moving_land" if impact == "light" else "moving_land_heavy")
	_mix("standing_impact", "land_light_time", "land_heavy_time")
	_mix("stride_impact", "moving_land_light_time", "moving_land_heavy_time")
	_land_length = player.get_animation(&"land_light").length
	_mix("gaits", "walk_stride", "run_stride")
	_mix("fast", "gaits", "sprint_lean")
	player.add_animation_library(&"acceleration", ACCELERATION_LIBRARY)
	for direction in ACCELERATION_DIRECTIONS:
		_add_clip("accel_" + direction, "acceleration/" + direction)
	_mix("accel_longitudinal", "accel_forward_time", "accel_backward_time")
	_mix("accel_lateral", "accel_left_time", "accel_right_time")
	_mix("accel_direction", "accel_longitudinal", "accel_lateral")
	graph.add_node("run_detail", AnimationNodeAdd2.new())
	graph.connect_node("run_detail", 0, "fast")
	graph.connect_node("run_detail", 1, "accel_direction")
	_plant_filter.filter_enabled = true
	graph.add_node("plant_leg", _plant_filter)
	graph.connect_node("plant_leg", 0, "run_detail")
	graph.connect_node("plant_leg", 1, "plant_direction")
	_mix("ground", "pistol_idle", "plant_leg")
	_add_clip("crouch_idle", &"crouch_idle")
	_add_clip("lower_stance", &"stand_to_crouch")
	_add_clip("crouch_walk_pose", &"crouch_walk_pose")
	_mix("crouch_stride", "crouch_walk_pose_time", "crouch_direction")
	_mix("crouch_walk", "crouch_idle_time", "crouch_stride")
	_add_clip("crouch_plant_feet", &"crouch_walk_pose")
	_add_clip("crouch_idle_feet", &"crouch_idle")
	_mix("crouch_stop_feet", "crouch_plant_feet_time", "crouch_idle_feet_time")
	_mix("crouch_foot_settle", "crouch_walk", "crouch_stop_feet")
	var foot_settle := graph.get_node("crouch_foot_settle") as AnimationNodeBlend2
	foot_settle.filter_enabled = true
	for foot in ["ik_foot_l", "ik_foot_r"]:
		foot_settle.set_filter_path(NodePath("ALS/Skeleton3D:" + foot), true)
	_mix("stance", "ground", "crouch_foot_settle")
	_mix("stance_transition", "stance", "lower_stance_time")
	_add_clip("standing_up", &"crouch_to_stand")
	_mix("get_up_recovery", "stance_transition", "standing_up_time")
	_add_clip("roll_end", &"roll")
	_mix("roll_recovery", "get_up_recovery", "roll_end_time")
	_stop_clip.animation = &"stop_overlay_left"
	graph.add_node("stop_clip", _stop_clip)
	graph.add_node("stop_time", AnimationNodeTimeSeek.new())
	graph.connect_node("stop_time", 0, "stop_clip")
	graph.add_node("stop_overlay", AnimationNodeAdd2.new())
	graph.connect_node("stop_overlay", 0, "roll_recovery")
	graph.connect_node("stop_overlay", 1, "stop_time")
	action_node.animation = &"stop"
	graph.add_node("action_clip", action_node)
	graph.add_node("action_time", AnimationNodeTimeSeek.new())
	graph.connect_node("action_time", 0, "action_clip")
	_mix("action", "stop_overlay", "action_time")
	_adjust_clip.animation = &"adjust_overlay_left"
	graph.add_node("adjust_clip", _adjust_clip)
	graph.add_node("adjust_time", AnimationNodeTimeSeek.new())
	graph.connect_node("adjust_time", 0, "adjust_clip")
	graph.add_node("adjust_overlay", AnimationNodeAdd2.new())
	graph.connect_node("adjust_overlay", 0, "action")
	graph.connect_node("adjust_overlay", 1, "adjust_time")
	_add_lean("recovery_lean", "ground_lean", "ground_lean_", "adjust_overlay")
	graph.add_node("moving_impact", AnimationNodeAdd2.new())
	graph.connect_node("moving_impact", 0, "recovery_lean")
	graph.connect_node("moving_impact", 1, "stride_impact")
	_mix("air", "moving_impact", "predicted_landing")
	_mix("landing", "air", "standing_impact")
	_add_clip("traversal", &"roll")
	_mix("traversal_pose", "landing", "traversal_time")
	graph.connect_node("output", 0, "traversal_pose")
	tree_root = graph
	active = true
	_weight("walk_stride", 1.0)
	_weight("run_stride", 1.0)
	set("parameters/leaning_air/add_amount", 1.0)
	model.rotation.y = heading
	advance(0)

func set_pistol_stance(both_hands: bool) -> void:
	var clip := graph.get_node("pistol_stance_clip") as AnimationNodeAnimation
	clip.animation = &"pistols/two" if both_hands else &"pistols/one"
	_pistol_feet = player.get_animation(clip.animation)
	_previous_pistol_time = 0.0
	_pistol_ankles.clear()
	for side in ["l", "r"]:
		_pistol_ankles.append(_pistol_feet.find_track(NodePath("ALS/Skeleton3D:ik_foot_" + side), Animation.TYPE_POSITION_3D))

func _overlay_stance_active() -> bool:
	return rifle_stance_time > 0.0 or pistol_stance_weight > 0.0

func _add_clip(node: String, clip: StringName, cycle := false) -> void:
	var sample := AnimationNodeAnimation.new()
	sample.animation = clip
	graph.add_node(node + "_clip", sample)
	graph.add_node(node + "_time", AnimationNodeTimeSeek.new())
	graph.connect_node(node + "_time", 0, node + "_clip")
	if cycle:
		var animation := player.get_animation(clip)
		cycles[node] = Vector3(animation.length, animation.get_marker_time(&"Left"), animation.get_marker_time(&"Right"))

func _mix(node: String, first: String, second: String) -> void:
	graph.add_node(node, AnimationNodeBlend2.new())
	graph.connect_node(node, 0, first)
	graph.connect_node(node, 1, second)

func _build_air_graph() -> void:
	for clip in ["fall", "fall_fast", "flail"]:
		_add_clip(clip, clip)
	_mix("fall_speed", "fall_fast_time", "fall_time")
	_mix("flailing", "fall_speed", "flail_time")
	_mix("flight", "takeoff_gait", "flailing")
	_add_lean("leaning_air", "air_lean", "fall_lean_", "flight")
	# ALS evaluates frame zero of both landing clips before the feet touch down.
	_add_clip("anticipate_light", &"land_light")
	_add_clip("anticipate_heavy", &"land_heavy")
	_mix("impact_speed", "anticipate_heavy_time", "anticipate_light_time")
	_mix("predicted_landing", "leaning_air", "impact_speed")

func _add_lean(node: String, space: String, clips: String, base: String) -> void:
	var lean := AnimationNodeBlendSpace2D.new()
	var directions := {"base": Vector2.ZERO, "forward": Vector2(0, 1), "backward": Vector2(0, -1),
			"right": Vector2.RIGHT, "left": Vector2.LEFT}
	for direction: String in directions:
		var sample := AnimationNodeAnimation.new()
		sample.animation = clips + direction
		lean.add_blend_point(sample, directions[direction], -1, direction)
	graph.add_node(space, lean)
	graph.add_node(node, AnimationNodeAdd2.new())
	graph.connect_node(node, 0, base)
	graph.connect_node(node, 1, space)

func _add_gait(gait: String, source_gait: String) -> void:
	for direction in DIRECTIONS:
		var node := gait + "_" + str(direction)
		var source := source_gait + "_" + str(direction)
		_add_clip(node, &"walk" if source == "walk_forward" else StringName(source), gait != "plant")
	_mix(gait + "_longitudinal", gait + "_forward_time", gait + "_backward_time")
	for side in ["left", "right"]:
		var prefix := gait + "_" + str(side)
		_mix(prefix, prefix + "_forward_time", prefix + "_backward_time")
	_mix(gait + "_lateral", gait + "_left", gait + "_right")
	_mix(gait + "_direction", gait + "_longitudinal", gait + "_lateral")
	if gait in ["plant", "crouch"]:
		return
	var poses := AnimationNodeBlendSpace2D.new()
	var points := {"forward": Vector2.ZERO, "left": Vector2.RIGHT, "right": Vector2.DOWN}
	for side: String in points:
		var sample := AnimationNodeAnimation.new()
		sample.animation = gait + "_" + side + "_pose"
		poses.add_blend_point(sample, points[side], -1, side)
	graph.add_node(gait + "_short", poses)
	_mix(gait + "_stride", gait + "_short", gait + "_direction")

func _weight(node: String, amount: float) -> void:
	set("parameters/" + node + "/blend_amount", amount)

func _seek(node: String, time: float) -> void:
	set("parameters/" + node + "_time/seek_request", time)

func begin_traversal(clip: StringName, from_snapshot := false) -> void:
	_reset_run_detail()
	_standing_stop_time = -1.0
	_mantle_blend_start = -1.0
	traversal_clip = clip
	_traversal_resume_phase = phase if not from_snapshot and air_phase == AirPhase.GROUNDED and has_movement_input else -1.0
	_mantle_sprint_from = -1.0
	if not from_snapshot and clip != &"roll" and _traversal_resume_phase >= 0.0:
		var approach_sprint: float = get("parameters/fast/blend_amount")
		if approach_sprint > 0.0:
			_mantle_sprint_from = approach_sprint
			_sprint_blend_from = approach_sprint
			_sprint_target = true
			_sprint_progress = 0.0
	_fall_transition.reset()
	_blend_traversal_entry = from_snapshot or clip == &"roll"
	if _blend_traversal_entry:
		# Include the final physics pose or the airborne foot and pelvis placement.
		_fall_transition.capture_outgoing()
		_traversal_weight = 1.0
	var node := graph.get_node("traversal_clip") as AnimationNodeAnimation
	node.animation = clip

func sample_traversal(delta: float, time: float, facing: float, blend_in := 0.12, floor_up := Vector3.UP) -> void:
	heading = facing
	model.basis = Basis(Quaternion(Vector3.UP, floor_up)) * Basis(Vector3.UP, heading)
	traversal_time = time
	_traversal_weight = move_toward(_traversal_weight, 1.0, delta / blend_in)
	_weight("traversal_pose", smoothstep(0.0, 1.0, _traversal_weight))
	_seek("traversal", time)
	advance(0)
	if _blend_traversal_entry:
		_fall_transition.begin(blend_in)
		_blend_traversal_entry = false
	_fall_transition.advance(delta, 1.0)

func end_traversal(blend_out := 0.18, play_rate := 0.0) -> void:
	var weight := _traversal_weight
	reset_pose(heading)
	_traversal_weight = weight
	_traversal_exit_duration = blend_out
	_traversal_exit_play_rate = play_rate

func end_moving_mantle(blend_start: float, duration: float, play_rate: float) -> void:
	var resume_phase := _traversal_resume_phase
	var approach_sprint: float = get("parameters/fast/blend_amount") if _mantle_sprint_from >= 0.0 else -1.0
	end_traversal(duration, play_rate)
	_mantle_sprint_from = approach_sprint
	_sprint_blend_from = maxf(approach_sprint, 0.0)
	_traversal_resume_phase = resume_phase
	_mantle_blend_start = blend_start

func is_exiting_mantle() -> bool:
	return _mantle_blend_start >= 0.0 and _traversal_weight > 0.0

func has_roll_pose() -> bool:
	return traversal_clip == &"roll" and _traversal_weight > 0.0

func advance_traversal_entry_stride(delta: float, speed: float, sprint_amount: float, running: bool, allow_opening := false) -> void:
	# ALS keeps the underlying gait clock ticking until the montage reaches full weight.
	if _traversal_resume_phase >= 0.0 or (allow_opening and speed > 0.10):
		if _mantle_sprint_from >= 0.0:
			# The incoming sprint gait still evaluates during the montage blend-in.
			sprint_amount = _blend_sprint(delta, true)
			_weight("fast", sprint_amount)
			running = true
		_advance_stride(delta, speed, sprint_amount, running, _traversal_resume_phase < 0.0)
		if _mantle_sprint_from >= 0.0:
			_seek_stride_cycles()
		_traversal_resume_phase = phase

func end_roll(blend_out: float, play_rate: float, driven: bool, blocked: bool) -> void:
	var resume_phase := _traversal_resume_phase
	var previous_sprint: float = get("parameters/fast/blend_amount") if resume_phase >= 0.0 else 0.0
	end_traversal(blend_out, play_rate)
	_traversal_resume_phase = resume_phase
	if driven and not blocked:
		# The montage already supplies the blend from the roll to a full stride.
		_roll_stride_time = 0.0
		_roll_sprint_entry = previous_sprint
		_stride_entry = 1.0
		_stride_weight = 1.0
		return
	_roll_recovery_left = ROLL_TO_STANDING_TIME
	_blocked_roll_recovery = blocked
	# Released input plays Stand_Transition_Right. Pushing into a wall uses
	# the regular ALS stop on the support foot of the interrupted stride.
	_stop_clip.animation = &"roll_step_overlay"
	_stop_side = 0
	if driven and resume_phase >= 0.0:
		_stop_side = 1 if resume_phase >= 0.25 and resume_phase < 0.75 else 0
		_stop_clip.animation = &"stop_overlay_left" if _stop_side == 0 else &"stop_overlay_right"
	_stop_age = 0.0
	_stop_interrupted = false
	_stop_stride_weight = 0.0
	_needs_plant = false

func end_get_up(blend_out: float, play_rate: float) -> void:
	end_traversal(blend_out, play_rate)
	_standing_up_time = 0.0
	_standing_up_weight = 1.0

func update_pose(delta: float, velocity: Vector3, normalized_accel: Vector3, view_heading: float, travel_heading: float,
		velocity_facing: bool, wants_sprint: bool, driven: bool, grounded: bool, base_yaw: float, sprint_amount: float,
		launched: bool, landing_proximity: float, movable_floor := false, running_gait := false, sprinting_gait := false) -> void:
	_stance_progress = move_toward(_stance_progress, float(crouched), delta / 0.35)
	crouch_weight = smoothstep(0.0, 1.0, _stance_progress)
	# The roll montage already supplies the outgoing pose during its blend into a fall.
	var walking_off := not grounded and not launched and air_phase in [AirPhase.GROUNDED, AirPhase.LANDING] and not has_roll_pose()
	var touching_down := grounded and air_phase in [AirPhase.TAKEOFF, AirPhase.FALLING] and _inertial_landing
	var first_step := touching_down and _directional_jump and (driven or movable_floor)
	var recovering_stride := first_step or (grounded and _directional_jump and moving_landing)
	if walking_off:
		_fall_transition.capture_outgoing()
	elif launched:
		_fall_transition.reset()
	elif grounded and not touching_down:
		_fall_transition.remember_pose(delta)
	var vertical_speed := velocity.y
	velocity.y = 0.0
	var speed := velocity.length()
	if _blocked_roll_recovery:
		_blocked_roll_recovery = grounded and speed < 0.10 and (_roll_recovery_left > 0.0 or is_stopping())
		driven = driven and not _blocked_roll_recovery
	# Keep sprint facing while the sprint control is held. Releasing it
	# allows the idle turn to align the next stride with the view.
	if grounded and (driven or velocity_facing):
		_hold_sprint_facing = wants_sprint and velocity_facing
	elif not wants_sprint or absf(angle_difference(_previous_view, view_heading)) > 0.0001:
		_hold_sprint_facing = false
	var previous_heading := heading
	_update_facing(delta, speed, view_heading, travel_heading, velocity_facing, driven, grounded, base_yaw)
	ground_turn_rate = absf(angle_difference(previous_heading + base_yaw, heading)) / delta if grounded else 0.0
	jog_look_yaw = angle_difference(heading, travel_heading if velocity_facing else view_heading)
	# Model +Z is forward and -X is right. The ALS grounded lean has a 0.2 s half-life.
	var local_accel := Basis(Vector3.UP, -heading) * normalized_accel
	if grounded:
		_air_lean = _air_lean.lerp(Vector2(-local_accel.x, local_accel.z), 1.0 - pow(0.5, delta / 0.2))
	sprint_bank = lerpf(sprint_bank, -local_accel.x if grounded else 0.0, 1.0 - pow(0.5, delta / 0.2))
	set("parameters/sprint_lean/add_amount", sprint_bank * (1.0 - mantle_sprint_ik))
	set("parameters/ground_lean/blend_position", _air_lean)
	if _roll_recovery_left > 0.0 and driven and _roll_stride_time < 0.0:
		_roll_stride_time = 0.0
	if is_exiting_mantle() and sprinting_gait and _mantle_sprint_from < 0.0:
		_mantle_sprint_from = 0.0
	var waiting_for_mantle_blend := _mantle_sprint_from >= 0.0 and traversal_time < _mantle_blend_start
	var ordinary_ground := (grounded and air_phase == AirPhase.GROUNDED and not is_exiting_mantle()
			and _mantle_sprint_from < 0.0 and _roll_stride_time < 0.0)
	if _mantle_sprint_from >= 0.0:
		sprint_amount = _mantle_sprint_from if waiting_for_mantle_blend else _update_mantle_sprint(
				delta, sprint_amount, grounded and sprinting_gait, local_accel.z)
	elif _roll_stride_time >= 0.0:
		sprint_amount = _update_roll_stride(delta, sprint_amount, grounded and sprinting_gait, local_accel.z)
	elif ordinary_ground:
		var sprinting := sprinting_gait and driven
		sprint_amount = _blend_sprint(delta, sprinting)
		_update_standing_sprint_acceleration(delta, sprinting, local_accel.z)
	elif not grounded:
		_sprint_time = 0.0
		_sprint_target = false
		_sprint_acceleration = 0.0
	_weight("sprint_push", clampf(_sprint_acceleration, 0.0, 1.0))
	# The Movement sync group resumes its support marker on landing. A jump
	# from rest enters the opening stride when it first reaches the floor.
	var standing_impact := touching_down and not movable_floor
	standing_impact = standing_impact or (_inertial_landing and not moving_landing and air_phase == AirPhase.LANDING)
	# The landing curve brings a sprint back through the running pose on impact.
	if moving_landing:
		sprint_amount *= 1.0 - clampf(float(curves.get_meta("SprintBlock")), 0.0, 1.0)
	var idle_roll_exit := _roll_recovery_left > 0.0 and not driven
	var advancing := grounded and speed > 0.0 and (driven or not standing_impact) and not idle_roll_exit
	var opening := not _stride_direction_active
	var prior_direction := _direction
	if not grounded or not driven or _stride_entry >= 1.0:
		turn_entry_ik = move_toward(turn_entry_ik, 0.0, delta / STOP_BLEND_TIME)
	if not advancing:
		_stride_inputs.clear()
	if grounded:
		_update_stride_direction(delta, velocity, speed, view_heading, velocity_facing, first_step, driven)
		if ordinary_ground:
			# Only the forward direction contributes the sprint cycle. The
			# lateral run samples still contribute PoseGait through a corner.
			sprint_amount *= _velocity_blend.x / maxf(_velocity_blend.dot(Vector4.ONE), 0.00001)
		if advancing:
			if _traversal_resume_phase >= 0.0:
				phase = _traversal_resume_phase
				opening = false
				_traversal_resume_phase = -1.0
			if not waiting_for_mantle_blend:
				_advance_stride(delta, speed, sprint_amount, running_gait, opening)
		if opening and advancing and driven and is_zero_approx(_stride_weight) and not crouched and air_phase == AirPhase.GROUNDED:
			opening_support = 0 if phase < 0.5 else 1
			turn_entry_ik = float(velocity_facing and absf(angle_difference(heading, travel_heading)) > TURN_THRESHOLD)
		_seek_stride_cycles()
	_idle_time = fposmod(_idle_time + delta, player.get_animation(&"idle").length)
	_seek("idle", _idle_time)
	_seek("rifle_stance", rifle_stance_time)
	var stance_weight := smoothstep(0.0, 0.12, rifle_stance_time) * (1.0 - smoothstep(1.76, 2.0, rifle_stance_time))
	_weight("rifle_idle", stance_weight)
	_seek("pistol_stance", pistol_stance_time)
	_weight("pistol_idle", pistol_stance_weight)
	_weight("gaits", running_blend)
	_weight("fast", sprint_amount)
	# ALS eases into Move over 0.2 s and stays there through a driven reversal.
	var moving_under_input := grounded and driven and not is_zero_approx(speed)
	var stride_target := 1.0 if moving_under_input else smoothstep(0.02, 0.72, speed)
	if idle_roll_exit or (is_stopping() and _quick_stop_rate > 0.0 and not driven):
		stride_target = 0.0
	if _standing_stop_time >= 0.0 and driven and is_stopping():
		_stride_entry = 0.0
	# At a crawl the first weight transfer takes longer as the body travels less.
	var entry_rate := minf(speed / 0.10, 1.0) if moving_under_input else 1.0
	_stride_entry = move_toward(_stride_entry, stride_target, entry_rate * delta / MOVE_BLEND_TIME)
	if is_exiting_mantle() and driven and advancing:
		# The mantle slot supplies the transition into the moving gait.
		_stride_entry = 1.0
	_stride_weight = smoothstep(0.0, 1.0, _stride_entry)
	_update_stop(delta, grounded, driven)
	_update_run_detail(delta, grounded, running_gait)
	# Only the six opposite-direction hip transitions emit ActivatePivot.
	# Unreal delivers the notify after the graph update and consumes it on the next one.
	if not opening and advancing and prior_direction != _direction:
		var fore_aft := prior_direction in [Direction.FORWARD, Direction.BACKWARD]
		if fore_aft == (_direction in [Direction.FORWARD, Direction.BACKWARD]):
			_run_detail.notify_reversal(speed)
	_weight("ground", _stride_weight)
	var crouch_stride := inverse_lerp(STRIDE_WALK.sample(0.0), 1.0, STRIDE_WALK.sample(speed))
	if crouched and not driven:
		# Carry the last stride into the plant as the capsule brakes.
		var previous: float = get("parameters/crouch_stride/blend_amount")
		crouch_stride = lerpf(previous, crouch_stride, 1.0 - exp(-10.0 * delta))
	_weight("crouch_stride", crouch_stride)
	_weight("crouch_walk", _stride_weight)
	_weight("stance", crouch_weight)
	_seek("lower_stance", _stance_progress * player.get_animation(&"stand_to_crouch").length)
	_weight("stance_transition", 4.0 * crouch_weight * (1.0 - crouch_weight) * (1.0 - _stride_weight))
	_weight("action", 0.0 if _additive_action else action_weight)
	set("parameters/adjust_overlay/add_amount", action_weight if _additive_action else 0.0)
	_update_air(delta, grounded, launched, vertical_speed, landing_proximity, speed, driven, velocity, movable_floor)
	# The previous pose's RotationYawOffset drives view-relative facing. ALS
	# eases this curve in over the ground start and the 0.1 s landing transition.
	var move_amount := _stride_weight
	if recovering_stride and moving_landing:
		var t := clampf(_landing_time / (_moving_land_rate * LAND_BLEND_TIME), 0.0, 1.0)
		move_amount *= t * t * t * (t * (6.0 * t - 15.0) + 10.0)
	_stride_yaw_offset *= move_amount if grounded else 0.0
	recovery_lean_weight = stride_ik_weight * (1.0 - sprint_amount) if recovering_stride else 0.0
	if grounded and driven and _mantle_sprint_from >= 0.0:
		recovery_lean_weight = mantle_sprint_ik
	elif grounded and driven and _roll_stride_time >= 0.0:
		recovery_lean_weight = (1.0 - sprint_amount) * (1.0 - smoothstep(0.3, ROLL_TO_STANDING_TIME, _roll_stride_time))
	set("parameters/recovery_lean/add_amount", recovery_lean_weight)
	# CR_Als scales the foot IK root in the horizontal plane as PoseMoving enters.
	diagonal_foot_scale = 1.0
	if recovering_stride and moving_landing:
		var diagonal := 1.0 - absf(2.0 * (_velocity_blend.x + _velocity_blend.y) - 1.0)
		diagonal_foot_scale += 0.4 * diagonal * move_amount
	if _standing_up_time >= 0.0:
		_standing_up_time += delta * 1.2
		_seek("standing_up", _standing_up_time)
		if driven or not grounded or _standing_up_time >= player.get_animation(&"crouch_to_stand").length:
			_standing_up_weight = move_toward(_standing_up_weight, 0.0, delta / 0.20)
		if _standing_up_weight <= 0.0:
			_standing_up_time = -1.0
	_weight("get_up_recovery", _standing_up_weight)
	# The ALS grounded Roll state samples frame 45 beneath the fading montage.
	_roll_recovery_left = maxf(0.0, _roll_recovery_left - delta) if grounded else 0.0
	if _roll_recovery_left == 0.0:
		_traversal_resume_phase = -1.0
	_weight("roll_recovery", smoothstep(0.0, ROLL_TO_STANDING_TIME, _roll_recovery_left))
	if _roll_recovery_left > 0.0:
		_seek("roll_end", player.get_animation(&"roll").length)
	if traversal_time >= _mantle_blend_start:
		_traversal_weight = move_toward(_traversal_weight, 0.0, delta / _traversal_exit_duration)
	_weight("traversal_pose", smoothstep(0.0, 1.0, _traversal_weight))
	if _traversal_weight > 0.0:
		traversal_time += delta * _traversal_exit_play_rate
		_seek("traversal", traversal_time)
	model.position = model.position.move_toward(Vector3.ZERO, delta * 3.5)
	advance(0)
	_run_detail.apply_transition(delta)
	if walking_off or touching_down:
		_fall_transition.begin(FALL_BLEND_TIME if walking_off else LAND_BLEND_TIME)
	_fall_transition.advance(delta, 1.0 if _inertial_landing and grounded else _flight_weight)
	if not grounded:
		_fall_transition.remember_evaluated_pose(delta)
	_update_contacts(speed, sprint_amount, grounded, driven)
	if _blocked_roll_recovery and _traversal_weight > 0.0:
		# At blend-out the right foot is already down. A_Als_Roll locks
		# the left foot between frames 35 and 36 as it finishes the tuck.
		contacts.x *= clampf(traversal_time * 30.0 - 35.0, 0.0, 1.0)
	if _standing_up_weight > 0.0:
		var get_up_locks := Vector2(curves.get_meta("FootLeftLock"), curves.get_meta("FootRightLock"))
		contacts = contacts.lerp(get_up_locks.clamp(Vector2.ZERO, Vector2.ONE), _standing_up_weight)
	# Capture anchors from the recovered stance or stride, after the landing pose fades.
	contacts *= 1.0 - smoothstep(0.0, 0.06, maxf(_landing_weight, _flight_weight))
	var was_moving_smooth := moving_smooth
	moving_smooth = grounded and ((driven and speed >= 0.01) or speed > STOP_SPEED)
	if moving_smooth and not was_moving_smooth:
		_moving_lock_source = foot_locks
		_moving_lock_time = 0.0
	if moving_smooth and not is_stopping():
		# The ground graph blends the outgoing locks to zero over the Move
		# transition, even when a new command interrupts a partly blended stop.
		_moving_lock_time = minf(_moving_lock_time + delta, MOVE_BLEND_TIME)
		var source_weight := 1.0 - smoothstep(0.0, MOVE_BLEND_TIME, _moving_lock_time)
		var curve_locks := Vector2(curves.get_meta("FootLeftLock"), curves.get_meta("FootRightLock"))
		foot_locks = (_moving_lock_source * source_weight + curve_locks).clamp(Vector2.ZERO, Vector2.ONE)
	else:
		var lateral := _velocity_blend.z + _velocity_blend.w
		var strafe_weight := smoothstep(0.0, 0.5, lateral) * _stride_weight * (1.0 - action_weight)
		foot_locks = contacts if is_stopping() else contacts * (1.0 - strafe_weight)
		if turn_entry_ik > 0.0 and not is_stopping():
			foot_locks = foot_locks.lerp(Vector2.ONE * (1.0 - _stride_weight), turn_entry_ik)
	if rifle_stance_time > 0.0 and not crouched and grounded and not driven and speed < 0.1 and (action == &"" or _is_adjusting_foot()):
		# Only unlock the ankle taking a step during the rifle stance transition.
		var stepping_out := rifle_stance_time > 1.0
		var time := rifle_stance_time - 1.0 if stepping_out else rifle_stance_time
		var left_end := 0.38 if stepping_out else 0.32
		var right_end := 0.74 if stepping_out else 0.66
		if time > 0.03 and time < left_end:
			foot_locks.x = 0.0
		if time >= left_end and time < right_end:
			foot_locks.y = 0.0
	if pistol_stance_weight > 0.0 and not crouched and grounded and not driven and speed < 0.1:
		# Each pistol stance steps with a different foot first. Read the captured
		# ankle motion while its standing transition is actually advancing.
		for i in _pistol_ankles.size():
			var track := _pistol_ankles[i]
			var before := _pistol_feet.position_track_interpolate(track, _previous_pistol_time)
			var after := _pistol_feet.position_track_interpolate(track, pistol_stance_time)
			if pistol_stance_weight < 1.0 or before.distance_squared_to(after) > 0.000001:
				foot_locks[i] = 0.0
	_previous_pistol_time = pistol_stance_time
	if _stance_progress > 0.0 and _stance_progress < 1.0:
		foot_locks *= 1.0 - sin(PI * _stance_progress)
	if recovering_stride and moving_landing and not is_stopping():
		# The moving Land follows the sampled IK goals while the gait is taking over.
		foot_locks *= 1.0 - stride_ik_weight
	previous_speed = speed
	has_movement_input = driven

func _update_air(delta: float, grounded: bool, launched: bool, vertical_speed: float,
		proximity: float, speed: float, driven: bool, planar_velocity: Vector3, movable_floor: bool) -> void:
	if not grounded:
		moving_landing = false
		_moving_land_weight = move_toward(_moving_land_weight, 0.0, delta / LAND_BLEND_TIME)
		var entering_fall := air_phase != AirPhase.FALLING
		var run_weight := clampf(inverse_lerp(2.0, 5.0, speed), 0.0, 1.0)
		if launched:
			# The ALS jump entry conduit uses the sign even between firm sole contacts.
			var left := float(curves.get_meta("FootPlanted")) <= 0.0
			if float(curves.get_meta("PoseGait")) > 2.5:
				# Sprint supplies contact markers instead of the walk/run FootPlanted curve.
				left = phase < 0.5 if is_equal_approx(contacts.x, contacts.y) else contacts.x > contacts.y
			var foot := "left" if left else "right"
			var walk := graph.get_node("takeoff_clip") as AnimationNodeAnimation
			var run := graph.get_node("takeoff_run_clip") as AnimationNodeAnimation
			walk.animation = "jump_walk_" + foot
			run.animation = "jump_run_" + foot
			# The paired ALS clips have the same duration and share the dominant clip's start time.
			_takeoff_run_weight = run_weight
			_takeoff_length = player.get_animation(walk.animation).length
			_takeoff_time = WALK_JUMP_START_TIME if run_weight <= 0.5 else 0.0
			_takeoff_rate = lerpf(1.2, 1.5, clampf(speed / 6.0, 0.0, 1.0))
			air_phase = AirPhase.TAKEOFF
			_air_time = 0.0
			_directional_jump = false
			_prediction_weight = 0.0
			_fall_mix = 0.0
		elif air_phase == AirPhase.GROUNDED or air_phase == AirPhase.LANDING:
			air_phase = AirPhase.FALLING
			_directional_jump = false
			_air_time = 0.0
			_fall_mix = 1.0
			_flight_weight = 1.0
		# The authored jump includes the descent. ALS can land directly from it.
		elif air_phase == AirPhase.TAKEOFF and vertical_speed <= 0.0 and _takeoff_time >= _takeoff_length:
			air_phase = AirPhase.FALLING
		_air_time += delta
		_takeoff_time = minf(_takeoff_time + delta * _takeoff_rate, _takeoff_length)
		_takeoff_run_weight = lerpf(_takeoff_run_weight, run_weight, minf(5.0 * delta, 1.0))
		_weight("takeoff_gait", _takeoff_run_weight)
		_seek("takeoff", _takeoff_time)
		_seek("takeoff_run", _takeoff_time)
		_fall_mix = move_toward(_fall_mix, float(air_phase == AirPhase.FALLING), delta * 5.5)
		_flight_weight = move_toward(_flight_weight, 1.0, delta * 10.0)
		_landing_weight = move_toward(_landing_weight, 0.0, delta * 12.0)
		# Both ALS air states layer this pose in character space, independently of facing.
		var local := Basis(Vector3.UP, -heading) * planar_velocity
		var target := Vector2(-local.x, local.z) * (AIR_LEAN.sample(vertical_speed) / 3.5)
		_air_lean = _air_lean.lerp(target, 1.0 - pow(0.5, delta / 0.2))
		set("parameters/air_lean/blend_position", _air_lean)
		if air_phase == AirPhase.TAKEOFF and (driven or speed > 0.10):
			_directional_jump = true
		if air_phase == AirPhase.FALLING:
			_sample_fall(delta, vertical_speed, entering_fall)
		var anticipate := air_phase == AirPhase.FALLING or _directional_jump
		_inertial_landing = anticipate and _air_time > LAND_BLEND_TIME
		if anticipate:
			_sample_predicted_landing(delta, vertical_speed, proximity, entering_fall and not _directional_jump)
	else:
		_update_landing(delta, speed, driven, movable_floor, -vertical_speed)
	set("parameters/moving_impact/add_amount", _moving_land_weight)
	_weight("flight", _fall_mix)
	_weight("predicted_landing", _prediction_weight)
	_weight("air", smoothstep(0.0, 1.0, _flight_weight))
	_weight("landing", _landing_weight)

func _sample_fall(delta: float, vertical_speed: float, entering: bool) -> void:
	var normal := -vertical_speed / 10.0
	var flail := inverse_lerp(-5.0, -30.0, vertical_speed)
	if entering:
		_fall_time = 0.0
		_normal_fall_weight = normal
		_flail_weight = flail
	else:
		var blend := minf(5.0 * delta, 1.0)
		_normal_fall_weight = lerpf(_normal_fall_weight, normal, blend)
		_flail_weight = lerpf(_flail_weight, flail, blend)
	_fall_time += delta
	for clip in ["fall", "fall_fast", "flail"]:
		_seek(clip, fposmod(_fall_time, player.get_animation(clip).length))
	_weight("fall_speed", clampf(_normal_fall_weight, 0.0, 1.0))
	_weight("flailing", clampf(_flail_weight, 0.0, 1.0))

func _sample_predicted_landing(delta: float, vertical_speed: float, proximity: float, entering: bool) -> void:
	# Blend the complete airborne pose, including its directional lean, toward frame zero of Land.
	var prediction := proximity * (1.0 - clampf(float(curves.get_meta("GroundPredictionBlock")), 0.0, 1.0))
	var rate := 20.0 if prediction > _prediction_weight else 5.0
	_prediction_weight = prediction if entering else lerpf(_prediction_weight, prediction, minf(rate * delta, 1.0))
	_weight("impact_speed", clampf(inverse_lerp(-10.0, -5.0, vertical_speed), 0.0, 1.0))

func _update_landing(delta: float, speed: float, driven: bool, movable_floor: bool, impact_speed: float) -> void:
	if air_phase == AirPhase.TAKEOFF or air_phase == AirPhase.FALLING:
		moving_landing = driven or (_inertial_landing and movable_floor)
		_stationary_mix = 0.0 if moving_landing else 1.0
		_landing_strength = clampf(remap(impact_speed, 0.0, 2.0, 0.25, 1.0), 0.25, 1.0)
		var heavy := clampf(remap(impact_speed, 7.5, 15.0, 0.0, 0.75), 0.0, 1.0)
		_weight("stride_impact", heavy)
		_weight("standing_impact", clampf(inverse_lerp(5.0, 10.0, impact_speed), 0.0, 1.0))
		# Both sequences follow the time of the dominant player in the ALS Land sync group.
		_moving_land_rate = HEAVY_LAND_RATE if heavy > 0.5 else LIGHT_LAND_RATE
		_landing_time = LAND_CONTACT_TIME if not _inertial_landing and not driven and speed > 0.15 else 0.0
		_landing_fade = 0.0
		air_phase = AirPhase.LANDING if _inertial_landing or air_phase == AirPhase.TAKEOFF else AirPhase.GROUNDED
	_flight_weight = 0.0 if _inertial_landing else move_toward(_flight_weight, 0.0, delta * 8.0)
	if air_phase != AirPhase.LANDING:
		moving_landing = false
		_moving_land_weight = 0.0
		_landing_weight = 0.0
		return

	# Rejoin a stride on fresh input at the current impact time. Releasing it never replays the landing.
	if _inertial_landing and (driven or is_turning() or speed >= 6.5):
		moving_landing = true
	if moving_landing:
		_stationary_mix = move_toward(_stationary_mix, 0.0, delta / 0.2)
		_landing_time += delta * (1.0 if _stationary_mix > 0.5 else _moving_land_rate)
		var fade_start := _land_length - MOVING_LAND_FADE
		_landing_fade = smoothstep(fade_start, fade_start + MOVING_LAND_FADE * _moving_land_rate, _landing_time)
		_moving_land_weight = _landing_strength * (1.0 - _landing_fade)
		var standing_fade := smoothstep(_land_length, _land_length + 0.8, _landing_time)
		_landing_weight = smoothstep(0.0, 1.0, _stationary_mix) * (1.0 - standing_fade)
	else:
		_moving_land_weight = 0.0
		_landing_time += delta
		if _inertial_landing:
			_landing_fade = smoothstep(_land_length, _land_length + 0.8, _landing_time)
			_landing_weight = 1.0 - _landing_fade
		else:
			var continuing := smoothstep(0.15, 2.0, speed) if driven else 0.0
			var fade := smoothstep(lerpf(0.32, 0.10, continuing), lerpf(0.82, 0.26, continuing), _landing_time)
			_landing_fade = maxf(_landing_fade, fade)
			var impact := smoothstep(0.0, LAND_BLEND_TIME, _landing_time) * (1.0 - _landing_fade)
			_landing_weight = move_toward(_landing_weight, impact, delta * 12.0)
	for impact in ["light", "heavy"]:
		_seek("land_" + impact, minf(_landing_time, _land_length))
		_seek("moving_land_" + impact, minf(_landing_time, _land_length))
	if _landing_fade >= 1.0 and _landing_weight <= 0.0:
		air_phase = AirPhase.GROUNDED
		_inertial_landing = false
		moving_landing = false

func _update_facing(delta: float, speed: float, view_heading: float, travel_heading: float, velocity_facing: bool, driven: bool,
		grounded: bool, base_yaw: float) -> void:
	if not velocity_facing:
		heading = angle_difference(0.0, heading + base_yaw)
		_smooth_yaw_target += base_yaw
		turn_start += base_yaw
	var yaw_error := angle_difference(heading, view_heading)
	var view_speed := absf(angle_difference(_previous_view, view_heading)) / delta
	if not grounded:
		# The ALS character uses Keep View Space Rotation for both third-person modes in air.
		_smooth_yaw_target = view_heading if aiming else view_heading + _air_view_offset
		heading = lerp_angle(heading, _smooth_yaw_target, 1.0 - pow(0.5, delta / 0.2))
	_previous_view = view_heading
	var stationary_aim := aiming and grounded and not driven and speed < 0.10
	var allow_view_turn := not aiming and not velocity_facing and not _hold_sprint_facing and _standing_up_time < 0.0
	if grounded and not driven and allow_view_turn and speed < 0.10 and absf(yaw_error) > TURN_THRESHOLD and view_speed < deg_to_rad(50):
		_turn_delay += delta
	else:
		_turn_delay = 0.0
	if driven or not grounded:
		_pending_stop = false
	elif has_movement_input:
		_pending_stop = _stride_weight > 0.0 and (not crouched or _stride_weight >= 0.99)
	# A fresh movement command can interrupt either a stop or a standing turn.
	var moving_in_view := grounded and driven and not velocity_facing
	if grounded and velocity_facing and speed >= 0.01:
		_velocity_yaw_target = travel_heading
	var moving_in_velocity := grounded and velocity_facing
	if moving_in_view or moving_in_velocity:
		var target := _velocity_yaw_target
		var rate := 800.0
		var half_life := 0.1
		if moving_in_view:
			# ALS reads the yaw offset from the previous animation update.
			_air_view_offset = 0.0 if aiming else -_stride_yaw_offset
			target = view_heading + _air_view_offset
			rate = 1000.0 if aiming else 500.0
		if not aiming and (driven or speed > 0.10):
			# MS_Als_Normal uses Responsive for standing velocity direction and Normal otherwise.
			if velocity_facing and not crouched:
				half_life = lerpf(0.10, 0.05, clampf(inverse_lerp(motor.walk_speed, motor.run_speed, speed), 0.0, 1.0))
			else:
				half_life = lerpf(0.15, 0.05, clampf(inverse_lerp(motor.run_speed, motor.sprint_speed, speed), 0.0, 1.0))
			half_life *= lerpf(1.0, 1.0 / 3.0, minf(view_speed / deg_to_rad(300.0), 1.0))
		_rotate_grounded(target, deg_to_rad(rate), half_life, delta)
	var turn_delay_limit := 0.75 * clampf(inverse_lerp(TURN_THRESHOLD, PI, absf(yaw_error)), 0.0, 1.0)
	if crouched:
		turn_delay_limit = lerpf(0.24, 0.08, absf(yaw_error) / PI)
	var can_start_stop := _stop_age < 0.0 or (crouched and _stop_interrupted)
	if _pending_stop and can_start_stop and speed <= STOP_SPEED and (not crouched or not has_movement_input):
		if not crouched and _stride_weight < 0.99:
			var angle := _ground_yaw_delta(heading, _velocity_yaw_target) if velocity_facing else 0.0
			_start_quick_stop(angle)
		else:
			_start_stop()
		_pending_stop = false
	elif _turn_delay > turn_delay_limit and action == &"" and action_weight <= 0.01:
		_start_turn(yaw_error)
	elif stationary_aim and absf(yaw_error) > AIM_PIVOT_THRESHOLD and action == &"" and action_weight <= 0.01:
		var prefix := "crouch_rotate_" if crouched else "rotate_"
		_start_action(prefix + ("left" if yaw_error > 0.0 else "right"))
		turn_track = _action_animation().find_track(ROOT_TRACK, Animation.TYPE_ROTATION_3D)
	var turning := is_turning()
	var aimed_pivot := _is_aimed_pivot()
	var standing_turn := turning and not _action_crouched
	var playing_action := grounded and not driven and action != &"" and _action_crouched == crouched and (not turning or allow_view_turn)
	if aimed_pivot and _action_crouched:
		playing_action = playing_action and aiming and yaw_error * (1.0 if action == &"crouch_rotate_left" else -1.0) >= -0.001
	if turning or (aimed_pivot and (_action_crouched or _overlay_stance_active() or _additive_action)):
		# Once interrupted, fade the lifted foot back to idle before another
		# turn can take over. Resuming its old root track would rewind the body.
		_turn_interrupted = _turn_interrupted or not playing_action
		playing_action = not _turn_interrupted
	var blend_rate := 1.0 / STOP_BLEND_TIME if standing_turn and playing_action else 8.0
	action_weight = move_toward(action_weight, float(playing_action), delta * blend_rate)
	if action != &"":
		var animation := _action_animation()
		var play_rate := 1.5 if _is_adjusting_foot() else 1.0
		var previous_time := action_time
		if standing_turn:
			play_rate = STANDING_TURN_RATE
		if aimed_pivot:
			play_rate = lerpf(1.15, 3.0, clampf(inverse_lerp(180.0, 460.0, rad_to_deg(view_speed)), 0.0, 1.0))
		if (not turning and not aimed_pivot) or playing_action:
			action_time = minf(action_time + delta * play_rate, animation.length)
		_seek("adjust" if _additive_action else "action", action_time)
		if standing_turn and playing_action:
			var nominal := PI if str(action).begins_with("turn_around") else PI * 0.5
			var yaw_speed := deg_to_rad(float(curves.get_meta("RotationYawSpeed")))
			heading = angle_difference(0.0, heading - yaw_speed * delta * play_rate * absf(turn_delta) / nominal)
		elif turning and playing_action:
			var root_rotation := animation.rotation_track_interpolate(turn_track, action_time)
			var authored_angle := _turn_root_start.angle_to(root_rotation)
			var nominal := PI if str(action).begins_with("turn_around") else PI * 0.5
			heading = wrapf(turn_start + turn_delta * clampf(authored_angle / nominal, 0.0, 1.0), -PI, PI)
		if aimed_pivot and playing_action:
			var root_before := animation.rotation_track_interpolate(turn_track, previous_time)
			var root_now := animation.rotation_track_interpolate(turn_track, action_time)
			if _action_crouched:
				heading = rotate_toward(heading, view_heading, root_before.angle_to(root_now))
			else:
				# Finish the standing step after aim release. Clipping its yaw to
				# the camera leaves the planted ankle behind the rifle stance.
				var yaw_step := (root_before.inverse() * root_now).get_euler().y
				heading = wrapf(heading + yaw_step * action_weight, -PI, PI)
		if action_time >= animation.length or (not playing_action and action_weight <= 0.0):
			action = &""
	if aiming:
		# ALS limits body/view separation to 70 degrees while aiming.
		var constrained := view_heading + clampf(angle_difference(view_heading, heading), -deg_to_rad(70), deg_to_rad(70))
		# Ease into the aiming constraint when the camera is already looking
		# across a turn. Both ankles may still be planted.
		heading = lerp_angle(heading, constrained, 1.0 - pow(0.5, delta / 0.1)) if stationary_aim else constrained
	if not velocity_facing:
		_velocity_yaw_target = heading
	if grounded and not moving_in_view:
		if not moving_in_velocity:
			_smooth_yaw_target = heading
		_air_view_offset = angle_difference(view_heading, heading)
	model.rotation.y = heading

func _ground_yaw_delta(from: float, to: float) -> float:
	var difference := angle_difference(from, to)
	# UE's negative yaw is positive Y rotation on the Godot rig.
	return difference + TAU if difference < -HALF_TURN_BIAS else difference

func _rotate_grounded(target: float, rate: float, half_life: float, delta: float) -> void:
	# ALS SetRotationExtraSmooth advances the target first, then damps actor yaw.
	var step := rate * delta
	var difference := _ground_yaw_delta(_smooth_yaw_target, target)
	_smooth_yaw_target = wrapf(_smooth_yaw_target + clampf(difference, -step, step), -PI, PI)
	var yaw_step := _ground_yaw_delta(heading, _smooth_yaw_target) * _damper_alpha(delta, half_life)
	# MoveComponent ignores zero-translation rotations within 0.0001 degrees.
	if absf(yaw_step) > deg_to_rad(0.0001):
		heading = angle_difference(0.0, heading + yaw_step)

func _damper_alpha(delta: float, half_life: float) -> float:
	# FMath::InvExpApprox used by the ALS dampers.
	var x := log(2.0) * delta / half_life
	return 1.0 - 1.0 / (1.0 + x * (1.00746054 + x * (0.45053901 + x * 0.25724632)))

func _update_stride_direction(delta: float, velocity: Vector3, speed: float, view_heading: float,
		velocity_facing: bool, first_step: bool, driven: bool) -> void:
	var alpha := _damper_alpha(delta, 0.1)
	if speed > 0.08 or (driven and not is_zero_approx(speed)):
		_stride_direction_active = true
		local_direction = Basis(Vector3.UP, -heading) * (velocity / speed)
		var x := local_direction.x
		var z := local_direction.z
		var target := Vector4(maxf(z, 0), maxf(-z, 0), maxf(x, 0), maxf(-x, 0)) / (absf(x) + absf(z))
		# ALS damps four independent weights. Opposite inputs can crossfade directly.
		_velocity_blend = target if first_step else _velocity_blend.lerp(target, alpha)
		var view_yaw := 0.0 if velocity_facing else angle_difference(atan2(velocity.x, velocity.z), view_heading)
		_update_hips(delta, view_yaw, first_step or _stride_weight <= 0.0)
		_stride_yaw_offset = _sample_stride_yaw(view_yaw)
	else:
		_velocity_blend = _velocity_blend.lerp(Vector4.ZERO, alpha)
		if _stride_weight <= 0.0 and _stride_direction_active:
			_reset_stride_direction()
	var longitudinal := _velocity_blend.x + _velocity_blend.y
	var lateral := _velocity_blend.z + _velocity_blend.w
	var total := maxf(0.00001, longitudinal + lateral)
	var backward := _velocity_blend.y / maxf(0.00001, longitudinal)
	for gait in ["walk", "run", "crouch"]:
		_weight(gait + "_longitudinal", backward)
		_weight(gait + "_left", _hip_blend.x)
		_weight(gait + "_right", _hip_blend.y)
		_weight(gait + "_lateral", _velocity_blend.w / maxf(0.00001, lateral))
		_weight(gait + "_direction", lateral / total)

func _blend_sprint(delta: float, sprinting: bool) -> float:
	# AB_Als_Standing uses a cubic 0.30 s exit and 0.20 s entry. A reversal
	# starts from the current weight and scales its duration by the distance left.
	if sprinting != _sprint_target:
		_sprint_blend_from = get("parameters/fast/blend_amount")
		_sprint_target = sprinting
		_sprint_progress = 0.0
	var target := float(sprinting)
	var duration := absf(target - _sprint_blend_from) * (0.20 if sprinting else 0.30)
	_sprint_progress = minf(1.0, _sprint_progress + delta / duration) if duration > 0.0 else 1.0
	return lerpf(_sprint_blend_from, target, smoothstep(0.0, 1.0, _sprint_progress))

func _update_mantle_sprint(delta: float, speed_blend: float, sprinting: bool, forward_accel: float) -> float:
	var blend := _blend_sprint(delta, sprinting)
	_update_standing_sprint_acceleration(delta, sprinting, forward_accel)
	if not is_exiting_mantle() and (not sprinting or _sprint_time >= 0.5) and _sprint_progress >= 1.0 and _sprint_acceleration < 0.005:
		_mantle_sprint_from = -1.0
		_sprint_acceleration = 0.0
		return speed_blend
	return blend

func _reset_run_detail() -> void:
	_run_detail.reset()
	set("parameters/run_detail/add_amount", 0.0)

func _update_run_detail(delta: float, grounded: bool, running: bool) -> void:
	var relevant := grounded and not crouched and _stride_weight > 0.0 and _roll_recovery_left <= 0.0 and not is_exiting_mantle()
	var fully_grounded := _flight_weight <= 0.0 and air_phase not in [AirPhase.TAKEOFF, AirPhase.FALLING]
	var grounded_weight := 1.0 - _flight_weight
	var run_pose := clampf(float(curves.get_meta("PoseGait")) / maxf(grounded_weight, 0.00001) - 1.0, 0.0, 1.0)
	_run_detail.update(delta, relevant, running, fully_grounded, crouch_weight > 0.0, run_pose)
	if _run_detail.weight > 0.0:
		var forward_back := _velocity_blend.x + _velocity_blend.y
		var left_right := _velocity_blend.z + _velocity_blend.w
		_weight("accel_longitudinal", _velocity_blend.y / maxf(forward_back, 0.00001))
		_weight("accel_lateral", _velocity_blend.w / maxf(left_right, 0.00001))
		_weight("accel_direction", left_right / maxf(forward_back + left_right, 0.00001))
		for direction in ACCELERATION_DIRECTIONS:
			_seek("accel_" + direction, minf(_run_detail.time, 1.0))
	set("parameters/run_detail/add_amount", _run_detail.weight)

func _update_standing_sprint_acceleration(delta: float, sprinting: bool, forward_accel: float) -> void:
	_sprint_time = _sprint_time + delta if sprinting else 0.0
	_update_sprint_acceleration(delta, forward_accel if sprinting and _sprint_time < 0.5 else 0.0)

func _update_sprint_acceleration(delta: float, forward_accel: float) -> void:
	var push := maxf(0.0, forward_accel) / 0.25
	var rate := 20.0 if push > _sprint_acceleration else 4.0
	_sprint_acceleration = lerpf(_sprint_acceleration, push, minf(1.0, delta * rate))

func _update_roll_stride(delta: float, sprint_amount: float, sprinting: bool, forward_accel: float) -> float:
	_roll_stride_time += delta
	# The ALS sprint graph crosses to the sprint gait in 0.1 s. Its first
	# acceleration cycle shares the normal sprint's left/right foot markers.
	_roll_sprint_entry = move_toward(_roll_sprint_entry, float(sprinting), delta / 0.1)
	_update_sprint_acceleration(delta, forward_accel if sprinting and _roll_stride_time < ROLL_TO_STANDING_TIME else 0.0)
	if _roll_stride_time >= ROLL_TO_STANDING_TIME and _sprint_acceleration < 0.005:
		_roll_stride_time = -1.0
		_sprint_acceleration = 0.0
		return sprint_amount
	return smoothstep(0.0, 1.0, _roll_sprint_entry)

func _advance_stride(delta: float, speed: float, sprint_amount: float, running: bool, opening: bool) -> void:
	# RefreshStandingMovement reads the preceding pose's gait to set the clock.
	var previous_run := clampf(float(curves.get_meta("PoseGait")) - 1.0, 0.0, 1.0)
	if air_phase == AirPhase.FALLING and not _directional_jump:
		# A ledge drop resumes the stride that was active on departure.
		previous_run = running_blend
	var stride := lerpf(STRIDE_WALK.sample(speed), STRIDE_RUN.sample(speed), previous_run)
	var inputs := _filter_stride_inputs(delta, stride, float(running))
	running_blend = inputs.y

	# The two triangles in BS_Als_WalkRun share the full-walk to short-run edge.
	var full_walk := minf(inputs.x / maxf(1.0 - inputs.y, 0.00001), 1.0)
	var full_run := maxf(0.0, inputs.x + inputs.y - 1.0) / maxf(inputs.y, 0.00001)
	_weight("walk_stride", full_walk)
	_weight("run_stride", full_run)
	var lateral := _velocity_blend.z + _velocity_blend.w
	var left := _velocity_blend.z * (1.0 - _hip_blend.x) + _velocity_blend.w * _hip_blend.y
	var short_pose := Vector2(left, lateral - left) / maxf(0.00001, _velocity_blend.dot(Vector4.ONE))
	for gait in ["walk", "run"]:
		set("parameters/" + gait + "_short/blend_position", short_pose)

	var push_leads := sprint_amount >= 0.5 and _sprint_acceleration > 0.5
	var weights: Array[float] = [_velocity_blend.z * _hip_blend.x, _velocity_blend.y,
			_velocity_blend.z * (1.0 - _hip_blend.x), _velocity_blend.w * (1.0 - _hip_blend.y),
			_velocity_blend.w * _hip_blend.y, _velocity_blend.x]
	var leader := 0
	for i in range(1, weights.size()):
		if weights[i] > weights[leader] + 0.0001:
			leader = i
	var direction: String = STRIDE_LEADERS[leader]
	var cycle := cycles[&"sprint_acceleration"] if push_leads else _stride_cycle(sprint_amount, full_walk, full_run, direction)
	var play_rate := clampf(speed * lerpf(1.0 / 1.5, 1.0 / 3.5, previous_run) / stride, 0.0, 3.0)
	if crouched:
		play_rate = minf(speed / (ANIMATED_CROUCH_SPEED * STRIDE_WALK.sample(speed)), 2.0)
	# Crouching sequence players start at zero. Standing walk/run blend
	# spaces start at 20%. Each resumes its own marker after a stop.
	var entry_time := 0.0 if crouched else cycle.x * 0.2
	var time := entry_time if opening else _cycle_time(cycle, phase)
	var saved_phases := _crouch_phases if crouched else _walk_run_phases
	if opening and sprint_amount < 0.5 and saved_phases.has(direction):
		time = _cycle_time(cycle, saved_phases[direction])
	var sprint_rate_weight := sprint_amount
	if air_phase == AirPhase.GROUNDED or _roll_stride_time >= 0.0 or _mantle_sprint_from >= 0.0:
		sprint_rate_weight = clampf(float(curves.get_meta("PoseGait")) - 2.0, 0.0, 1.0)
	play_rate = lerpf(play_rate, speed / 6.0, sprint_rate_weight)
	if push_leads:
		play_rate /= 0.833333 # PlayRateBasis of the accelerating sync-group leader.
	phase = _marker_phase(cycle, time + delta * play_rate)
	if sprint_amount < 1.0:
		var minimum_weight := 0.00001 * _velocity_blend.dot(Vector4.ONE)
		for i in weights.size():
			if weights[i] > minimum_weight:
				saved_phases[STRIDE_LEADERS[i]] = phase

func _filter_stride_inputs(delta: float, stride: float, gait: float) -> Vector2:
	# UE's cubic blend-space filter weights recent samples over 0.2 s for stride and 0.4 s for gait.
	_stride_inputs.push_front(Vector3(stride, gait, 0.0))
	var result := Vector2(stride, gait)
	var total := Vector2.ONE
	for i in range(1, _stride_inputs.size()):
		var sample := _stride_inputs[i]
		sample.z += delta
		if sample.z >= 0.4:
			_stride_inputs.resize(i)
			break
		_stride_inputs[i] = sample
		var weights := Vector2(maxf(0.0, 1.0 - pow(sample.z / 0.2, 3)), 1.0 - pow(sample.z / 0.4, 3))
		result += Vector2(sample.x, sample.y) * weights
		total += weights
	return result / total

func _seek_stride_cycles() -> void:
	for node in cycles:
		_seek(node, _cycle_time(cycles[node], phase))

func _cycle_time(cycle: Vector3, marker: float) -> float:
	var left_to_right := fposmod(cycle.z - cycle.y, cycle.x)
	var time := cycle.y + minf(marker, 0.5) * 2.0 * left_to_right
	time += maxf(marker - 0.5, 0.0) * 2.0 * (cycle.x - left_to_right)
	return fposmod(time, cycle.x)

func _marker_phase(cycle: Vector3, time: float) -> float:
	var left_to_right := fposmod(cycle.z - cycle.y, cycle.x)
	var elapsed := fposmod(time - cycle.y, cycle.x)
	if elapsed < left_to_right:
		return 0.5 * elapsed / left_to_right
	return 0.5 + 0.5 * (elapsed - left_to_right) / (cycle.x - left_to_right)

func _stride_cycle(sprint_amount: float, full_walk: float, full_run: float, direction: String) -> Vector3:
	if sprint_amount > 0.5:
		return cycles[&"sprint"]
	if crouched:
		return cycles["crouch_" + direction]
	var walk_leader := (1.0 - running_blend) * maxf(full_walk, 1.0 - full_walk)
	var run_leads := running_blend * maxf(full_run, 1.0 - full_run) > walk_leader
	var gait := "run_" if run_leads else "walk_"
	if (full_run if run_leads else full_walk) < 0.5:
		# The compact poses share the forward or lateral clip's markers, including on backward steps.
		match direction:
			"left_forward", "right_backward":
				direction = "left_forward"
			"right_forward", "left_backward":
				direction = "right_forward"
			_:
				direction = "forward"
	return cycles[gait + direction]

func _update_hips(delta: float, view_yaw: float, initializing := false) -> void:
	var next := Direction.FORWARD
	if absf(view_yaw) > deg_to_rad(115.0):
		next = Direction.BACKWARD
	elif absf(view_yaw) > deg_to_rad(75.0):
		next = Direction.RIGHT if view_yaw > 0.0 else Direction.LEFT
	if initializing:
		_set_hip_transition(next, false, 0.0)
		_hip_blend = _variant_target
	elif next != _direction:
		var was_lateral := _direction == Direction.LEFT or _direction == Direction.RIGHT
		var is_lateral := next == Direction.LEFT or next == Direction.RIGHT
		# A side reversal keeps the current hip orientation as the other foot takes the lead.
		var trailing := is_lateral and (_direction == Direction.BACKWARD or (was_lateral and not _trailing_hip))
		_set_hip_transition(next, trailing, 0.5 if was_lateral == is_lateral else 0.7)
	elif _trailing_hip and _variant_time >= _variant_duration and float(curves.get_meta("FeetCrossing")) <= 0.0:
		_set_hip_transition(next, false, HIP_SETTLE_TIME)
	if _variant_time < _variant_duration:
		_variant_time = minf(_variant_time + delta, _variant_duration)
		var source := _variant_start
		if _via_duration > 0.0:
			source = source.lerp(_variant_via, _hip_transition_weight(_via_duration))
		_hip_blend = source.lerp(_variant_target, _hip_transition_weight(_variant_duration))

func _hip_transition_weight(duration: float) -> float:
	var t := minf(_variant_time / duration, 1.0)
	if duration == HIP_SETTLE_TIME:
		return 2.0 * t * t if t < 0.5 else 1.0 - 2.0 * (1.0 - t) * (1.0 - t)
	return smoothstep(0.0, 1.0, t)

func _sample_stride_yaw(view_yaw: float) -> float:
	var degrees := rad_to_deg(view_yaw)
	var longitudinal := YAW_FORWARD_BACKWARD.sample(degrees)
	# The two side curves mirror one another. Their input is travel relative to camera,
	# even while the stride clips themselves blend relative to the turning body.
	var left := -YAW_RIGHT.sample(-degrees)
	var right := YAW_RIGHT.sample(degrees)
	return deg_to_rad(longitudinal + (left - longitudinal) * _hip_blend.z + (right - longitudinal) * _hip_blend.w)

func _set_hip_transition(next: Direction, trailing: bool, duration: float) -> void:
	_via_duration = 0.0
	if _direction == Direction.LEFT or _direction == Direction.RIGHT:
		# ALS can take two edges on the same tick. On a side-forward to backward
		# turn, the side-backward pose contributes while the backward state fades in.
		if (next == Direction.BACKWARD and not _trailing_hip) or (next == Direction.FORWARD and _trailing_hip):
			_variant_via = _hip_pose(_direction, not _trailing_hip)
			_via_duration = HIP_SETTLE_TIME if _direction == Direction.RIGHT and _trailing_hip else 0.7
	_direction = next
	_trailing_hip = trailing
	_variant_start = _hip_blend
	_variant_time = 0.0
	_variant_duration = duration
	_variant_target = _hip_pose(next, trailing)

func _hip_pose(direction: Direction, trailing: bool) -> Vector4:
	if direction == Direction.FORWARD:
		return Vector4.ZERO
	if direction == Direction.BACKWARD:
		return Vector4(1, 1, 0, 0)
	var left_backward := (direction == Direction.RIGHT) != trailing
	return Vector4(float(left_backward), float(not left_backward),
			float(direction == Direction.LEFT), float(direction == Direction.RIGHT))

func _reset_stride_direction() -> void:
	local_direction = Vector3.BACK
	_stride_direction_active = false
	_hip_blend = Vector4.ZERO
	_stride_yaw_offset = 0.0
	_set_hip_transition(Direction.FORWARD, false, 0.0)

func is_stopping() -> bool:
	return _stop_age >= 0.0 and not _stop_interrupted

func uses_previous_stop_locks() -> bool:
	return _stop_age >= 0.0 and _quick_stop_rate == 0.0

func is_standing_up() -> bool:
	return _standing_up_time >= 0.0

func _start_quick_stop(angle: float) -> void:
	_standing_stop_time = -1.0
	# The roll recovery and the right quick stop share Stand_Transition_Right.
	_stop_side = 0 if angle < 0.0 else 1 # The other foot steps first.
	_stop_clip.animation = &"roll_step_overlay" if _stop_side == 0 else &"quick_step_left_overlay"
	_quick_stop_rate = lerpf(1.75, 3.0, minf(absf(angle) / PI, 1.0))
	_stop_age = 0.0
	_stop_interrupted = false
	_stop_stride_weight = _stride_weight
	_needs_plant = false

func _start_stop() -> void:
	_standing_stop_time = -1.0 if crouched else 0.0
	_quick_stop_rate = 0.0
	var plant := float(curves.get_meta("FootPlanted"))
	_stop_side = 0 if plant <= 0.0 else 1
	_needs_plant = plant > -0.5 and plant <= 0.5
	_stop_age = 0.0
	_stop_interrupted = false
	_stop_stride_weight = _stride_weight
	_stop_clip.animation = &"stop_overlay_left" if _stop_side == 0 else &"stop_overlay_right"
	if crouched:
		# In both lateral directions ALS releases the right foot first.
		_stop_clip.animation = &"crouch_stop_overlay"
		_needs_plant = false
	elif _needs_plant:
		for node in ["longitudinal", "left", "right", "lateral", "direction"]:
			_weight("plant_" + node, get("parameters/walk_" + node + "/blend_amount"))
		for i in DIRECTIONS.size():
			_seek("plant_" + str(DIRECTIONS[i]), float(PLANT_FRAMES[_stop_side][i]) / 30.0)
		for i in 2:
			var side := "_l" if i == 0 else "_r"
			for bone in ["thigh", "calf", "calf_twist_01", "foot", "ball", "thigh_twist_01", "ik_foot", "VB foot"]:
				_plant_filter.set_filter_path(NodePath("ALS/Skeleton3D:" + bone + side), i == _stop_side)

func _update_stop(delta: float, grounded: bool, driven: bool) -> void:
	var plant_weight := 0.0
	var foot_settle: float = get("parameters/crouch_foot_settle/blend_amount")
	foot_settle = move_toward(foot_settle, 0.0, delta / STOP_BLEND_TIME)
	stop_settle = Vector2.ZERO
	if _stop_age >= 0.0:
		_stop_age += delta
		var length := player.get_animation(_stop_clip.animation).length
		var crouch_stop := _stop_clip.animation == &"crouch_stop_overlay"
		var start := 0.20 if crouch_stop or _stop_clip.animation == &"roll_step_overlay" else STOP_START_TIME
		var quick := _quick_stop_rate > 0.0
		var rate := _quick_stop_rate if quick else STOP_PLAY_RATE
		if quick:
			start = 0.30
		var time := minf(start + maxf(_stop_age - delta, 0.0) * rate, length)
		var remaining := (length - start) / rate + STOP_BLEND_TIME - _stop_age
		_stop_interrupted = _stop_interrupted or crouch_stop != crouched or not grounded or driven or is_turning() or _is_aimed_pivot()
		var continuing := not _stop_interrupted
		if continuing and not crouch_stop:
			# Bring each sole to its idle contact on the downswing. The stepping
			# foot lands at 0.8 s in the clip, the original support foot at 1.333 s.
			stop_settle[1 - _stop_side] = smoothstep(0.60, 0.80, time)
			stop_settle[_stop_side] = smoothstep(1.13, 4.0 / 3.0, time)
			# Hand off on the final plant. The standing clips hold their locks for
			# another second, but idle can correct the stance during the fade.
			var roll_stop := _blocked_roll_recovery or (not quick and _stop_clip.animation == &"roll_step_overlay")
			if not roll_stop and stop_settle[_stop_side] >= 1.0:
				_stop_interrupted = true
		if continuing and crouch_stop:
			# The ankle targets reach idle as the stepping foot relocks. PoseMoving
			# keeps blending the pelvis through the rest of the weight transfer.
			foot_settle = smoothstep(0.0, CROUCH_STOP_PLANT_TIME, _stop_age)
			_weight("crouch_stop_feet", smoothstep(CROUCH_STOP_PLANT_TIME, STOP_TO_IDLE_TIME, _stop_age))
			_stride_entry = 1.0 - clampf((_stop_age - CROUCH_STOP_PLANT_TIME) / CROUCH_STOP_IDLE_BLEND, 0.0, 1.0)
			_stride_weight = smoothstep(0.0, 1.0, _stride_entry)
		elif continuing and not quick and _stop_age <= STOP_TO_IDLE_TIME + delta:
			_stride_weight = _stop_stride_weight * (1.0 - smoothstep(0.0, STOP_TO_IDLE_TIME, _stop_age))
			if _needs_plant:
				plant_weight = smoothstep(0.0, 0.1, _stop_age)
		var blend_in := 0.10 if quick else STOP_BLEND_TIME
		var target := clampf(minf(_stop_age / blend_in, remaining / STOP_BLEND_TIME), 0.0, 1.0) if continuing else 0.0
		var blend_time := blend_in if target > _stop_weight else STOP_BLEND_TIME
		_stop_weight = move_toward(_stop_weight, target, delta / blend_time)
		_seek("stop", time)
		if _stop_weight <= 0.0:
			_stop_age = -1.0
	_update_standing_stop_blend(delta, grounded, driven)
	_weight("plant_leg", plant_weight)
	# The ankles settle into their rest pose before the pelvis finishes the crouch stop.
	crouch_foot_stride_weight = crouch_weight * _stride_weight * (1.0 - foot_settle)
	_weight("crouch_foot_settle", foot_settle)
	set("parameters/stop_overlay/add_amount", _stop_weight)

func _update_standing_stop_blend(delta: float, grounded: bool, driven: bool) -> void:
	if _standing_stop_time < 0.0:
		return
	if not grounded or crouched or is_turning() or _is_aimed_pivot() or (not driven and not is_stopping()):
		_standing_stop_time = -1.0
		return
	# The standing graph reads the prior movement sample. Its outgoing Move
	# pose keeps fading under a restart even after the stop montage ends.
	if _standing_stop_time > 0.0 or previous_speed <= STOP_SPEED or is_equal_approx(previous_speed, STOP_SPEED):
		_standing_stop_time += delta
	if driven:
		var outgoing := _stop_stride_weight * (1.0 - smoothstep(0.0, STOP_TO_IDLE_TIME, _standing_stop_time))
		_stride_weight = lerpf(outgoing, 1.0, _stride_weight)
	if (driven and _stride_entry >= 1.0) or (not driven and _standing_stop_time >= STOP_TO_IDLE_TIME):
		_standing_stop_time = -1.0

func reset_pose(view_heading: float) -> void:
	_reset_run_detail()
	_mantle_sprint_from = -1.0
	_sprint_blend_from = 0.0
	_sprint_target = false
	_sprint_progress = 0.0
	_sprint_time = 0.0
	_mantle_blend_start = -1.0
	_weight("crouch_foot_settle", 0.0)
	_stance_progress = float(crouched)
	crouch_weight = _stance_progress
	_fall_transition.reset()
	_air_lean = Vector2.ZERO
	_air_view_offset = 0.0
	_traversal_weight = 0.0
	_blend_traversal_entry = false
	_roll_recovery_left = 0.0
	_blocked_roll_recovery = false
	_traversal_resume_phase = -1.0
	_roll_stride_time = -1.0
	_roll_sprint_entry = 0.0
	_sprint_acceleration = 0.0
	_standing_up_time = -1.0
	_standing_up_weight = 0.0
	heading = view_heading
	_smooth_yaw_target = view_heading
	_velocity_yaw_target = view_heading
	_hold_sprint_facing = false
	_previous_view = view_heading
	_turn_delay = 0.0
	model.basis = Basis(Vector3.UP, heading)
	phase = 0.0
	moving_smooth = false
	foot_locks = Vector2.ONE
	_walk_run_phases.clear()
	_crouch_phases.clear()
	jog_look_yaw = 0.0
	opening_support = -1
	turn_entry_ik = 0.0
	_stride_entry = 0.0
	_stride_weight = 0.0
	crouch_foot_stride_weight = 0.0
	running_blend = 0.0
	_stride_inputs.clear()
	recovery_lean_weight = 0.0
	diagonal_foot_scale = 1.0
	sprint_bank = 0.0
	_velocity_blend = Vector4.ZERO
	_reset_stride_direction()
	action = &""
	action_weight = 0.0
	previous_speed = 0.0
	has_movement_input = false
	_pending_stop = false
	_quick_stop_rate = 0.0
	_stop_age = -1.0
	_standing_stop_time = -1.0
	_stop_weight = 0.0
	air_phase = AirPhase.GROUNDED
	_inertial_landing = false
	_air_time = 0.0
	_directional_jump = false
	_prediction_weight = 0.0
	_fall_mix = 0.0
	_flight_weight = 0.0
	_landing_weight = 0.0
	_landing_time = 0.0
	moving_landing = false
	_moving_land_weight = 0.0

func _start_action(clip: StringName) -> void:
	action = clip
	_action_crouched = crouched
	_turn_interrupted = false
	_additive_action = _is_adjusting_foot() and (crouched or _overlay_stance_active())
	if not crouched and _overlay_stance_active() and (is_turning() or _is_aimed_pivot()):
		_additive_action = true
		_adjust_clip.animation = String(clip) + "_overlay"
	elif _additive_action:
		var prefix := "crouch_adjust_overlay_" if crouched else "adjust_overlay_"
		_adjust_clip.animation = prefix + ("left" if clip == &"adjust_left" else "right")
	else:
		action_node.animation = clip
	action_time = 0.0

func _start_turn(error: float) -> void:
	turn_start = heading
	turn_delta = absf(error) if error < -HALF_TURN_BIAS else error
	if absf(error) >= deg_to_rad(130):
		_start_action(&"turn_around_left" if turn_delta > 0 else &"turn_around_right")
	else:
		_start_action(&"turn" if error > 0 else &"turn_right")
	if crouched:
		var degrees := "180" if str(action).begins_with("turn_around") else "90"
		action_node.animation = "crouch_turn_" + degrees + ("_left" if turn_delta > 0 else "_right")
		var animation := _action_animation()
		turn_track = animation.find_track(ROOT_TRACK, Animation.TYPE_ROTATION_3D)
		_turn_root_start = animation.rotation_track_interpolate(turn_track, 0.0)

func _action_animation() -> Animation:
	return player.get_animation(_adjust_clip.animation if _additive_action else action_node.animation)

func is_turning() -> bool:
	return str(action).begins_with("turn")

func _is_aimed_pivot() -> bool:
	return action in [&"rotate_left", &"rotate_right", &"crouch_rotate_left", &"crouch_rotate_right"]

func _is_adjusting_foot() -> bool:
	return action == &"adjust_left" or action == &"adjust_right"

func can_adjust_stance() -> bool:
	if not crouched and aiming and absf(angle_difference(heading, _previous_view)) > AIM_PIVOT_THRESHOLD:
		return false
	if _turn_delay > 0.0:
		return false # The pending turn already repositions both feet.
	if _stance_progress > 0.0 and _stance_progress < 1.0:
		return false
	if not crouched and rifle_stance_time > 0.0 and not is_equal_approx(rifle_stance_time, 1.0):
		return false
	if not crouched and pistol_stance_weight > 0.0 and (pistol_stance_weight < 1.0
			or not is_equal_approx(pistol_stance_time, roundf(pistol_stance_time))):
		return false
	if _standing_up_time >= 0.0:
		return false
	if air_phase != AirPhase.GROUNDED or is_stopping() or has_movement_input or previous_speed >= 0.10 or _stride_weight > 0.01:
		return false
	# Once the first foot has replanted the other can step during the quiet tail.
	return (action == &"" and action_weight <= 0.01) or (_is_adjusting_foot() and action_time >= ADJUSTMENT_PLANTED_TIME)

func adjust_foot(index: int) -> void:
	_start_action(&"adjust_left" if index == 0 else &"adjust_right")

func _update_contacts(speed: float, sprint_amount: float, grounded: bool, driven: bool) -> void:
	# Entry starts partway through a support phase. Fade its idle anchor out
	# with the pose, then allow a fresh lock on the next contact.
	var support := 0 if phase < 0.5 else 1
	if not grounded or is_zero_approx(_stride_weight) or is_stopping() or opening_support != support:
		opening_support = -1
	if not grounded:
		contacts = Vector2.ZERO
		return
	if speed < 0.10 and not driven and _stride_weight <= 0.01:
		contacts = Vector2.ONE
	else:
		var plant := float(curves.get_meta("FootPlanted"))
		var walk_run := Vector2(smoothstep(0.3, 0.9, -plant), smoothstep(0.3, 0.9, plant))
		# The short walk pose is static and biases FootPlanted toward one foot.
		# Use the synchronized cycle markers for contact as that pose takes over.
		var short_walk := (1.0 - float(get("parameters/walk_stride/blend_amount"))) * (1.0 - running_blend) * (1.0 - crouch_weight)
		var marker_contacts := Vector2(_walk_contact(phase), _walk_contact(fposmod(phase + 0.5, 1.0)))
		walk_run = walk_run.lerp(marker_contacts, smoothstep(0.0, 0.5, short_walk))
		# Sprint has contact markers but no FootPlanted curve. Leave a flight interval.
		var sprint := Vector2(_sprint_contact(phase), _sprint_contact(fposmod(phase + 0.5, 1.0)))
		var gait_contacts := walk_run.lerp(sprint, sprint_amount)
		if opening_support >= 0:
			gait_contacts[opening_support] = 0.0
		contacts = Vector2.ONE.lerp(gait_contacts, _stride_weight)
	if is_stopping():
		# In the stop state the support foot locks first. Idle gradually locks
		# the other foot, and the additive montage can lift and replant either.
		var base := Vector2.ONE * (1.0 - _stride_weight)
		var plant_amount := smoothstep(0.0, 0.1, _stop_age) if _needs_plant else 1.0
		if _stop_clip.animation == &"crouch_stop_overlay":
			base = Vector2.ONE * smoothstep(0.0, CROUCH_STOP_PLANT_TIME, _stop_age)
		elif _quick_stop_rate == 0.0:
			base[_stop_side] += plant_amount * _stride_weight
		var locks := Vector2(curves.get_meta("FootLeftLock"), curves.get_meta("FootRightLock"))
		contacts = (base + locks).clamp(Vector2.ZERO, Vector2.ONE)
	elif is_turning() or _is_adjusting_foot() or _is_aimed_pivot():
		# The crouched quarter turns and dynamic steps subtract from idle locks.
		# Half turns supply absolute curves. Aimed pivots release both feet.
		var relative_locks := _is_adjusting_foot() or (_action_crouched and action in [&"turn", &"turn_right"])
		var base := Vector2.ONE if relative_locks else Vector2.ZERO
		var locks := Vector2(curves.get_meta("FootLeftLock"), curves.get_meta("FootRightLock"))
		contacts = (contacts.lerp(base, action_weight) + locks).clamp(Vector2.ZERO, Vector2.ONE)

func _walk_contact(t: float) -> float:
	return smoothstep(0.0, 0.08, t) * (1.0 - smoothstep(0.20, 0.34, t))

func _sprint_contact(t: float) -> float:
	return smoothstep(0.0, 0.035, t) * (1.0 - smoothstep(0.135, 0.20, t))
