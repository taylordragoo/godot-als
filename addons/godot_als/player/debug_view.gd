extends MeshInstance3D

# The numbers match the ALS ShowDebug shortcuts.
enum View { MASTER, CURVES, STATE, SHAPES, TRACES, MANTLE, CAMERA_VALUES, CAMERA_SHAPES, CAMERA_TRACES }
const VIOLET := Color(0.88, 0, 1)
const CYAN := Color(0, 0.88, 1)
const FORWARD_SWEEP := Color(0, 0.54, 1)
const DOWNWARD_SWEEP := Color(0.54, 0, 1)

class Probe:
	var group: View
	var origin: Transform3D
	var motion: Vector3
	var shape: Shape3D
	var fraction: float
	var contact: Vector3
	var color: Color
	var hit_color: Color
	var tick: int
	var remaining := 0.0
	var axes := Basis.IDENTITY
	var footstep := false

var modes := 0
var input_yaw := 0.0
var velocity_yaw := 0.0
var has_input := false
var desired_gait := "Running"
var max_speed := 3.75
var camera_curves := {}
var history: Array[Probe] = []
var foot_active := [false, false]
var actor_box := BoxShape3D.new()
var bone_bounds: Array[AABB] = []
var sweep_capsule := CapsuleShape3D.new()
class CameraSample:
	var trace_start: Vector3
	var target: Vector3
	var lag: Vector3
	var pivot: Vector3
	var blocked: bool
	var sweep_end: Vector3

var previous_camera: CameraSample
var current_camera: CameraSample
var sweep_shape: SphereShape3D
var display_tick := -1
var clip_depth := 0.0
var camera_fraction := 1.0
var probes: Dictionary[StringName, Probe] = {}
var lines := ImmediateMesh.new()
var drawing := false
var camera_pose := Transform3D.IDENTITY
var pixel_scale := 0.0
@onready var player: ALSPlayer = get_parent()

func _ready() -> void:
	# GetActorBounds includes the capsule and the character mesh physics asset.
	for bone in player.ragdoll.bodies:
		var bounds := AABB()
		for child in bone.get_children():
			if child is CollisionShape3D:
				var part: AABB = child.transform * child.shape.get_debug_mesh().get_aabb()
				bounds = bounds.merge(part) if bounds.has_volume() else part
		bone_bounds.append(bounds)
	input_yaw = player.locomotion.heading
	velocity_yaw = input_yaw
	top_level = true
	global_transform = Transform3D.IDENTITY
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	process_physics_priority = 10
	mesh = lines
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.no_depth_test = false
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.render_priority = 10
	material_override = material

func toggle(index: int) -> void:
	if index == View.MASTER:
		visible = not visible
	else:
		var bit := 1 << index
		modes = (modes ^ bit) if visible else (modes | bit)
		visible = true
	set_physics_process(visible)
	set_process(visible)
	reset_camera_samples()
	probes.clear()
	for i in range(history.size() - 1, -1, -1):
		if not enabled(history[i].group):
			history.remove_at(i)
	lines.clear_surfaces()

func enabled(index: View) -> bool:
	return visible and (modes & (1 << index)) != 0

func track_motion(direction: Vector3, top_speed: float, gait_name: String) -> void:
	has_input = not direction.is_zero_approx()
	if has_input:
		input_yaw = atan2(direction.x, direction.z)
	max_speed = top_speed
	desired_gait = gait_name

func begin_mantle_probe() -> void:
	for key in [&"ledge", &"wall", &"target_room", &"start_room"]:
		probes.erase(key)

func keep_mantle_sweeps(success: bool, grounded: bool) -> void:
	# CS_Als_Default retains failed grounded attempts. Airborne failures last one frame.
	for key: StringName in probes.keys():
		var probe := probes[key]
		if probe.group == View.MANTLE and (success or grounded):
			var seconds := 5.0 if key == &"wall" else (7.5 if key == &"ledge" else 10.0)
			probe.remaining = seconds
			if probe.shape:
				probe.shape = probe.shape.duplicate()
			history.append(probe)
			probes.erase(key)

