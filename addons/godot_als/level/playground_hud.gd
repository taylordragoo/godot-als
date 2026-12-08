extends Control

# W_Als_Hud at the playground's 1280 x 720 reference resolution.
const WIDTH := 226.0
const EDGE := 17.0
const HEIGHT := 13.0
const STEP := 15.6
const BACKGROUND := Color(0, 0, 0, 0.54)
const MUTED := Color(0.73, 0.73, 0.73)
const DEBUG_ROWS := ["Curves", "State", "Shapes", "Traces", "Mantling", "Camera Curves", "Camera Shapes", "Camera Traces"]
const INPUT_ROWS := [
	["Movement", "WASD", "Left Stick"],
	["Camera", "Mouse", "Right Stick"],
	["Sprint", "Hold Shift", "Hold B"],
	["Roll", "—", "Tap B"],
	["Walk", "Hold Ctrl", "RB"],
	["Crouch", "C", "LSB"],
	["Jump / Mantle", "Space", "A"],
	["Aim", "RMB", "LT"],
	["Ragdoll", "X", "X"],
	["Rotation Mode", "1", "D-pad Left"],
	["Switch Shoulder", "Q", "RSB"],
	["Overlay Menu", "Hold Tab", "Hold Y"],
	["Cycle Overlay", "Wheel / ↑ ↓", "D-pad U / D"],
	["Respawn", "R", "Start"],
]

@onready var player: ALSPlayer = $"../.."
var expanded := true
var slow_motion := false
var previous_time_scale := 1.0
var bold := FontVariation.new()
var italic := FontVariation.new()
var y := 0.0
var column := 5.0
var content_height := 720.0

func _ready() -> void:
	bold.base_font = get_theme_default_font()
	bold.variation_embolden = 0.6
	italic.base_font = bold
	italic.variation_transform = Transform2D(Vector2.RIGHT, Vector2(-0.18, 1), Vector2.ZERO)
	player.debug_display_changed.connect(_update_display)
	_update_display()
	resized.connect(queue_redraw)

func _update_display() -> void:
	var debug := player.debug_view
	visible = player.show_playground_hud or (debug != null and debug.visible)
	set_physics_process(debug != null and debug.visible)
	queue_redraw()

func _physics_process(_delta: float) -> void:
	queue_redraw()

func _unhandled_input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	if event.is_action_pressed(&"toggle_slomo"):
		slow_motion = not slow_motion
		if slow_motion:
			previous_time_scale = Engine.time_scale
			Engine.time_scale = previous_time_scale * 0.25
		else:
			Engine.time_scale = previous_time_scale
	elif event is InputEventKey and event.pressed and not event.echo and (
			event.physical_keycode if event.physical_keycode else event.keycode) == KEY_F1:
		expanded = not expanded
	else:
		return
	_update_display()
	get_viewport().set_input_as_handled()

func _exit_tree() -> void:
	if slow_motion:
		Engine.time_scale = previous_time_scale

