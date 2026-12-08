class_name ALSCharacter
extends CharacterBody3D

const DebugView = preload("debug_view.gd")
var debug_view: DebugView

enum Overlay { DEFAULT, RIFLE, PISTOL_ONE_HANDED, PISTOL_TWO_HANDED, TORCH, INJURED, BOX, BOW, BINOCULARS }
enum RotationMode { VIEW_DIRECTION, VELOCITY_DIRECTION, AIMING }

# MS_Als_Normal acceleration in m/s² at quarter intervals between run and sprint.
const SPRINT_ACCELERATION: Array[float] = [20.0, 12.925, 9.197, 7.746, 7.5]
# B_Als_Character has 20 m/s² maximum acceleration and 0.15 air control.
const AIR_ACCELERATION := 3.0
const AIR_BOOST_MULTIPLIER := 2.0
const AIR_BOOST_SPEED := 0.25
# Movement-only geometry includes the invisible inclines under the ALS playground stairs.
const MOVEMENT_SURFACES := 1 << 3
const MAX_STEP_HEIGHT := 0.45 # ALS CharacterMovement, in metres.
const MIN_ANALOG_SPEED := 0.25
const CROUCH_SLOW_WALK_SPEED := 1.5
const GROUND_PREDICTION := preload("res://addons/godot_als/player/ground_prediction.tres")

@export var walk_speed := 1.75
@export var crouch_speed := 2.0
@export var run_speed := 3.75
@export var sprint_speed := 6.5
@export var jump_speed := 4.2 # B_Als_Character JumpZVelocity, converted from 420 cm/s.
@export var desired_rotation_mode := RotationMode.VIEW_DIRECTION
@onready var locomotion: ALSLocomotion = $Locomotion
@onready var traversal: ALSTraversal = $Traversal
@onready var ragdoll: ALSRagdoll = $Ragdoll
@onready var feet: ALSFootPlacement = $Feet
@onready var _unarmed_look := preload("unarmed_look.gd").new(feet.skeleton)
@onready var rifle: ALSRifleOverlay = $Rifle
@onready var pistol: ALSPistolOverlay = $Pistol
@onready var carry_overlay: ALSCarryOverlay = $CarryOverlay
@onready var _skin := preload("res://addons/godot_als/player/character_skin.gd").new(
		self, feet.skeleton, feet.skeleton.get_node("ALS"), find_children("*", "BoneAttachment3D", false, false))
@onready var _collider: CollisionShape3D = $CollisionShape3D
@onready var _capsule := _collider.shape as CapsuleShape3D
@onready var _standing_height := _capsule.height
const CROUCH_HEIGHT := 1.12 # Twice the ALS crouched half-height of 56 cm.
var _headroom := PhysicsShapeQueryParameters3D.new()
var ground_velocity := Vector3.ZERO
var gait := "Idle"
var rotation_mode := RotationMode.VIEW_DIRECTION
var _spawn: Vector3
var _spawn_yaw: float
var _floor_body: CollisionObject3D
var _floor_yaw := 0.0
var _predicted_contact := KinematicCollision3D.new()
var _step_contact := KinematicCollision3D.new()
var _floor_probe := PhysicsRayQueryParameters3D.new()
var _sprint_course := Vector3.ZERO
var _ground_acceleration: float = SPRINT_ACCELERATION[0]
var _landing_brake_time := 0.0
var _landing_friction_factor := 0.0

# View angles are independent of travel. The visual rig faces +Z at zero heading.
var view_heading := PI
var view_pitch := 0.0

func view_location() -> Vector3:
	# Unreal measures eye height above the capsule center: 64 cm standing,
	# or 80% of the crouched half-height.
	var standing_eye := _standing_height * 0.5 + 0.64
	var crouched_eye := CROUCH_HEIGHT * 0.5 * 1.8
	return global_position + Vector3.UP * lerpf(standing_eye, crouched_eye, locomotion.crouch_weight)

func _ready() -> void:
	_spawn = global_position
	# The camera and locomotion headings are world-space. Read the start marker
	# before aligning the physics body to the world axes.
	_spawn_yaw = atan2(global_basis.z.x, global_basis.z.z)
	global_rotation = Vector3.ZERO
	_reset_spawn_facing()
	# Sweep only the space the upper hemisphere would occupy on standing.
	var extension := CapsuleShape3D.new()
	extension.radius = _capsule.radius
	extension.height = _standing_height - CROUCH_HEIGHT + 2.0 * _capsule.radius
	_headroom.shape = extension
	_headroom.exclude = [get_rid()]
	_headroom.collision_mask = collision_mask
	_floor_probe.exclude = [get_rid()]
	_floor_probe.collision_mask = collision_mask