func record(key: StringName, group: View, start: Transform3D, motion: Vector3, fraction: float,
		color: Color, shape: Shape3D = null, contact := Vector3.INF, hit_color := VIOLET) -> void:
	var probe := Probe.new()
	probe.group = group
	probe.origin = start
	probe.motion = motion
	probe.fraction = fraction
	probe.shape = shape
	probe.contact = contact
	probe.color = color
	probe.hit_color = hit_color
	probe.tick = Engine.get_physics_frames()
	probes[key] = probe

func reset_camera_samples() -> void:
	previous_camera = null
	current_camera = null

func record_camera(target: Vector3, lag: Vector3, pivot: Vector3, trace_start: Vector3, sweep_end: Vector3,
		blocked: bool, shape: SphereShape3D) -> void:
	var sample := CameraSample.new()
	sample.target = target
	sample.lag = lag
	sample.pivot = pivot
	sample.trace_start = trace_start
	sample.blocked = blocked
	sample.sweep_end = sweep_end
	previous_camera = current_camera if current_camera else sample
	current_camera = sample
	sweep_shape = shape

func record_camera_adjustment(start: Vector3, adjustment: Vector3) -> void:
	# Holding the camera against a wall can produce the same line every tick.
	if not history.is_empty():
		var last := history.back() as Probe
		if last.group == View.CAMERA_TRACES and last.origin.origin.is_equal_approx(start) and last.motion.is_equal_approx(adjustment):
			last.remaining = 5.0
			return
	var probe := Probe.new()
	probe.group = View.CAMERA_TRACES
	probe.origin = Transform3D(Basis.IDENTITY, start)
	probe.motion = adjustment
	probe.color = CYAN
	probe.contact = Vector3.INF
	probe.remaining = 5.0
	history.append(probe)

func _physics_process(delta: float) -> void:
	# Only show transient probes issued during the latest completed character update.
	display_tick = Engine.get_physics_frames()
	for i in range(history.size() - 1, -1, -1):
		history[i].remaining -= delta
		if history[i].remaining <= 0.0:
			history.remove_at(i)
	if Vector2(player.velocity.x, player.velocity.z).length() >= 0.01:
		velocity_yaw = atan2(player.velocity.x, player.velocity.z)
	if enabled(View.TRACES):
		for i in 2:
			var side := "left" if i == 0 else "right"
			var active := float(player.locomotion.model.get_meta("footstep_" + side, 0.0)) >= 0.999
			var skip := player.traversal.action == ALSTraversal.Action.ROLL and not player.is_on_floor()
			if active and not foot_active[i] and not skip and player.ragdoll.state != ALSRagdoll.State.SIMULATING:
				_trace_footstep(i)
			foot_active[i] = active

func _trace_footstep(i: int) -> void:
	var feet := player.feet
	var foot := feet.skeleton.global_transform * feet.skeleton.get_bone_global_pose(feet.legs[i].foot)
	var ray := PhysicsRayQueryParameters3D.create(foot.origin, foot.origin - foot.basis.x * (0.5 if i == 0 else -0.5),
			player.collision_mask & ~ALSCharacter.MOVEMENT_SURFACES, [player.get_rid()])
	var space := player.get_world_3d().direct_space_state
	var hit := space.intersect_ray(ray)
	if hit.is_empty():
		ray.to = ray.from + Vector3.DOWN * 0.5
		hit = space.intersect_ray(ray)
	var probe := Probe.new()
	probe.group = View.TRACES
	probe.origin = Transform3D(Basis.IDENTITY, ray.from)
	probe.motion = ray.to - ray.from
	probe.color = Color(0.6, 0, 0)
	probe.contact = hit.position if hit else Vector3.INF
	probe.footstep = true
	probe.hit_color = Color.RED
	if hit:
		var up: Vector3 = hit.normal
		var side := foot.basis.y.slide(up).normalized()
		if side.length_squared() > 0.5:
			probe.axes = Basis(side.cross(up), up, -side)
	probe.remaining = 10.0
	history.append(probe)

