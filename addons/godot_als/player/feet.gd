class_name ALSFootPlacement
extends Node

## Solve both legs after the AnimationTree has written the authored pose.
const DYNAMIC_STEP_DISTANCE := 0.08 # ALS dynamic transition foot-lock distance, in metres.
# Decay rates of the ALS foot offset spring (12 Hz, damping ratio 2).
const OFFSET_SLOW_RATE := TAU * 12.0 * (2.0 - sqrt(3.0))
const OFFSET_FAST_RATE := TAU * 12.0 * (2.0 + sqrt(3.0))
const MIN_KNEE_BEND := deg_to_rad(16.0) # Smallest bend observed in the ALS standing stop.
const MIN_PELVIS_TO_FOOT_Y := 0.50 # ALS control rig vertical foot offset limit.
const FOOT_TRACE_ABOVE := 0.50
const FOOT_TRACE_BELOW := 0.60
const STEP_BLEND_TIME := 0.12

class Leg:
	var thigh: int
	var shin: int
	var foot: int
	var ik_foot: int
	var support: Node3D
	var anchor := Transform3D.IDENTITY
	var planted := false
	var releasing := false
	var weight := 0.0
	var on_slope := false
	var on_steps := false
	var floor_offset := 0.0
	var stair_ankle_y := 0.0
	var offset_velocity := 0.0
	var has_floor_offset := false
	var swing_position := Vector3.ZERO
	var swing_velocity := Vector3.ZERO
	var has_swing_sample := false
	var terrain_height := 0.0
	var stride_normal := Vector3.UP
	var stride_rotation := Basis.IDENTITY
	var stride_pole := Vector3.ZERO
	var landing_offset := 0.0
	var previous_ik := Transform3D.IDENTITY
	var has_previous_ik := false
	var target := Transform3D.IDENTITY
	var ankle_height: float
	var ball_height: float
	var ankle_to_ball: Vector3
	var thigh_axis: Vector3
	var knee_hinge: Vector3
	var ankle_rest: Basis
	var last_foot := Transform3D.IDENTITY # Relative to the current support.
	var has_last_foot := false
	var standing: Transform3D

	func _init(skeleton: Skeleton3D, side: String) -> void:
		thigh = skeleton.find_bone("thigh_" + side)
		shin = skeleton.find_bone("calf_" + side)
		foot = skeleton.find_bone("foot_" + side)
		ik_foot = skeleton.find_bone("ik_foot_" + side)
		thigh_axis = skeleton.get_bone_global_rest(skeleton.find_bone("pelvis")).affine_inverse() * skeleton.get_bone_global_rest(thigh).origin
		knee_hinge = skeleton.get_bone_global_rest(thigh).basis.inverse() * Vector3.RIGHT
		var ankle := skeleton.get_bone_global_rest(foot)
		ankle_rest = skeleton.get_bone_global_rest(shin).basis.inverse() * ankle.basis
		var ball := skeleton.get_bone_global_rest(skeleton.find_bone("ball_" + side)).origin
		ankle_height = ankle.origin.y
		ball_height = ball.y
		ankle_to_ball = ankle.affine_inverse() * ball
		standing = skeleton.get_meta("standing_foot_" + side)

	func smooth_swing(goal: Vector3, delta: float) -> Vector3:
		if not has_swing_sample:
			has_swing_sample = true
			swing_velocity = Vector3.ZERO
			swing_position = goal
		var rate := 23.0
		var error := swing_position - goal
		var step := (swing_velocity + rate * error) * delta
		var decay := exp(-rate * delta)
		swing_velocity = (swing_velocity - rate * step) * decay
		swing_position = goal + (error + step) * decay
		return swing_position

@onready var motor: ALSCharacter = get_parent()
@onready var skeleton: Skeleton3D = $"../Model/ALS/Skeleton3D"
var legs: Array[Leg] = []
var pelvis: int
var spine: int
var hip_offset := 0.0
var _hip_velocity := 0.0
var _previous_locks := Vector2.ZERO
var _slope_stride := 0.0
var _step_stride := 0.0
var _walk_turn_rate := 0.0
var _previous_walk_direction := Vector3.ZERO
var lean := Vector2.ZERO
var ray := PhysicsRayQueryParameters3D.new()

func _ready() -> void:
	pelvis = skeleton.find_bone("pelvis")
	spine = skeleton.find_bone("spine_01")
	legs = [Leg.new(skeleton, "l"), Leg.new(skeleton, "r")]
	ray.exclude = [motor.get_rid()]
	ray.collision_mask = motor.collision_mask & ~ALSCharacter.MOVEMENT_SURFACES