func current_overlay() -> Overlay:
	if carry_overlay.equipped:
		return carry_overlay.mode
	if pistol.equipped:
		return Overlay.PISTOL_TWO_HANDED if pistol.two_handed else Overlay.PISTOL_ONE_HANDED
	return Overlay.RIFLE if rifle.equipped else Overlay.DEFAULT

func select_overlay(mode: Overlay) -> void:
	if mode == current_overlay():
		return
	var wants_pistol := mode in [Overlay.PISTOL_ONE_HANDED, Overlay.PISTOL_TWO_HANDED]
	pistol.select(wants_pistol, mode == Overlay.PISTOL_TWO_HANDED)
	carry_overlay.select(mode)
	rifle.equipped = mode == Overlay.RIFLE
	# The incoming sampled overlay owns the crossfade from the last visible pose.
	if wants_pistol or rifle.equipped:
		carry_overlay.yield_upper_pose()
	if carry_overlay.equipped or rifle.equipped:
		pistol.suspend()
	if wants_pistol or carry_overlay.equipped:
		rifle.suspend()
	if ragdoll.state != ALSRagdoll.State.INACTIVE or locomotion.is_standing_up():
		pistol.suspend()
		carry_overlay.suspend()

func _can_stand() -> bool:
	var center := (_standing_height + CROUCH_HEIGHT) * 0.5 - _capsule.radius
	_headroom.transform = global_transform.translated_local(Vector3.UP * center)
	return get_world_3d().direct_space_state.intersect_shape(_headroom, 1).is_empty()

func _set_crouched(value: bool) -> void:
	locomotion.crouched = value
	_capsule.height = CROUCH_HEIGHT if value else _standing_height
	_collider.position.y = _capsule.height * 0.5

func respawn() -> void:
	_unarmed_look.reset()
	_skin.stop()
	ragdoll.reset()
	_set_crouched(false)
	rifle.suspend()
	pistol.suspend()
	carry_overlay.suspend()
	locomotion.rifle_stance_time = 0.0
	global_position = _spawn
	velocity = Vector3.ZERO
	ground_velocity = Vector3.ZERO
	_ground_acceleration = SPRINT_ACCELERATION[0]
	_landing_brake_time = 0.0
	_sprint_course = Vector3.ZERO
	_floor_body = null
	feet.release_anchors()
	traversal.reset()
	locomotion.model.position = Vector3.ZERO
	_reset_spawn_facing()
	reset_physics_interpolation()

func _reset_spawn_facing() -> void:
	view_heading = wrapf(_spawn_yaw + PI, -PI, PI)
	view_pitch = 0.0
	locomotion.reset_pose(view_heading)

func _advance_ragdoll(delta: float) -> bool:
	if ragdoll.state == ALSRagdoll.State.INACTIVE:
		ragdoll.remember_animation(delta)
		return false
	_unarmed_look.reset()
	if ragdoll.state == ALSRagdoll.State.GETTING_UP:
		_skin.capture()
	else:
		_skin.stop()
	ragdoll.advance(delta)
	gait = "Ragdoll" if ragdoll.state == ALSRagdoll.State.SIMULATING else "Getting up"
	return true

func _gait_speed(walking: bool, sprinting: bool) -> float:
	if locomotion.crouched:
		return minf(crouch_speed, CROUCH_SLOW_WALK_SPEED) if walking else crouch_speed
	if walking:
		return walk_speed
	return sprint_speed if sprinting else run_speed