func _process(_delta: float) -> void:
	lines.clear_surfaces()
	drawing = false
	var camera := get_viewport().get_camera_3d()
	if not camera:
		return
	var interpolate := camera.is_physics_interpolated_and_enabled()
	camera_pose = camera.get_global_transform_interpolated() if interpolate else camera.global_transform
	clip_depth = camera.near
	# UAlsDebugUtility draws impact points at a constant screen size.
	var viewport_size := get_viewport().get_visible_rect().size
	var dimension := viewport_size.y if camera.keep_aspect == Camera3D.KEEP_HEIGHT else viewport_size.x
	pixel_scale = 2.0 * tan(deg_to_rad(camera.fov * 0.5)) / maxf(dimension, 1)
	var actor := player.get_global_transform_interpolated() if interpolate else player.global_transform
	var capsule_pose := actor * player._collider.transform
	var capsule := player._capsule
	var bounds := AABB(capsule_pose.origin - Vector3(capsule.radius, capsule.height * 0.5, capsule.radius),
			Vector3(2 * capsule.radius, capsule.height, 2 * capsule.radius))
	var rag := player.ragdoll
	var simulating := rag.state == ALSRagdoll.State.SIMULATING
	var model := rag.skeleton.get_global_transform_interpolated() if interpolate else rag.skeleton.global_transform
	for i in rag.bodies.size():
		var bone := rag.bodies[i]
		var frame := bone.global_transform if simulating else model * rag.skeleton.get_bone_global_pose(bone.get_bone_id()) * bone.body_offset
		var part := frame * bone_bounds[i]
		bounds = part if simulating and i == 0 else bounds.merge(part)
	actor_box.size = bounds.size * 1.1
	_outline(Transform3D(Basis.IDENTITY, bounds.get_center()), actor_box, Color.GREEN, 0.02)
	if enabled(View.SHAPES):
		var feet := actor.origin
		_outline(capsule_pose, capsule, Color.GREEN)
		var speed := Vector2(player.velocity.x, player.velocity.z).length()
		_arrow(feet + Vector3.UP * 0.03, Basis(Vector3.UP, input_yaw).z * 0.5, input_color(), 0.03)
		_arrow(feet, Basis(Vector3.UP, velocity_yaw).z * lerpf(0.5, 0.75, clampf(speed / maxf(0.01, max_speed), 0, 1)), velocity_color(), 0.03)
		_arrow(feet + Vector3.UP * 0.06, Basis(Vector3.UP, player.locomotion._smooth_yaw_target).z * 0.5, CYAN, 0.03)
		var eye := player.view_location() + feet - player.global_position
		var aim := Basis(Vector3.UP, player.view_heading) * Basis(Vector3.RIGHT, -player.view_pitch)
		var last := eye + aim.z * cos(PI / 12) + aim.x * sin(PI / 12)
		for i in range(1, 9):
			var angle := TAU * i / 8
			var point := eye + aim.z * cos(PI / 12) + (aim.x * cos(angle) + aim.y * sin(angle)) * sin(PI / 12)
			_line(last, point, Color.RED)
			_line(eye, point, Color.RED)
			last = point
	if current_camera:
		_draw_camera(Engine.get_physics_interpolation_fraction() if interpolate else 1.0)
	for probe: Probe in probes.values():
		if display_tick == probe.tick and enabled(probe.group):
			_draw_probe(probe)
	for probe in history:
		_draw_probe(probe)
	if drawing:
		lines.surface_end()

func input_color() -> Color:
	return Color.ORANGE if has_input else Color(0.7, 0.44, 0)

func velocity_color() -> Color:
	return VIOLET if Vector2(player.velocity.x, player.velocity.z).length() >= 0.01 else VIOLET.darkened(0.35)