func update_pose(delta: float, locomotion: ALSLocomotion, local_acceleration: Vector3, grounded: bool, rifle_equipped := false) -> int:
	var lean_target := Vector2(local_acceleration.z, -local_acceleration.x).limit_length(18.0) * 0.009
	lean = lean.lerp(lean_target if grounded else Vector2.ZERO, 1.0 - exp(-9.0 * delta))
	var torso := skeleton.get_bone_global_pose(spine)
	torso.basis = Basis.from_euler(Vector3(lean.x, 0, lean.y)) * torso.basis
	skeleton.set_bone_global_pose(spine, torso)
	var misplaced_foot := -1
	var largest_error := 1.0
	var check_stance := locomotion.can_adjust_stance()
	var stopping := locomotion.is_stopping()
	# UE evaluates the lock curves and the IK sockets from the same preceding pose.
	var previous_pose_weight := locomotion.turn_entry_ik
	# The outgoing stop still supplies curves on the frame its montage starts fading.
	if locomotion.moving_smooth or locomotion.uses_previous_stop_locks():
		previous_pose_weight = 1.0
	var locks := locomotion.foot_locks.lerp(_previous_locks, previous_pose_weight)
	_previous_locks = locomotion.foot_locks
	var rifle_stance := rifle_equipped or locomotion.rifle_stance_time > 0.0
	var stationary := grounded and locomotion.previous_speed < 0.10
	var standing_rifle := (rifle_stance and stationary and is_zero_approx(locomotion.crouch_weight)
			and locomotion.air_phase == ALSLocomotion.AirPhase.GROUNDED and not locomotion.is_standing_up())
	var resting := stationary and not locomotion.has_movement_input
	var curve_lock := locomotion.turn_entry_ik > 0.0 or standing_rifle or resting or stopping or (locomotion.crouch_weight > 0.0 and locomotion.previous_speed < 0.10)
	if locomotion.is_exiting_mantle() and not stopping:
		# Both mantle clips finish on the right foot. ALS releases a moving
		# foot lock at five units per second as the trailing leg steps through.
		locks = Vector2(0.0, minf(locomotion.traversal_blend, maxf(0.0, legs[1].weight - 5.0 * delta)))
		curve_lock = true
	var landing_ik_weight := locomotion.landing_ik_weight
	var ik_pose_weight := maxf(locomotion.stride_ik_weight, locomotion.crouch_stop_ik_weight)
	# ALS reads the last evaluated IK socket for its moving foot trace.
	var on_guide := grounded and motor.is_on_movement_surface()
	var stair_stride := on_guide and not stationary
	var moving_crouch := locomotion.crouch_foot_stride_weight if on_guide else 0.0
	var resting_crouch := locomotion.crouch_weight - moving_crouch
	var run_weight := locomotion.running_blend * (1.0 - locomotion.crouch_weight)
	var at_step := grounded and not on_guide and _straddles_step(run_weight)
	_step_stride = move_toward(_step_stride, float(at_step), delta / STEP_BLEND_TIME) if grounded and not on_guide else 0.0
	var incline := 0.0
	if grounded and not stationary and not stopping and not stair_stride and _step_stride == 0.0:
		# Blend through shallow crests. On steep banks the shorter, supported
		# stride keeps the downhill leg within reach and the uphill toe clear.
		var foot_up := minf(legs[0].stride_normal.y, legs[1].stride_normal.y)
		var grade := acos(clampf(minf(motor.get_floor_normal().y, foot_up), -1.0, 1.0))
		var steep_bank := smoothstep(deg_to_rad(20.0), deg_to_rad(26.0), grade)
		var sprint := smoothstep(motor.run_speed, motor.sprint_speed, locomotion.previous_speed)
		incline = smoothstep(0.0, deg_to_rad(4.0), grade) * (1.0 - steep_bank) * (1.0 - sprint) * (1.0 - locomotion.crouch_weight)
	_slope_stride = move_toward(_slope_stride, incline, delta / 0.12) if grounded and not stair_stride else 0.0
	ik_pose_weight = maxf(ik_pose_weight, maxf(_slope_stride, locomotion.turn_entry_ik))
	if grounded and not stopping and not stationary:
		ik_pose_weight = maxf(ik_pose_weight, maxf(_step_stride, locomotion.mantle_sprint_ik))
	if not stopping and (locomotion.moving_smooth or standing_rifle or stair_stride):
		ik_pose_weight = 1.0
	var walk := 0.0
	if grounded and locomotion.air_phase == ALSLocomotion.AirPhase.GROUNDED:
		walk = locomotion.stride_directions.dot(Vector4.ONE) * (1.0 - locomotion.running_blend) * (1.0 - locomotion.crouch_weight)
	var steering := _steering_weight(delta, locomotion.ground_turn_rate, grounded and not stopping)
	if not curve_lock and not locomotion.moving_smooth:
		locks *= 1.0 - walk * steering * (1.0 - ik_pose_weight)
	for i in legs.size():
		var leg := legs[i]
		if locomotion.moving_smooth:
			# RefreshFootLock releases an existing lock at least five units per
			# second. A swing cannot acquire a new anchor during locomotion.
			locks[i] = minf(locks[i], maxf(0.0, leg.weight - 5.0 * delta))
		elif locomotion.turn_entry_ik > 0.0 and not stopping:
			var release := maxf(0.0, leg.weight - 5.0 * delta)
			locks[i] = lerpf(locks[i], minf(locks[i], release), locomotion.turn_entry_ik)
		var pose := skeleton.get_bone_global_pose(leg.foot)
		var ik_pose := skeleton.get_bone_global_pose(leg.ik_foot)
		# The directional clips blend their IK ankles independently of the thigh and calf.
		# Keep following that path when the player holds a direction between turns.
		if walk > 0.0:
			pose = pose.interpolate_with(ik_pose, walk)
		# ALS reads the previous pose's IK socket in the current mesh transform.
		if ik_pose_weight > 0.0 and leg.has_previous_ik:
			pose = pose.interpolate_with(leg.previous_ik, ik_pose_weight)
		var error := _find_target(leg, pose, locks[i], grounded, landing_ik_weight, locomotion.stride_ik_weight,
				delta, check_stance, curve_lock, locomotion.stop_settle[i], rifle_stance or locomotion.crouched, resting_crouch, moving_crouch)
		if leg.on_steps and resting_crouch > 0.0:
			# Read support under the final locked sole, including a heel or toe
			# that overhangs the edge of the ankle's tread.
			var support_offset := _crouch_tread_offset(leg)
			leg.terrain_height = lerpf(leg.terrain_height, support_offset, resting_crouch)
		leg.previous_ik = ik_pose
		leg.previous_ik.origin.x *= locomotion.diagonal_foot_scale
		leg.previous_ik.origin.z *= locomotion.diagonal_foot_scale
		leg.has_previous_ik = true
		if error > largest_error:
			misplaced_foot = i
			largest_error = error
	if not grounded and landing_ik_weight > 0.0:
		_approach_floor(delta, landing_ik_weight)
		return -1
	var on_slope := legs[0].on_slope or legs[1].on_slope
	var on_steps := legs[0].on_steps or legs[1].on_steps
	var hip_limit := -0.38 if on_slope else -0.24
	var lower_tread := minf(legs[0].terrain_height, legs[1].terrain_height)
	if on_steps:
		# Keep the moving pelvis at gait height. As the crouch settles,
		# give it the full drop to the lower supporting tread.
		var rest_limit := lerpf(-0.60, minf(-0.60, lower_tread), locomotion.crouch_weight)
		hip_limit = lerpf(rest_limit, -0.32, smoothstep(0.0, 0.6, locomotion.previous_speed))
	var desired_hip := clampf(lower_tread, hip_limit, 0.12)
	if on_steps and moving_crouch > 0.0:
		# CR_Als clamps the lower ankle trace before the 2 Hz pelvis spring.
		desired_hip = lerpf(desired_hip, clampf(lower_tread, -0.30, 0.40), moving_crouch)
	var planted_limit := 0.12
	if standing_rifle or stopping or check_stance or on_slope:
		for leg in legs:
			var reach_limit := _max_planted_hip_offset(leg)
			desired_hip = minf(desired_hip, reach_limit)
			if leg.on_slope and leg.weight > 0.0:
				planted_limit = minf(planted_limit, lerpf(0.12, reach_limit, smoothstep(0.0, 1.0, leg.weight)))
		desired_hip = maxf(desired_hip, hip_limit)
	if grounded and (on_slope or not is_zero_approx(_hip_velocity)):
		# ALS uses a critically damped 2 Hz pelvis spring through the gait.
		var terrain_stride := maxf(moving_crouch, maxf(_slope_stride, _step_stride))
		var rate := lerpf(26.0, TAU * 2.0, terrain_stride) if on_slope else 13.0
		_advance_hip_spring(delta, desired_hip, rate)
		if absf(_hip_velocity) < 0.01 and absf(hip_offset - desired_hip) < 0.002:
			_hip_velocity = 0.0
	else:
		_hip_velocity = 0.0
		hip_offset = lerpf(hip_offset, desired_hip, 1.0 - exp(-18.0 * delta))
	if on_slope and not on_steps:
		# Let the pelvis rise smoothly, but yield to a loaded foot as its leg extends.
		var loaded_height := minf(hip_offset, maxf(hip_limit, planted_limit))
		hip_offset = lerpf(hip_offset, loaded_height, 1.0 if stationary else 1.0 - exp(-28.0 * delta))
	if standing_rifle or stopping:
		var loaded_height := minf(hip_offset, desired_hip)
		hip_offset = lerpf(loaded_height, hip_offset, locomotion.crouch_weight) if on_steps else loaded_height
	if not grounded:
		return -1
	var hips := skeleton.get_bone_global_pose(pelvis)
	# The get-up montage owns the legs until locomotion fades back in.
	var placement_weight := 1.0 - locomotion.traversal_blend if locomotion.traversal_clip in [&"get_up_front", &"get_up_back"] else 1.0
	hips.origin.y += hip_offset * placement_weight
	skeleton.set_bone_global_pose(pelvis, hips)
	var pelvis_y := skeleton.to_global(hips.origin).y
	for leg in legs:
		if leg.on_steps and locomotion.crouch_weight > 0.0:
			# ALS applies the offset to the locked ankle after lowering the pelvis.
			# In a deep crouch both ankles follow it through the uphill tread.
			var plant_weight := resting_crouch + moving_crouch * smoothstep(0.0, 1.0, leg.weight)
			var ceiling := maxf(hip_offset, pelvis_y - MIN_PELVIS_TO_FOOT_Y - leg.stair_ankle_y)
			var offset := clampf(leg.floor_offset, hip_offset, ceiling)
			leg.target.origin.y = lerpf(leg.target.origin.y, leg.stair_ankle_y + offset, plant_weight)
		_solve_leg(leg, delta, maxf(_step_stride * run_weight, moving_crouch), locomotion.crouch_weight, walk, placement_weight)
		if is_instance_valid(leg.support):
			leg.last_foot = leg.support.global_transform.affine_inverse() * skeleton.global_transform * skeleton.get_bone_global_pose(leg.foot)
			leg.has_last_foot = true
	return misplaced_foot

