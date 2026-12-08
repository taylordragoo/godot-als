class_name ALSBot
extends ALSCharacter

## Instance bot.tscn on a navigation mesh. The sequence and move_location correspond
## to the Unreal BT_Als tree and its MoveLocation blackboard key.
enum State { FOCUS_PLAYER, PICK_DESTINATION, MOVE_TO, WAIT }
enum Gait { WALK, RUN, SPRINT }

## Defaults to the local ALS player. A Marker3D can supply a custom eye position.
@export var focus_target: Node3D
@export var desired_gait := Gait.RUN
@export var desired_overlay := Overlay.DEFAULT
@export var crouching := false
@export var aim_at_target := false
@export_range(0.1, 100.0, 0.1, "suffix:m") var roam_radius := 10.0
@export_range(0.0, 60.0, 0.1, "suffix:s") var wait_time := 4.0

@onready var agent: NavigationAgent3D = $NavigationAgent3D
var state := State.FOCUS_PLAYER
var move_location := Vector3.ZERO
var _focus: Node3D
var _remaining := 0.0
var _safe_velocity := Vector3.ZERO
var _waypoint_index := -1
var _waypoint_distance := INF
var _stalled_time := 0.0

func _ready() -> void:
	super()
	select_overlay(desired_overlay)
	agent.velocity_computed.connect(_on_velocity_computed)

func respawn() -> void:
	super()
	_stop_navigation(State.FOCUS_PLAYER, 0.0)
	agent.set_velocity_forced(Vector3.ZERO)

func _physics_process(delta: float) -> void:
	if global_position.y < -8.0:
		respawn()
	if _advance_ragdoll(delta):
		_stop_navigation(State.FOCUS_PLAYER, 0.0)
		return
	if traversal.action == ALSTraversal.Action.NONE and not locomotion.is_standing_up():
		var wants_crouch := crouching and is_on_floor()
		if wants_crouch != locomotion.crouched and (wants_crouch or _can_stand()):
			_set_crouched(wants_crouch)
	var walking := desired_gait == Gait.WALK
	var aiming := aim_at_target and is_instance_valid(_focus) and _focus.is_inside_tree() and not locomotion.is_standing_up()
	var sprinting := desired_gait == Gait.SPRINT and not aiming and not locomotion.crouched
	var speed := maxf(0.0, _gait_speed(walking, sprinting))
	agent.max_speed = speed
	var direction := _advance_sequence(delta, speed)
	_advance_locomotion(delta, direction, walking, sprinting, aiming)
	ragdoll.blend_air_release(delta)

func _advance_sequence(delta: float, speed: float) -> Vector3:
	_remaining = maxf(0.0, _remaining - delta)
	if not is_instance_valid(_focus) or not _focus.is_inside_tree():
		if state != State.FOCUS_PLAYER:
			_stop_navigation(State.FOCUS_PLAYER, 0.0)
	match state:
		State.FOCUS_PLAYER:
			if _remaining == 0.0:
				if is_instance_valid(focus_target) and focus_target.is_inside_tree():
					_focus = focus_target
				else:
					_focus = get_tree().get_first_node_in_group(&"als_player") as Node3D
				if is_instance_valid(_focus) and _focus.is_inside_tree():
					state = State.PICK_DESTINATION
				else:
					_remaining = 0.25
		State.PICK_DESTINATION:
			if _remaining == 0.0 and not _pick_destination():
				_remaining = 0.25
		State.MOVE_TO:
			var next := agent.get_next_path_position()
			if agent.is_navigation_finished():
				if agent.is_target_reached():
					_stop_navigation(State.WAIT, wait_time)
				else:
					_stop_navigation(State.PICK_DESTINATION, 0.25)
			else:
				var to_next := (next - global_position).slide(Vector3.UP)
				_track_progress(delta, to_next.length())
				if state == State.MOVE_TO:
					var remaining_distance := global_position.distance_to(move_location)
					# Slow the approach using the ALS sprint braking rate of 5 m/s².
					var approach_speed := minf(speed, sqrt(2.0 * 5.0 * remaining_distance))
					agent.velocity = to_next.normalized() * approach_speed
		State.WAIT:
			if _remaining == 0.0:
				state = State.FOCUS_PLAYER
	if is_instance_valid(_focus) and _focus.is_inside_tree():
		var point := (_focus as ALSCharacter).view_location() if _focus is ALSCharacter else _focus.global_position
		var offset := point - view_location()
		var horizontal := Vector2(offset.x, offset.z)
		if not horizontal.is_zero_approx():
			view_heading = atan2(offset.x, offset.z)
		view_pitch = clampf(atan2(offset.y, horizontal.length()), deg_to_rad(-63), deg_to_rad(55))
	if state != State.MOVE_TO or speed <= 0.0:
		return Vector3.ZERO
	var steering := _safe_velocity if agent.avoidance_enabled else agent.velocity
	return (steering.slide(Vector3.UP) / speed).limit_length()

func _pick_destination() -> bool:
	var map := agent.get_navigation_map()
	if not map.is_valid() or NavigationServer3D.map_get_iteration_id(map) == 0:
		return false
	# A path query can return a partial path on a disconnected island. Accept only
	# candidates whose final waypoint reaches the sampled XZ point within the radius.
	for attempt in 8:
		var offset := Vector3.RIGHT.rotated(Vector3.UP, randf() * TAU) * roam_radius * sqrt(randf())
		var point := global_position + offset
		var path := NavigationServer3D.map_get_path(map, global_position, point, true, agent.navigation_layers)
		if path.is_empty():
			continue
		var end := path[-1]
		if (end - point).slide(Vector3.UP).length() > 0.05 or end.distance_to(global_position) > roam_radius:
			continue
		move_location = end
		agent.target_position = end
		_waypoint_index = -1
		_stalled_time = 0.0
		state = State.MOVE_TO
		return true
	return false

func _track_progress(delta: float, distance: float) -> void:
	var index := agent.get_current_navigation_path_index()
	if index != _waypoint_index or distance < _waypoint_distance - 0.10:
		_waypoint_index = index
		_waypoint_distance = distance
		_stalled_time = 0.0
	else:
		_stalled_time += delta
		if _stalled_time >= 2.0:
			_stop_navigation(State.PICK_DESTINATION, 0.25)

func _stop_navigation(next_state: State, delay: float) -> void:
	state = next_state
	_remaining = delay
	agent.velocity = Vector3.ZERO
	_safe_velocity = Vector3.ZERO

func _on_velocity_computed(safe_velocity: Vector3) -> void:
	if state == State.MOVE_TO:
		_safe_velocity = safe_velocity