func _draw_probe(probe: Probe) -> void:
	var start := probe.origin.origin
	var end := probe.origin.translated(probe.motion)
	if probe.group == View.MANTLE and probe.shape is SphereShape3D:
		_draw_sphere_sweep(start, end.origin, probe.shape.radius, probe.color)
	elif probe.group == View.MANTLE and probe.shape is CapsuleShape3D and not probe.motion.is_zero_approx():
		_draw_forward_sweep(start, probe.motion, probe.shape, probe.color)
	elif probe.shape:
		_outline(probe.origin, probe.shape, probe.color)
		if not probe.motion.is_zero_approx():
			_outline(end, probe.shape, probe.color)
			_arrow(start, probe.motion, probe.color)
	else:
		_line(start, end.origin, probe.color)
	if probe.contact.is_finite():
		if probe.shape:
			_outline(probe.origin.translated(probe.motion * probe.fraction), probe.shape, probe.hit_color)
		_mark(probe.contact, probe.hit_color)
		if probe.footstep:
			_line(probe.contact, probe.contact + probe.axes.x * 0.25, Color.RED)
			_line(probe.contact, probe.contact - probe.axes.z * 0.25, Color.GREEN)
			_line(probe.contact, probe.contact + probe.axes.y * 0.25, Color.BLUE)

func _draw_camera(alpha: float) -> void:
	if enabled(View.CAMERA_SHAPES):
		var target := previous_camera.target.lerp(current_camera.target, alpha)
		var lag := previous_camera.lag.lerp(current_camera.lag, alpha)
		var pivot := previous_camera.pivot.lerp(current_camera.pivot, alpha)
		for pair in [[target, Color.GREEN], [lag, Color.ORANGE], [pivot, CYAN]]:
			var pose := Transform3D(Basis(Vector3.UP, player.rig.yaw), pair[0])
			_ring(pose, Vector3.RIGHT, Vector3.UP, 0.16, pair[1])
			_ring(pose, Vector3.RIGHT, Vector3.BACK, 0.16, pair[1])
			_ring(pose, Vector3.UP, Vector3.BACK, 0.16, pair[1])
		_line(target, lag, Color.ORANGE)
		_line(lag, pivot, CYAN)
	if enabled(View.CAMERA_TRACES):
		var start := previous_camera.trace_start.lerp(current_camera.trace_start, alpha)
		var end := previous_camera.sweep_end.lerp(current_camera.sweep_end, alpha)
		_draw_sphere_sweep(start, end, sweep_shape.radius, Color.RED if current_camera.blocked else Color.GREEN)

func _draw_sphere_sweep(start: Vector3, end: Vector3, radius: float, color: Color) -> void:
	var motion := end - start
	sweep_capsule.radius = radius
	sweep_capsule.height = motion.length() + 2.0 * radius
	var axis := Basis.IDENTITY
	if not motion.is_zero_approx():
		var along := motion.normalized()
		var right := along.cross(Vector3.UP if absf(along.y) < 0.999 else Vector3.BACK).normalized()
		axis = Basis(right, along, right.cross(along))
	_outline(Transform3D(axis, (start + end) * 0.5), sweep_capsule, color)
	_arrow(start, motion, color)

func _draw_forward_sweep(start: Vector3, motion: Vector3, shape: CapsuleShape3D, color: Color) -> void:
	var forward := motion.normalized()
	var right := forward.cross(Vector3.UP)
	var radius := shape.radius
	var half_segment := maxf(0.01, shape.height * 0.5 - radius)
	for direction: Vector3 in [-forward, forward]:
		var center := start if direction == -forward else start + motion
		for up: Vector3 in [Vector3.UP, Vector3.DOWN]:
			var cap := Transform3D(Basis.IDENTITY, center + up * half_segment)
			_ring(cap, right, direction, radius, color, PI)
			_ring(cap, right, up, radius, color, PI)
			_ring(cap, direction, up, radius, color, PI * 0.5)
			if direction == -forward:
				for side: Vector3 in [right, -right, up]:
					var tip := cap.origin + side * radius
					_line(tip, tip + motion, color)
		for side: Vector3 in [direction, right, -right]:
			var edge := center + side * radius
			_line(edge + Vector3.UP * half_segment, edge + Vector3.DOWN * half_segment, color)
	_arrow(start, motion, color)