func _steering_weight(delta: float, body_turn_rate: float, moving_on_ground: bool) -> float:
	var travel := motor.ground_velocity
	var direction := travel.normalized() if moving_on_ground and not travel.is_zero_approx() else Vector3.ZERO
	var turn_rate := 0.0
	if direction != Vector3.ZERO and _previous_walk_direction != Vector3.ZERO:
		turn_rate = maxf(body_turn_rate, _previous_walk_direction.angle_to(direction) / delta)
	_previous_walk_direction = direction
	# Average the full heading change so even a one-tick corner releases the plant.
	_walk_turn_rate = minf(TAU, lerpf(_walk_turn_rate, turn_rate, 1.0 - exp(-delta / 0.14)))
	return smoothstep(deg_to_rad(25.0), deg_to_rad(100.0), _walk_turn_rate)

func _straddles_step(run_weight: float) -> bool:
	# Probe the length of a stride so the foot springs are already active
	# when the first ankle crosses the lip. At rest use the actual stance.
	# During a jog the body can travel another 45 cm while the foot IK blends.
	# Include that travel so one riser hands the stride to the next before the foot relocks.
	var half_stride := motor.ground_velocity.normalized() * 0.62
	half_stride += motor.ground_velocity * (STEP_BLEND_TIME * run_weight)
	var start := motor.global_position - half_stride
	var end := motor.global_position + half_stride
	if half_stride.is_zero_approx():
		start = skeleton.to_global(skeleton.get_bone_global_pose(legs[0].foot).origin)
		end = skeleton.to_global(skeleton.get_bone_global_pose(legs[1].foot).origin)
	var start_height := _flat_tread_height(start)
	if not is_finite(start_height):
		return false
	var rise := absf(_flat_tread_height(end) - start_height)
	# The swing leg can reach below the capsule's snap distance before a real walk-off.
	return rise > 0.025 and rise <= FOOT_TRACE_BELOW