func _advance_locomotion(delta: float, direction: Vector3, walking: bool, wants_sprint: bool,
		aiming: bool, jump_pressed := false, keyboard_steering := false) -> void:
	var strength := direction.length()
	var driven := not direction.is_zero_approx()
	var requested := _gait_speed(walking, wants_sprint)
	if debug_view and debug_view.visible:
		debug_view.track_motion(direction, requested, "Walking" if walking else ("Sprinting" if wants_sprint else "Running"))
	# ALS limits speed from analog input while acceleration still follows stick strength.
	var input_speed := maxf(MIN_ANALOG_SPEED, requested * strength)
	var planar := Vector3(velocity.x, 0, velocity.z)
	var holding_prop := rifle.equipped or rifle.visible or pistol.equipped or carry_overlay.prop.is_visible_in_tree()
	if holding_prop or traversal.action == ALSTraversal.Action.MANTLE or locomotion.is_exiting_mantle() or locomotion.is_standing_up():
		_skin.capture()
	else:
		_skin.stop()
	if traversal.action != ALSTraversal.Action.NONE:
		_unarmed_look.reset()
		var rolling := traversal.action == ALSTraversal.Action.ROLL
		gait = "Roll" if rolling else traversal.band + " mantle"
		traversal.advance_action(delta, driven)
		_update_traversal_pose(delta, rolling)
		return
	var was_grounded := is_on_floor()
	var launched := was_grounded and jump_pressed
	var acceleration_limit := 0.0
	var braking := 0.0
	var air_velocity_remainder := Vector3.ZERO
	if was_grounded and not launched:
		var speed_before_move := planar.length()
		var friction: float
		if locomotion.crouched:
			# MS_Als_Normal uses the same crouched movement settings across the gait range.
			acceleration_limit = 25.0
			braking = 20.0
			friction = 10.0
		else:
			var walk_to_run := clampf(inverse_lerp(walk_speed, run_speed, speed_before_move), 0.0, 1.0)
			var run_to_sprint := clampf(inverse_lerp(run_speed, sprint_speed, speed_before_move), 0.0, 1.0)
			braking = lerpf(lerpf(15.0, 12.5, walk_to_run), 5.0, run_to_sprint)
			friction = lerpf(lerpf(5.0, 4.0, walk_to_run), 0.5, run_to_sprint)
			var sample := run_to_sprint * (SPRINT_ACCELERATION.size() - 1)
			var index := mini(floori(sample), SPRINT_ACCELERATION.size() - 2)
			acceleration_limit = lerpf(SPRINT_ACCELERATION[index], SPRINT_ACCELERATION[index + 1], sample - index)
		# UE scales input with the last walking update's acceleration limit.
		# The mantle holds that limit from the approach until the first step on top.
		var input_acceleration := _ground_acceleration if locomotion.is_exiting_mantle() else acceleration_limit
		_ground_acceleration = acceleration_limit
		if _landing_brake_time > 0.0:
			braking += friction * _landing_friction_factor * speed_before_move
			_landing_brake_time = maxf(0.0, _landing_brake_time - delta)
		if keyboard_steering:
			var rate := input_acceleration if input_speed >= speed_before_move else braking
			planar = direction.normalized() * move_toward(speed_before_move, input_speed, rate * delta)
		elif driven:
			# CharacterMovement turns the existing velocity with ground friction, then adds input acceleration.
			var speed_limit := maxf(input_speed, speed_before_move - braking * delta)
			planar = planar.lerp(direction.normalized() * speed_before_move, minf(delta * friction, 1.0))
			planar = (planar + direction * input_acceleration * delta).limit_length(speed_limit)
		else:
			planar = planar.move_toward(Vector3.ZERO, braking * delta)
		if not driven and planar.length() <= 0.1:
			planar = Vector3.ZERO
		velocity.y = 0.0
	else:
		if launched:
			velocity.y = jump_speed
		# PhysFalling applies input acceleration on the launch tick as well. With
		# zero lateral friction, turning adds to momentum and releasing input coasts.
		var speed_before_move := planar.length()
		var air_acceleration := AIR_ACCELERATION
		if speed_before_move < AIR_BOOST_SPEED:
			air_acceleration *= AIR_BOOST_MULTIPLIER
		var speed_limit := maxf(speed_before_move, input_speed)
		var end_planar := (planar + direction * air_acceleration * delta).limit_length(speed_limit)
		air_velocity_remainder = (end_planar - planar) * 0.5
		planar += air_velocity_remainder
	velocity.x = planar.x
	velocity.z = planar.z
	# Unreal's falling movement sweeps using the average vertical velocity of
	# the tick, including the launch tick. Keep the end velocity for the next tick.
	var half_gravity_step := 0.0
	if launched or not is_on_floor():
		half_gravity_step = get_gravity().y * delta * 0.5
		velocity.y += half_gravity_step
	var incoming_y := velocity.y + half_gravity_step
	# CharacterMovement lifts the horizontal displacement onto the walkable plane.
	var follow_floor := was_grounded and not launched and (is_on_movement_surface()
			or (not planar.is_zero_approx() and not is_equal_approx(get_floor_normal().y, 1.0)))
	var slope_velocity_y := 0.0
	if follow_floor:
		var normal := get_floor_normal()
		if normal.y >= cos(floor_max_angle):
			slope_velocity_y = -normal.dot(planar) / normal.y
		velocity.y = slope_velocity_y
	var step_rise := 0.0
	# While balanced on a verified lip the lower tread can be a full step below.
	var lower_tread_depth := floor_snap_length
	if was_grounded and get_floor_normal().y < cos(floor_max_angle):
		lower_tread_depth = maxf(floor_snap_length, MAX_STEP_HEIGHT)
	if was_grounded and not launched and not planar.is_zero_approx():
		step_rise = _step_up_rise(planar * delta)
		if step_rise > 0.0:
			global_position.y += step_rise
	move_and_slide()
	if was_grounded and not launched and not is_on_floor() and (step_rise > 0.0 or _has_lower_tread(lower_tread_depth)):
		_snap_to_step()
	if follow_floor:
		apply_floor_snap()
		# The ramp rise belongs to this sweep. Only platform momentum carries
		# into a walk-off, just as it does when stepping off level ground.
		velocity.y = 0.0 if is_on_floor() else velocity.y - slope_velocity_y
	# The sweep uses midpoint velocity. Carry the second half of the acceleration
	# into the next tick, respecting walls and any velocity inherited from a platform.
	velocity += air_velocity_remainder
	if is_on_wall() and not air_velocity_remainder.is_zero_approx():
		for i in get_slide_collision_count():
			var normal := get_slide_collision(i).get_normal()
			if absf(normal.y) < cos(floor_max_angle):
				var wall := Vector3(normal.x, 0.0, normal.z).normalized()
				velocity -= wall * minf(velocity.dot(wall), 0.0)
	var touchdown := not was_grounded and is_on_floor()
	var impact_speed := 0.0
	if touchdown:
		impact_speed = get_platform_velocity().y - incoming_y
		var travel := planar + air_velocity_remainder
		var momentum := Vector3(travel.x, incoming_y, travel.z)
		if try_impact_ragdoll(impact_speed, momentum):
			_update_traversal_pose(delta)
			return
		if traversal.try_landing_roll(impact_speed, travel, delta):
			gait = "Landing roll"
			_update_traversal_pose(delta, true)
			return
	if touchdown and locomotion.air_phase == ALSLocomotion.AirPhase.FALLING:
		_landing_brake_time = 0.5
		_landing_friction_factor = 3.0 if not driven else 0.5
	elif not is_on_floor():
		_landing_brake_time = 0.0
		velocity.y += half_gravity_step
	var measured := get_real_velocity()
	var support_yaw := 0.0
	if is_on_floor():
		measured -= get_platform_velocity()
		var support := _get_floor_body()
		if is_instance_valid(support):
			var forward := support.global_transform.basis.z
			var new_yaw := atan2(forward.x, forward.z)
			if support == _floor_body:
				support_yaw = angle_difference(_floor_yaw, new_yaw)
			_floor_yaw = new_yaw
		_floor_body = support
	else:
		_floor_body = null
	measured.y = 0.0
	var previous := ground_velocity
	ground_velocity = measured
	var speed := measured.length()
	var sprint_amount := smoothstep(run_speed, sprint_speed, speed)
	var pose_velocity := Vector3(measured.x, -impact_speed, measured.z) if is_on_floor() else velocity
	var acceleration := (measured - previous) / delta
	var limit := acceleration_limit if acceleration.dot(measured) >= 0.0 else braking
	var normalized_accel := (acceleration / limit).limit_length() if limit > 0.0 else Vector3.ZERO
	var sprint_override := is_on_floor() and wants_sprint and driven and desired_rotation_mode == RotationMode.VIEW_DIRECTION
	rotation_mode = RotationMode.VELOCITY_DIRECTION if sprint_override else desired_rotation_mode
	if aiming:
		rotation_mode = RotationMode.AIMING
	locomotion.aiming = aiming
	var relax := not is_on_floor() or (wants_sprint and speed > run_speed + 0.1)
	rifle.advance_state(delta, aiming and rifle.equipped, relax)
	pistol.advance_state(delta, aiming and pistol.equipped, relax)
	carry_overlay.advance_state(delta, aiming and carry_overlay.can_aim, relax)
	locomotion.pistol_stance_weight = pistol.stance_weight
	locomotion.pistol_stance_time = pistol.stance_time
	locomotion.rifle_stance_time = rifle.stance_time
	var velocity_facing := rotation_mode == RotationMode.VELOCITY_DIRECTION
	var facing_direction := measured if speed >= 0.01 else direction
	var travel_heading := atan2(facing_direction.x, facing_direction.z)
	locomotion.update_pose(delta, pose_velocity, normalized_accel, view_heading, travel_heading, velocity_facing,
			wants_sprint, driven, is_on_floor(), support_yaw, sprint_amount, launched, _landing_proximity(),
			_floor_body is AnimatableBody3D or _floor_body is RigidBody3D, speed >= walk_speed + 0.10, wants_sprint and speed >= run_speed + 0.10)
	var local_accel := Basis(Vector3.UP, -locomotion.heading) * acceleration
	local_accel.x *= 1.0 - sprint_amount # The sprint clip has its own authored lateral lean.
	local_accel *= 1.0 - locomotion.recovery_lean_weight
	var sprint := sprint_amount if is_on_floor() else 0.0
	carry_overlay.prepare_pose(delta, view_pitch, sprint)
	carry_overlay.apply_ground_pose()
	var alternate_stance := rifle.equipped or pistol.equipped or carry_overlay.equipped
	var adjustment := feet.update_pose(delta, locomotion, local_accel, is_on_floor(), alternate_stance)
	if adjustment >= 0:
		locomotion.adjust_foot(adjustment)
	if locomotion.is_standing_up():
		rifle.suspend()
		pistol.suspend()
		carry_overlay.suspend()
	else:
		var yaw := angle_difference(locomotion.heading, view_heading)
		rifle.update_pose(delta, view_pitch, yaw, sprint)
		pistol.update_pose(delta, view_pitch, yaw, sprint)
		carry_overlay.apply_pose(yaw)
	if current_overlay() == Overlay.DEFAULT:
		var look_heading := view_heading
		if velocity_facing:
			look_heading = atan2(direction.x, direction.z) if driven else locomotion.heading
		_unarmed_look.update(delta, 0.0 if velocity_facing else view_pitch, look_heading, locomotion.heading, driven,
				1.0 - locomotion.standing_up_weight)
	else:
		_unarmed_look.reset()
	if not is_on_floor():
		gait = "Airborne"
	elif locomotion.is_turning():
		gait = "Turning"
	elif locomotion.crouched:
		gait = "Crouch walk" if speed >= 0.10 else "Crouch"
	elif speed < 0.10:
		gait = "Idle"
	elif speed <= walk_speed + 0.1:
		gait = "Walk"
	elif speed <= run_speed + 0.1:
		gait = "Run"
	else:
		gait = "Sprint"