func _draw() -> void:
	var factor := minf(size.x / 1280.0, size.y / 720.0)
	if factor <= 0:
		return
	var debug := player.debug_view
	if debug and debug.visible:
		draw_set_transform(Vector2.ZERO, 0, Vector2.ONE * factor)
		content_height = size.y / factor
		_draw_readings(debug)
	draw_set_transform(Vector2(size.x - (WIDTH + EDGE) * factor, EDGE * factor), 0, Vector2.ONE * factor)
	y = 0.0
	draw_rect(Rect2(0, y, WIDTH, HEIGHT), BACKGROUND)
	var font := get_theme_default_font()
	var title := "Advanced Locomotion System "
	var suffix := "Refactored"
	var title_width := font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
	var suffix_width := font.get_string_size(suffix, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
	var x := roundf((WIDTH - title_width - suffix_width) * 0.5)
	draw_string(font, Vector2(x, 10.5), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
	draw_string(font, Vector2(x + title_width, 10.5), suffix, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color.GOLD)
	y += STEP
	_controls("", "PC", "Xbox")
	_controls("Toggle UI", "F1", "—", Color.GREEN if expanded else MUTED)
	if not expanded:
		return
	_heading("Debug")
	_controls("Toggle Slomo", "Z", "View", Color.GREEN if slow_motion else MUTED)
	for i in DEBUG_ROWS.size():
		_debug_row("Toggle " + DEBUG_ROWS[i], i + 1, debug != null and debug.enabled(i + 1))
	var showing_views := debug != null and debug.visible
	_debug_row("Hide Debug Views" if showing_views else "Show Debug Views", 0, showing_views)
	_heading("Input")
	for row: Array in INPUT_ROWS:
		_controls(row[0], row[1], row[2])
	if not player.traversal.roll_on_hard_landing:
		_controls("Brace for landing", "F", "LB")

# ShowDebug is the engine's readout for the current target. F1 only collapses
# the playground's control bindings. Each enabled category can draw concurrently.
func _draw_readings(debug: ALSCharacter.DebugView) -> void:
	column = 5.0
	y = 22.0
	_text(column, "Showing Debug for " + str(player.name), Color.RED, 12)
	y += 21
	_text(column, "Debug mode is enabled! Press (Shift + 0) to disable.", Color.GREEN, 12)
	y += 19
	var pose := player.locomotion
	if debug.enabled(debug.View.CAMERA_VALUES):
		_curve_list("Camera Curves", debug.camera_curves, true)
	if debug.enabled(debug.View.CAMERA_SHAPES) and debug.current_camera:
		_section("Camera Shapes", 5)
		_reading("Pivot Target Location", _vector(debug.current_camera.target), Color.GREEN)
		_reading("Pivot Lag Location", _vector(debug.current_camera.lag), Color.ORANGE)
		_reading("Pivot Location", _vector(debug.current_camera.pivot), debug.CYAN)
		_reading("Camera Field of View", "%.2f°" % player.rig.camera.fov)
		_reading("Right Shoulder", str(player.rig.shoulder > 0).capitalize())
	if debug.enabled(debug.View.CAMERA_TRACES):
		_section("Camera Traces", 2)
		_reading("Camera Trace (No Hit)", "", Color.GREEN)
		_reading("Camera Trace (Blocking Hit)", "", Color.RED)
	if debug.enabled(debug.View.CURVES):
		var values := {}
		for key in pose.curves.get_meta_list():
			if typeof(pose.curves.get_meta(key)) in [TYPE_FLOAT, TYPE_INT]:
				values[key] = pose.curves.get_meta(key)
		_curve_list("Curves", values)
	if debug.enabled(debug.View.STATE):
		_section("State", 11)
		_reading("View Mode", "Third Person")
		_reading("Locomotion Mode", "Grounded" if player.is_on_floor() else "In Air")
		_reading("Desired Aiming", str(player.controlled and Input.is_action_pressed(&"aim")).capitalize())
		_reading("Desired Rotation Mode", ALSCharacter.RotationMode.keys()[player.desired_rotation_mode].capitalize())
		_reading("Rotation Mode", ALSCharacter.RotationMode.keys()[player.rotation_mode].capitalize())
		var stance := "Crouching" if pose.crouched else "Standing"
		_reading("Desired Stance", stance)
		_reading("Stance", stance)
		_reading("Desired Gait", debug.desired_gait)
		var speed := player.ground_velocity.length()
		_reading("Gait", "Sprinting" if speed > player.run_speed + 0.1 else ("Running" if speed > player.walk_speed + 0.1 else "Walking"))
		_reading("Overlay Mode", ALSCharacter.Overlay.keys()[player.current_overlay()].capitalize())
		var action := ""
		if player.ragdoll.state != ALSRagdoll.State.INACTIVE:
			action = "Ragdolling" if player.ragdoll.state == ALSRagdoll.State.SIMULATING else "Getting Up"
		elif player.traversal.action != ALSTraversal.Action.NONE:
			action = "Rolling" if player.traversal.action == ALSTraversal.Action.ROLL else "Mantling"
		_reading("Locomotion Action", action)
	if debug.enabled(debug.View.SHAPES):
		_section("Shapes", 6)
		_reading("Rotation", "P %.2f°  Y %.2f°" % [rad_to_deg(player.view_pitch), rad_to_deg(player.view_heading)], Color.RED)
		_reading("Input Yaw Angle", "%.2f°" % rad_to_deg(debug.input_yaw), debug.input_color())
		_reading("Speed", "%.2f m/s" % Vector2(player.velocity.x, player.velocity.z).length(), debug.velocity_color())
		_reading("Velocity Direction", _vector(player.velocity.normalized()), debug.velocity_color())
		_reading("Velocity Yaw Angle", "%.2f°" % rad_to_deg(debug.velocity_yaw), debug.velocity_color())
		_reading("Smooth Target Yaw Angle", "%.2f°" % rad_to_deg(pose._smooth_yaw_target), debug.CYAN)
	if debug.enabled(debug.View.TRACES):
		_section("Traces", 2)
		_reading("Ground Prediction", "", debug.VIOLET)
		_reading("Footstep Effects", "", Color.RED)
	if debug.enabled(debug.View.MANTLE):
		_section("Mantling", 4)
		_reading("Forward Trace", "", debug.CYAN)
		_reading("Downward Trace", "", debug.VIOLET)
		_reading("Failed Target Location Overlap", "", Color.RED)
		_reading("Failed Start Location Overlap", "", Color.ORANGE)

func _curve_list(title: String, values: Dictionary, signed_weight := false) -> void:
	_section(title, values.size())
	var names := values.keys()
	names.sort()
	for key in names:
		var value := float(values[key])
		var color := Color.GRAY.lerp(Color.WHITE, clampf(absf(value) if signed_weight else value, 0.0, 1.0))
		_reading(str(key).to_snake_case().capitalize(), "%.2f" % value, color)

func _vector(value: Vector3) -> String:
	return "(%.2f, %.2f, %.2f)" % [value.x, value.y, value.z]

func _section(title: String, rows: int) -> void:
	if y + 25.0 + rows * 12.0 > content_height:
		column += 280.0
		y = 62.0
	y += 7.0
	_text(column, "Als." + title.replace(" ", ""), Color.GREEN, 12)
	y += 16.0

func _text(x: float, value: String, color: Color, font_size: int) -> void:
	var font := get_theme_default_font()
	draw_string(font, Vector2(x + 1, y + 1), value, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color.BLACK)
	draw_string(font, Vector2(x, y), value, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)

func _reading(title: String, value: String, color := Color.WHITE) -> void:
	_text(column, title, color, 10)
	if not value.is_empty():
		_text(column + 145.0, value, color, 10)
	y += 12.0

func _heading(title: String) -> void:
	y += 3
	_cell(0, WIDTH, title, true, Color.WHITE, bold)
	y += STEP

func _debug_row(title: String, shortcut: int, active: bool) -> void:
	_cell(0, 140, title)
	_cell(142, 84, "Shift + %d" % shortcut, true, Color.GREEN if active else MUTED, italic)
	y += STEP

func _controls(title: String, keyboard: String, gamepad: String, tint := Color.WHITE) -> void:
	_cell(0, 92, title)
	_cell(95, 64, keyboard, true, tint)
	_cell(162, 64, gamepad, true)
	y += STEP

func _cell(x: float, width: float, content: String, centered := false, color := Color.WHITE, font: Font = null) -> void:
	draw_rect(Rect2(x, y, width, HEIGHT), BACKGROUND)
	if not content.is_empty():
		var face := font if font else get_theme_default_font()
		var align := HORIZONTAL_ALIGNMENT_CENTER if centered else HORIZONTAL_ALIGNMENT_LEFT
		draw_string(face, Vector2(x + 2, y + 10.5), content, align, width - 4, 10, color)