func _flat_tread_height(point: Vector3) -> float:
	ray.from = Vector3(point.x, motor.global_position.y + FOOT_TRACE_ABOVE, point.z)
	ray.to = Vector3(point.x, motor.global_position.y - FOOT_TRACE_BELOW, point.z)
	var hit := motor.get_world_3d().direct_space_state.intersect_ray(ray)
	return hit.position.y if not hit.is_empty() and hit.normal.y > 0.9999 else INF

func _approach_floor(delta: float, prediction: float) -> void:
	# Trace beneath the animated IK goals through the last 0.8 m of descent.
	var floor_offset := 0.0
	for leg in legs:
		var ik_target := skeleton.global_transform * skeleton.get_bone_global_pose(leg.ik_foot)
		leg.target = leg.target.interpolate_with(ik_target, prediction)
		var point := leg.target.origin
		ray.from = Vector3(point.x, motor.global_position.y + 0.50, point.z)
		ray.to = ray.from + Vector3.DOWN * 1.30
		var hit := motor.get_world_3d().direct_space_state.intersect_ray(ray)
		if not hit.is_empty() and hit.normal.y >= cos(motor.floor_max_angle):
			leg.terrain_height = hit.position.y - motor.global_position.y
			floor_offset = minf(floor_offset, leg.terrain_height)
	var target := maxf(floor_offset, -0.35) * prediction
	_advance_hip_spring(delta, target)
	var hips := skeleton.get_bone_global_pose(pelvis)
	hips.origin.y += hip_offset
	skeleton.set_bone_global_pose(pelvis, hips)
	for leg in legs:
		# ALS limits each foot's drop to the pelvis offset before smoothing it.
		var offset := maxf(hip_offset, minf(0.0, leg.terrain_height) * prediction)
		leg.landing_offset = lerpf(leg.landing_offset, offset, 1.0 - exp(-18.0 * delta))
		leg.target.origin.y += leg.landing_offset
		_solve_leg(leg, delta)

func _advance_hip_spring(delta: float, target: float, rate := 13.0) -> void:
	# Critically damped response, fitted to the last six ticks of the ALS box drop.
	var error := hip_offset - target
	var step := (_hip_velocity + rate * error) * delta
	var decay := exp(-rate * delta)
	hip_offset = target + (error + step) * decay
	_hip_velocity = (_hip_velocity - rate * step) * decay

func _max_planted_hip_offset(leg: Leg) -> float:
	# Find the highest pelvis position from which this ankle is reachable
	# with a bent knee, using the current pose's actual segment lengths.
	var hip := skeleton.get_bone_global_pose(leg.thigh).origin
	var knee := skeleton.get_bone_global_pose(leg.shin).origin
	var upper := hip.distance_to(knee)
	var lower := knee.distance_to(skeleton.get_bone_global_pose(leg.foot).origin)
	var reach_sq := ALSTwoBoneIK.reach_squared(upper, lower, MIN_KNEE_BEND)
	var target := skeleton.to_local(leg.target.origin)
	var horizontal_sq := Vector2(hip.x - target.x, hip.z - target.z).length_squared()
	return target.y + sqrt(maxf(reach_sq - horizontal_sq, 0.0)) - hip.y