func toggle_ragdoll() -> void:
	if ragdoll.state == ALSRagdoll.State.SIMULATING:
		ragdoll.request_recovery()
		return
	var momentum := get_real_velocity() if is_on_floor() else velocity
	ragdoll.start(momentum, ALSRagdoll.Recovery.MANUAL)
	traversal.reset()
	_set_crouched(false)
	_update_traversal_pose(0.0)
	gait = "Ragdoll"

func try_impact_ragdoll(impact_speed: float, momentum: Vector3) -> bool:
	if impact_speed < ALSRagdoll.IMPACT_SPEED:
		return false
	ragdoll.start(momentum)
	gait = "Ragdoll"
	return true

func _update_traversal_pose(delta: float, rolling := false) -> void:
	if ragdoll.state != ALSRagdoll.State.INACTIVE:
		_skin.stop()
		rifle.suspend()
		pistol.suspend()
		carry_overlay.suspend()
	else:
		rifle.advance_state(delta, false, true)
		rifle.update_pose(delta, view_pitch, 0.0, 0.0)
		pistol.advance_state(delta, false, true)
		pistol.update_pose(delta, view_pitch, 0.0, 0.0)
		carry_overlay.advance_state(delta, false, true)
		carry_overlay.prepare_pose(delta, view_pitch, 0.0)
		carry_overlay.apply_pose(0.0)
	_landing_brake_time = 0.0
	_floor_body = null
	ground_velocity = (get_real_velocity() - get_platform_velocity()).slide(Vector3.UP) if rolling and is_on_floor() else Vector3.ZERO
	if not _sprint_course.is_zero_approx() and (traversal.action == ALSTraversal.Action.MANTLE or locomotion.is_exiting_mantle()):
		_sprint_course = Basis(Vector3.UP, locomotion.heading).z
	else:
		_sprint_course = Vector3.ZERO
	feet.release_anchors()
	if locomotion.is_exiting_mantle():
		feet.plant_mantle_foot(_get_floor_body())