func _line(a: Vector3, b: Vector3, color: Color, thickness := 0.01) -> void:
	# Clip before expanding to a screen-width ribbon, including when the boom crosses the eye.
	var da := (camera_pose.origin - a).dot(camera_pose.basis.z)
	var db := (camera_pose.origin - b).dot(camera_pose.basis.z)
	if maxf(da, db) <= clip_depth:
		return
	if da < clip_depth:
		a = a.lerp(b, (clip_depth - da) / (db - da))
	elif db < clip_depth:
		b = b.lerp(a, (clip_depth - db) / (da - db))
	var toward_camera := camera_pose.origin - (a + b) * 0.5
	var side := (b - a).cross(toward_camera)
	if side.length_squared() < 1e-12:
		return
	side = side.normalized() * (thickness * 0.5)
	_quad(a - side, a + side, b + side, b - side, color)

func _quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> void:
	if not drawing:
		lines.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
		drawing = true
	lines.surface_set_color(color)
	lines.surface_add_vertex(a)
	lines.surface_add_vertex(b)
	lines.surface_add_vertex(c)
	lines.surface_add_vertex(a)
	lines.surface_add_vertex(c)
	lines.surface_add_vertex(d)

func _mark(p: Vector3, color: Color) -> void:
	var depth := (camera_pose.origin - p).dot(camera_pose.basis.z)
	if depth <= clip_depth:
		return
	var half_size := 16.0 * pixel_scale * depth
	var right := camera_pose.basis.x * half_size
	var up := camera_pose.basis.y * half_size
	_quad(p - right - up, p + right - up, p + right + up, p - right + up, color)

func _arrow(start: Vector3, vector: Vector3, color: Color, thickness := 0.01) -> void:
	if vector.length_squared() < 0.0001:
		return
	var tip := start + vector
	var direction := vector.normalized()
	var side := direction.cross(Vector3.UP)
	if side.length_squared() < 0.001:
		side = Vector3.RIGHT
	var head := sqrt(50.0) * 0.01 # DrawDirectionalArrow takes the square root of its size in cm.
	_line(start, tip, color, thickness)
	for sign_value in [-1.0, 1.0]:
		_line(tip, tip + (side.normalized() * sign_value - direction) * head, color, thickness)

func _ring(pose: Transform3D, x: Vector3, y: Vector3, radius: float, color: Color, arc := TAU) -> void:
	var previous := pose * (x * radius)
	for i in range(1, 25):
		var angle := arc * i / 24.0
		var next := pose * ((x * cos(angle) + y * sin(angle)) * radius)
		_line(previous, next, color)
		previous = next

func _outline(pose: Transform3D, shape: Shape3D, color: Color, thickness := 0.01) -> void:
	if shape is BoxShape3D:
		for i in 8:
			var corner: Vector3 = Vector3(1 if i & 1 else -1, 1 if i & 2 else -1, 1 if i & 4 else -1) * shape.size * 0.5
			for axis in 3:
				if i & (1 << axis):
					continue
				var other := corner
				other[axis] = -other[axis]
				_line(pose * corner, pose * other, color, thickness)
		return
	var radius: float = shape.radius
	var half_segment := 0.0
	if shape is CapsuleShape3D:
		half_segment = shape.height * 0.5 - radius
	for sign_value in [-1.0, 1.0]:
		var cap := pose.translated_local(Vector3.UP * half_segment * sign_value)
		_ring(cap, Vector3.RIGHT, Vector3.BACK, radius, color)
		for axis: Vector3 in [Vector3.RIGHT, Vector3.BACK]:
			_ring(cap, axis, Vector3.UP * sign_value, radius, color, PI)
			for side in [-1.0, 1.0]:
				if sign_value > 0 and half_segment > 0:
					var p: Vector3 = axis * side * radius
					_line(pose * (p + Vector3.UP * half_segment), pose * (p + Vector3.DOWN * half_segment), color)