func _find_target(leg: Leg, pose: Transform3D, contact: float, grounded: bool, landing_ik_weight: float, stride_ik_weight: float, delta: float,
		check_stance: bool, curve_lock: bool, settle: float, use_ground_plant: bool, crouch: float, moving_crouch: float) -> float:
	var animated := skeleton.global_transform * pose
	if settle > 0.0:
		animated = animated.interpolate_with(skeleton.global_transform * leg.standing, settle)
	leg.target = animated
	leg.on_slope = false
	leg.on_steps = false
	var floor_normal := motor.get_floor_normal() if grounded and _step_stride == 0.0 else Vector3.UP
	var horizontal := animated.origin - motor.global_position
	horizontal.y = 0.0
	# Lay the authored stride along the ramp, preserving its length along the surface.
	var on_guide := grounded and motor.is_on_movement_surface()
	if not on_guide:
		var gradient := Vector3(floor_normal.x, 0, floor_normal.z).normalized()
		horizontal -= gradient * horizontal.dot(gradient) * (1.0 - floor_normal.y) * (1.0 - _slope_stride)
	elif crouch > 0.0:
		# Only the settled kneel needs a compact footprint. Let the moving
		# clip cover its authored horizontal distance between tread contacts.
		var projected := horizontal.slide(floor_normal)
		horizontal = horizontal.lerp(Vector3(projected.x, 0.0, projected.z), crouch)
	var probe := motor.global_position + horizontal
	animated.origin.x = probe.x
	animated.origin.z = probe.z
	# Trace around the expected floor height independently of the swing ankle.
	probe.y -= floor_normal.dot(horizontal) / maxf(floor_normal.y, 0.01)
	ray.from = probe + Vector3.UP * FOOT_TRACE_ABOVE
	ray.to = probe + Vector3.DOWN * FOOT_TRACE_BELOW
	var hit := motor.get_world_3d().direct_space_state.intersect_ray(ray) if grounded else {}
	if hit.is_empty() or hit.normal.y < cos(motor.floor_max_angle):
		leg.stride_normal = Vector3.UP
		leg.has_floor_offset = false
		if landing_ik_weight <= 0.0:
			leg.landing_offset = 0.0
		leg.support = null
		leg.planted = false
		leg.weight = 0
		leg.terrain_height = 0
		return 0.0
	var normal: Vector3 = hit.normal
	leg.on_steps = (on_guide or _step_stride > 0.0) and normal.y >= 0.999
	if leg.on_steps and not curve_lock and motor.ground_velocity.length_squared() > 0.01:
		# The Unreal walk cycle leaves FootLeftLock and FootRightLock at zero
		# on the stairs. Let the authored stride carry the ankle between treads.
		contact = 0.0 if on_guide else contact * (1.0 - _step_stride)
	leg.on_slope = normal.y < 0.999 or leg.on_steps or _slope_stride > 0.0
	if not curve_lock:
		# The moving ALS stride rolls through contact with both lock curves at zero.
		contact *= 1.0 - _slope_stride
	var sole_height := leg.ankle_height / normal.y
	leg.terrain_height = hit.position.y - motor.global_position.y + sole_height - leg.ankle_height
	if leg.on_steps and moving_crouch > 0.0:
		# The crouching rig traces vertically from mesh height. A tread beyond
		# its 80 cm reach contributes zero offset to the pelvis and ankle.
		ray.from = Vector3(probe.x, skeleton.global_position.y + FOOT_TRACE_ABOVE, probe.z)
		ray.to = Vector3(probe.x, skeleton.global_position.y - 0.80, probe.z)
		var tread := motor.get_world_3d().direct_space_state.intersect_ray(ray)
		var rig_offset := 0.0
		if not tread.is_empty() and tread.normal.y >= cos(motor.floor_max_angle):
			rig_offset = tread.position.y - skeleton.global_position.y + leg.ankle_height * (1.0 / tread.normal.y - 1.0)
		leg.terrain_height = lerpf(leg.terrain_height, rig_offset, moving_crouch)
	if not leg.on_slope:
		leg.terrain_height = clampf(leg.terrain_height, -0.30, 0.30)
	leg.target = animated
	leg.target.basis = Basis(Quaternion(Vector3.UP, normal)) * animated.basis
	leg.target.origin.y += leg.terrain_height
	# The ALS foot offset limits how high an ankle rises beneath the compressed
	# pelvis, then eases the offset away as the stride extends again.
	var offset := 0.0
	if stride_ik_weight > 0.0:
		var pelvis_y := skeleton.get_bone_global_pose(pelvis).origin.y + hip_offset
		offset = clampf(pelvis_y - MIN_PELVIS_TO_FOOT_Y - pose.origin.y, minf(hip_offset, 0.0), 0.0) * stride_ik_weight
	leg.landing_offset = lerpf(leg.landing_offset, offset, 1.0 - exp(-18.0 * delta))
	leg.target.origin.y += leg.landing_offset
	# Roll onto the sole as the airborne pose fades out at touchdown.
	var ankle_lift := maxf(0.0, hit.position.y + leg.ankle_height - leg.target.origin.y)
	leg.target.origin.y += ankle_lift * landing_ik_weight
	var plant := animated
	plant.origin.y = hit.position.y + sole_height
	plant.basis = leg.target.basis
	if crouch > 0.0:
		# In the ALS crouch the rear heel is raised over the planted ball.
		var toe_drop := (animated.basis * leg.ankle_to_ball).y
		plant.origin.y += crouch * maxf(0.0, leg.ball_height - toe_drop - leg.ankle_height)
	var surface: Node3D = hit.collider
	var changed_support := not is_instance_valid(leg.support) or leg.support != surface
	if changed_support:
		leg.stride_normal = normal
		leg.has_swing_sample = false
		if _step_stride == 0.0:
			leg.stride_pole = Vector3.ZERO
			leg.has_floor_offset = false
		leg.support = surface
		leg.planted = false
		leg.weight = 0
		leg.releasing = false
		leg.has_last_foot = false
	leg.stride_normal = leg.stride_normal.lerp(normal, 1.0 - pow(0.5, delta / 0.1)).normalized()
	if leg.on_slope:
		leg.stride_rotation = animated.basis
	if leg.on_steps:
		leg.stair_ankle_y = animated.origin.y
		# ALS traces the animated ankle and springs only its vertical offset.
		# The clip carries the toe through the riser as the new tread takes weight.
		var hips := skeleton.to_global(skeleton.get_bone_global_pose(pelvis).origin)
		var max_offset := hips.y + hip_offset - MIN_PELVIS_TO_FOOT_Y - animated.origin.y
		var floor_offset := maxf(hip_offset, minf(leg.terrain_height, max_offset))
		leg.target.origin.y = animated.origin.y + _smooth_floor_offset(leg, floor_offset, delta)
		if contact > 0.0 or settle > 0.0:
			plant = _tread_plant(leg, hit.position.y, crouch)
			leg.target.origin = leg.target.origin.lerp(plant.origin, settle)
		leg.has_swing_sample = false
	elif leg.on_slope:
		leg.target.basis = Basis(Quaternion(Vector3.UP, normal.slerp(leg.stride_normal, _slope_stride))) * animated.basis
		plant.basis = leg.target.basis
		var stride_position := animated.origin
		# The ball can touch before the ankle during foot roll. Keep both swing
		# and newly captured plants above the same support plane.
		var toe_offset := normal.dot(leg.target.basis * leg.ankle_to_ball)
		var clearance := maxf(leg.ankle_height, leg.ball_height - toe_offset)
		var minimum_y: float = hit.position.y + clearance / normal.y
		# ALS limits swing height under the lowered pelvis. A trailing foot
		# on a descent already has clearance from the animation itself.
		var hips := skeleton.to_global(skeleton.get_bone_global_pose(pelvis).origin)
		var lift_limit := hips.y + hip_offset - MIN_PELVIS_TO_FOOT_Y
		if _slope_stride > 0.0:
			# Spring the terrain offset alone so the authored swing keeps its timing.
			var stride_offset := maxf(hip_offset, minf(leg.terrain_height, lift_limit - animated.origin.y))
			stride_position.y += _smooth_floor_offset(leg, stride_offset, delta)
		var incline := smoothstep(0.0, 1.0 - cos(deg_to_rad(25.0)), 1.0 - minf(normal.y, floor_normal.y))
		var swing_y := lerpf(leg.target.origin.y, minf(leg.target.origin.y, lift_limit), incline)
		leg.target.origin.y = maxf(minimum_y, swing_y)
		# Filter the ankle relative to the thigh. Character travel then has no
		# lag, and the held foot still goes directly to its support-space lock.
		var hip := skeleton.get_bone_global_pose(leg.thigh).origin + Vector3.UP * hip_offset
		var goal := skeleton.to_local(leg.target.origin) - hip
		var filtered := leg.smooth_swing(goal, delta)
		# As the hill levels out, carry the animated swing across the seam.
		# A flat contact no longer needs the steep ramp's whole-leg damping.
		var swing_damping := 1.0 if curve_lock or check_stance else incline
		leg.target.origin = skeleton.to_global(hip + goal.lerp(filtered, swing_damping))
		# Capture the plant beneath the filtered swing. Capturing beneath the
		# raw animation makes the ankle jump forward during the contact blend.
		var to_plane := (clearance - normal.dot(leg.target.origin - Vector3(hit.position))) / normal.y
		plant.origin = leg.target.origin + Vector3.UP * to_plane
		if settle > 0.0 and leg.weight < 0.999:
			# On a curved hill the filtered heel and toe can land on different
			# triangles. Ease onto the first sole contact as the stop plants.
			var toe := plant * leg.ankle_to_ball
			var adjustment := maxf(_sole_height_error(plant.origin, leg.ankle_height, surface),
					_sole_height_error(toe, leg.ball_height, surface))
			plant.origin.y += adjustment
			to_plane += adjustment
		# The stop curve eases the swing onto this same plant before locking.
		leg.target.origin.y += lerpf(maxf(0.0, to_plane), to_plane, settle)
		leg.target.origin = leg.target.origin.lerp(stride_position, _slope_stride)
	elif motor.locomotion.turn_entry_ik > 0.0:
		# Ease the swing relative to the hip while a tap changes the stride direction.
		# The world-space plant is applied afterwards so a loaded foot stays put.
		var hip := skeleton.get_bone_global_pose(leg.thigh).origin
		var swing := skeleton.to_local(leg.target.origin) - hip
		var filtered := leg.smooth_swing(swing, delta)
		leg.target.origin = skeleton.to_global(hip + swing.lerp(filtered, motor.locomotion.turn_entry_ik))
	else:
		leg.has_swing_sample = false
	if not leg.on_steps and _slope_stride <= 0.0:
		leg.has_floor_offset = false
	if leg.weight > 0.0 and not leg.on_slope and motor.locomotion.ground_turn_rate > 0.001:
		_constrain_turn_anchor(leg, surface)
	if curve_lock or motor.locomotion.moving_smooth:
		# A rising lock curve means the foot is still travelling. ALS captures
		# its last position at full contact, then only lets the lock decrease.
		if contact >= 0.999 and (settle <= 0.0 or settle >= 0.999):
			if leg.weight < 0.999 and (leg.weight <= 0.9 or not leg.planted):
				var anchor := plant
				if settle <= 0.0 and leg.has_last_foot and not leg.on_steps:
					anchor = surface.global_transform * leg.last_foot
				leg.anchor = surface.global_transform.affine_inverse() * anchor
			leg.weight = 1.0
			leg.planted = true
		else:
			leg.weight = minf(leg.weight, contact)
			leg.planted = leg.weight > 0.0
		leg.releasing = false
	else:
		# A reversal or an interrupted action can carry a planted ankle outside its
		# stance. Fade it out before capturing a new anchor under the character.
		if leg.planted:
			var separation := (surface.global_transform * leg.anchor).origin - leg.target.origin
			if Vector2(separation.x, separation.z).length() > 0.30:
				leg.planted = false
				leg.releasing = true
		if leg.releasing and leg.weight <= 0.0:
			leg.releasing = false
		if is_zero_approx(contact):
			leg.planted = false
		if contact >= 0.55 and not leg.planted and not leg.releasing:
			leg.anchor = surface.global_transform.affine_inverse() * plant
			leg.planted = true
		var desired := clampf(contact, 0.0, 1.0) if leg.planted else 0.0
		var lock_rate := 10.0 if leg.on_slope else 30.0
		# ALS releases an outgrown movement lock at five units per second.
		leg.weight = move_toward(leg.weight, desired, delta * (5.0 if leg.releasing else lock_rate))
	if leg.weight > 0.0:
		var locked := surface.global_transform * leg.anchor
		var lock_weight := smoothstep(0.0, 1.0, leg.weight) if leg.on_slope else leg.weight
		leg.target = leg.target.interpolate_with(locked, lock_weight)
		if leg.on_steps and crouch > 0.0:
			var toe_offset := (locked.basis * leg.ankle_to_ball).y
			var sole := maxf(leg.ankle_height, leg.ball_height - toe_offset)
			leg.stair_ankle_y = lerpf(leg.stair_ankle_y, motor.global_position.y + sole, lock_weight)
		# ALS dynamic transitions use the displacement of the locked ankle from
		# the target socket. Sole rotation is handled by the foot-lock constraint.
		if check_stance and leg.planted:
			var inclined := not is_equal_approx(minf(normal.y, floor_normal.y), 1.0)
			if use_ground_plant or leg.on_steps or inclined:
				if leg.weight >= 0.99:
					return locked.origin.distance_to(plant.origin) / DYNAMIC_STEP_DISTANCE
				return 0.0
			var socket := skeleton.global_transform * leg.previous_ik if leg.has_previous_ik else animated
			return locked.origin.distance_to(socket.origin) / DYNAMIC_STEP_DISTANCE
	return 0.0