func _landing_proximity() -> float:
	if is_on_floor() or velocity.y > -2.0:
		return 0.0
	# ALS sweeps the body along its velocity, extending the search as fall speed increases.
	var descent := clampf(-velocity.y, 2.0, 40.0)
	var distance := remap(descent, 2.0, 40.0, 1.5, 20.0)
	var travel := Vector3(velocity.x, -descent, velocity.z).normalized() * distance
	var hit := test_move(global_transform, travel, _predicted_contact, safe_margin, true)
	if debug_view and debug_view.enabled(DebugView.View.TRACES) and float(locomotion.curves.get_meta("GroundPredictionBlock")) < 0.999:
		var walkable := hit and _predicted_contact.get_normal().y >= cos(floor_max_angle)
		var fraction := _predicted_contact.get_travel().dot(travel) / travel.length_squared() if walkable else 1.0
		debug_view.record(&"landing", DebugView.View.TRACES, _collider.global_transform, travel,
				clampf(fraction, 0, 1), DebugView.DOWNWARD_SWEEP, _capsule, _predicted_contact.get_position() if walkable else Vector3.INF)
	if not hit:
		return 0.0
	if _predicted_contact.get_normal().y < cos(floor_max_angle):
		return 0.0
	var fraction := clampf(_predicted_contact.get_travel().dot(travel) / travel.length_squared(), 0.0, 1.0)
	return GROUND_PREDICTION.sample(fraction)