# ALS ConstrainFootLock keeps the support ankle on its own side of the pelvis
# and limits sole twist while the body continues to rotate after input release.
func _constrain_turn_anchor(leg: Leg, surface: Node3D) -> void:
	var anchor := surface.global_transform * leg.anchor
	var axis := skeleton.global_basis * skeleton.get_bone_global_pose(pelvis).basis * leg.thigh_axis
	var radial := anchor.origin - skeleton.global_position
	var angle := Vector3(axis.x, 0, axis.z).signed_angle_to(Vector3(radial.x, 0, radial.z), Vector3.UP)
	if absf(angle) > PI * 0.5:
		var correction := Basis(Vector3.UP, clampf(angle, -PI * 0.5, PI * 0.5) - angle)
		anchor.origin = skeleton.global_position + correction * radial
		anchor.basis = correction * anchor.basis
	var relative := anchor.basis.get_rotation_quaternion() * leg.target.basis.get_rotation_quaternion().inverse()
	var twist := wrapf(2.0 * atan2(relative.y, relative.w), -PI, PI)
	var limit := deg_to_rad(40.0)
	if absf(twist) > limit:
		anchor.basis = Basis(Vector3.UP, clampf(twist, -limit, limit) - twist) * anchor.basis
	leg.anchor = surface.global_transform.affine_inverse() * anchor

func _crouch_tread_offset(leg: Leg) -> float:
	var ankle := leg.target.origin
	var toe_offset := leg.target.basis * leg.ankle_to_ball
	var ankle_floor := _tread_height(ankle, motor.global_position.y + leg.terrain_height)
	var toe_floor := _tread_height(ankle + toe_offset, ankle_floor)
	var toe_clearance := leg.ball_height - toe_offset.y
	var supported_y := maxf(ankle_floor + leg.ankle_height, toe_floor + toe_clearance)
	return supported_y - maxf(leg.ankle_height, toe_clearance) - motor.global_position.y

func _sole_height_error(joint: Vector3, sole_height: float, support: Node3D) -> float:
	var sole := joint - Vector3.UP * sole_height
	ray.from = sole + Vector3.UP * 0.10
	ray.to = sole + Vector3.DOWN * 0.10
	var hit := motor.get_world_3d().direct_space_state.intersect_ray(ray)
	if hit.get("collider") != support or hit.normal.y < cos(motor.floor_max_angle):
		return 0.0
	return hit.position.y + sole_height / hit.normal.y - joint.y

func _tread_plant(leg: Leg, ankle_floor: float, crouch: float) -> Transform3D:
	var plant := leg.target
	var ankle := plant.origin
	var toe_offset := plant.basis * leg.ankle_to_ball
	var toe := ankle + toe_offset
	var toe_floor := _tread_height(toe, ankle_floor) if crouch < 1.0 else ankle_floor
	# At rest, fit the length of the sole onto the ankle's tread. Trace the
	# intervening riser to find the smallest horizontal shift that clears it.
	if absf(toe_floor - ankle_floor) > 0.04:
		var low := ankle if ankle_floor < toe_floor else toe
		var high := toe if ankle_floor < toe_floor else ankle
		ray.from = Vector3(low.x, (ankle_floor + toe_floor) * 0.5, low.z)
		ray.to = Vector3(high.x, ray.from.y, high.z)
		var edge := motor.get_world_3d().direct_space_state.intersect_ray(ray)
		if not edge.is_empty() and absf(edge.normal.y) < 0.15:
			var inward: Vector3 = edge.normal if ankle_floor < toe_floor else -edge.normal
			var depth := inward.dot(Vector3(edge.position) - toe)
			plant.origin += inward * (maxf(depth, 0.0) + 0.022) * (1.0 - crouch)
	var clearance := maxf(leg.ankle_height, leg.ball_height - toe_offset.y)
	plant.origin.y = ankle_floor + clearance
	return plant

func _smooth_floor_offset(leg: Leg, target: float, delta: float) -> float:
	if not leg.has_floor_offset:
		leg.has_floor_offset = true
		leg.floor_offset = target
		leg.offset_velocity = 0.0
		return target
	var error := leg.floor_offset - target
	var slow_part := (leg.offset_velocity + OFFSET_FAST_RATE * error) / (OFFSET_FAST_RATE - OFFSET_SLOW_RATE)
	var fast_part := (error - slow_part) * exp(-OFFSET_FAST_RATE * delta)
	slow_part *= exp(-OFFSET_SLOW_RATE * delta)
	leg.floor_offset = target + slow_part + fast_part
	leg.offset_velocity = -OFFSET_SLOW_RATE * slow_part - OFFSET_FAST_RATE * fast_part
	return leg.floor_offset