func is_on_movement_surface() -> bool:
	return is_instance_valid(_floor_body) and (_floor_body.collision_layer & MOVEMENT_SURFACES) != 0

func _step_up_rise(travel: Vector3) -> float:
	var start := global_transform
	if not test_move(start, travel, _step_contact, safe_margin):
		return 0.0
	var normal := _step_contact.get_normal()
	if normal.y >= cos(floor_max_angle) or normal.dot(travel) >= 0.0:
		return 0.0
	# Check the tread just inside the struck face. The contact point on a tall
	# wall can be below the step limit even though the top is out of reach.
	var lip := _step_contact.get_position() - normal.slide(Vector3.UP).normalized() * (safe_margin + 0.01)
	_floor_probe.from = Vector3(lip.x, start.origin.y + MAX_STEP_HEIGHT + safe_margin, lip.z)
	_floor_probe.to = Vector3(lip.x, start.origin.y, lip.z)
	var tread := get_world_3d().direct_space_state.intersect_ray(_floor_probe)
	if tread.is_empty() or tread.normal.y < cos(floor_max_angle):
		return 0.0
	var lift: float = tread.position.y - start.origin.y
	if lift <= safe_margin or lift > MAX_STEP_HEIGHT:
		return 0.0
	# Sweep up, forward and back down. The rounded capsule rises only as far
	# as this tick's horizontal travel takes it over the lip.
	var up := Vector3.UP * (lift + 2.0 * safe_margin)
	if test_move(start, up, _step_contact, safe_margin):
		return 0.0
	var raised := start.translated(up)
	if test_move(raised, travel, _step_contact, safe_margin):
		return 0.0
	if not test_move(raised.translated(travel), -up, _step_contact, safe_margin):
		return 0.0
	if _step_contact.get_collider() != tread.collider or _step_contact.get_normal().y <= 0.0:
		return 0.0
	return maxf(0.0, up.y + _step_contact.get_travel().y)

func _has_lower_tread(depth: float) -> bool:
	_floor_probe.from = global_position + Vector3.UP * safe_margin
	_floor_probe.to = global_position + Vector3.DOWN * depth
	var hit := get_world_3d().direct_space_state.intersect_ray(_floor_probe)
	return not hit.is_empty() and hit.normal.y >= cos(floor_max_angle)

func _snap_to_step() -> void:
	var walkable_angle := floor_max_angle
	floor_max_angle = deg_to_rad(89.0)
	apply_floor_snap()
	floor_max_angle = walkable_angle

func _get_floor_body() -> CollisionObject3D:
	for i in get_slide_collision_count():
		var hit := get_slide_collision(i)
		if hit.get_normal().dot(Vector3.UP) >= cos(floor_max_angle):
			return hit.get_collider() as CollisionObject3D
	# Floor snapping can maintain contact without a reported slide collision.
	_floor_probe.from = global_position + Vector3.UP * 0.15
	_floor_probe.to = global_position + Vector3.DOWN * (floor_snap_length + 0.08)
	var hit := get_world_3d().direct_space_state.intersect_ray(_floor_probe)
	return hit.get("collider") as CollisionObject3D