func _tread_height(point: Vector3, fallback: float) -> float:
	ray.from = Vector3(point.x, fallback + 0.49, point.z)
	ray.to = ray.from + Vector3.DOWN * 0.98
	var hit := motor.get_world_3d().direct_space_state.intersect_ray(ray)
	return hit.position.y if not hit.is_empty() and hit.normal.y >= cos(motor.floor_max_angle) else fallback

func _solve_leg(leg: Leg, delta: float, step_stride := 0.0, crouch := 0.0, walk := 0.0, weight := 1.0) -> void:
	var target := skeleton.global_transform.affine_inverse() * leg.target
	if weight < 1.0:
		target = skeleton.get_bone_global_pose(leg.foot).interpolate_with(target, weight)
	var pole := Vector3.ZERO
	var stride := 0.0
	if leg.on_slope:
		stride = step_stride if leg.on_steps else _slope_stride
		# The thigh carries the knee hinge through strafes and turns, even in
		# frames where the authored leg is too straight to infer its bend plane.
		var thigh := skeleton.get_bone_global_pose(leg.thigh)
		pole = thigh.origin.direction_to(target.origin).cross(thigh.basis * leg.knee_hinge)
		var knee_weight := maxf(stride, crouch if leg.on_steps else 0.0)
		if knee_weight > 0.0:
			# Follow the authored knee, including the outward bend in a crouch.
			var knee := skeleton.get_bone_global_pose(leg.shin).origin
			var ankle := skeleton.get_bone_global_pose(leg.foot).origin
			var bend := (knee - thigh.origin).slide(thigh.origin.direction_to(ankle))
			var goal := knee + 0.40 * (bend.normalized() if not bend.is_zero_approx() else pole)
			if stride > 0.0:
				if leg.stride_pole.is_zero_approx():
					leg.stride_pole = goal
				leg.stride_pole = leg.stride_pole.lerp(goal, 1.0 - pow(0.5, delta / 0.05))
				# Ease out the moving knee's lag as the crouch settles.
				goal = goal.lerp(leg.stride_pole, stride / knee_weight)
			pole = pole.normalized().lerp(thigh.origin.direction_to(goal), knee_weight)
	elif walk > 0.0:
		# Near extension the projected knee can cross the hip-to-ankle axis.
		# The thigh's hinge keeps the walking knee bending to the same side.
		var thigh := skeleton.get_bone_global_pose(leg.thigh)
		var knee := skeleton.get_bone_global_pose(leg.shin).origin
		var axis := thigh.origin.direction_to(target.origin)
		var bend := (knee - thigh.origin).slide(axis).normalized()
		pole = bend.lerp(axis.cross(thigh.basis * leg.knee_hinge).normalized(), walk)
	if stride <= 0.0:
		leg.stride_pole = Vector3.ZERO
	ALSTwoBoneIK.solve(skeleton, leg.thigh, leg.shin, leg.foot, target, pole, MIN_KNEE_BEND if leg.on_slope else walk * MIN_KNEE_BEND)
	if stride > 0.0:
		_align_stride_ankle(leg, target.basis, stride * (1.0 - leg.weight))

func _align_stride_ankle(leg: Leg, target: Basis, weight: float) -> void:
	# CR_Als limits the terrain rotation in calf space after solving the leg.
	# UE yaw/pitch/roll map to Godot -Y/Z/X in the imported skeleton.
	var calf := skeleton.get_bone_global_pose(leg.shin).basis
	var original := skeleton.global_basis.inverse() * leg.stride_rotation
	var rest_inverse := leg.ankle_rest.inverse()
	var current := (calf.inverse() * original * rest_inverse).get_euler(EULER_ORDER_YZX)
	var wanted := (calf.inverse() * target * rest_inverse).get_euler(EULER_ORDER_YZX)
	var lower := Vector3(0.0, deg_to_rad(-40.0), 0.0).min(current)
	var upper := Vector3(0.0, deg_to_rad(20.0), 0.0).max(current)
	var fitted := calf * Basis.from_euler(wanted.clamp(lower, upper), EULER_ORDER_YZX) * leg.ankle_rest
	var ankle := skeleton.get_bone_global_pose(leg.foot)
	ankle.basis = ankle.basis.slerp(fitted, weight)
	skeleton.set_bone_global_pose(leg.foot, ankle)

func plant_mantle_foot(support: Node3D) -> void:
	if support == null:
		return
	var leg := legs[1]
	leg.support = support
	leg.anchor = support.global_transform.affine_inverse() * skeleton.global_transform * skeleton.get_bone_global_pose(leg.foot)
	leg.weight = 1.0
	leg.planted = true

func release_anchors() -> void:
	_previous_walk_direction = Vector3.ZERO
	_walk_turn_rate = 0.0
	_slope_stride = 0.0
	_step_stride = 0.0
	_hip_velocity = 0.0
	_previous_locks = Vector2.ZERO
	lean = Vector2.ZERO
	hip_offset = 0.0
	for leg in legs:
		leg.support = null
		leg.planted = false
		leg.releasing = false
		leg.has_last_foot = false
		leg.weight = 0.0
		leg.on_slope = false
		leg.on_steps = false
		leg.stride_normal = Vector3.UP
		leg.stride_pole = Vector3.ZERO
		leg.has_floor_offset = false
		leg.has_swing_sample = false
		leg.terrain_height = 0.0
		leg.landing_offset = 0.0
		leg.has_previous_ik = false
