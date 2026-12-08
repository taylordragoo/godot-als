@tool
extends EditorScenePostImport

## Restore ALS float curves and sync markers from animation extras on every GLB import.
func _post_import(scene: Node) -> Object:
	var source := FileAccess.open(get_source_file(), FileAccess.READ)
	# The first chunk of a GLB contains the glTF JSON document.
	source.seek(12)
	var json_length := source.get_32()
	source.get_32()
	var document: Dictionary = JSON.parse_string(source.get_buffer(json_length).get_string_from_utf8())
	var player: AnimationPlayer = scene.find_child("AnimationPlayer", true, false)
	var curves := Node.new()
	curves.name = "ALSCurves"
	scene.add_child(curves)
	curves.owner = scene

	# The graph seeks clips explicitly each physics tick. Sample short notify windows
	# alongside the pose so footsteps follow the same clip times and blend weights.
	for side in ["left", "right"]:
		scene.set_meta("footstep_" + side, 0.0)

	for clip: Dictionary in document.animations:
		for key: String in clip.extras.curves:
			curves.set_meta(key, 0.0)

	for clip: Dictionary in document.animations:
		var animation := player.get_animation(clip.name)
		var extras: Dictionary = clip.extras
		var loops: bool = clip.name in ["idle", "jump", "fall", "fall_fast", "flail", "walk", "sprint", "sprint_acceleration"] or clip.name.begins_with("walk_") or clip.name.begins_with("run_")
		loops = loops or (clip.name.begins_with("crouch_") and not clip.extras.sync_markers.is_empty())
		animation.loop_mode = Animation.LOOP_LINEAR if loops else Animation.LOOP_NONE
		animation.set_meta("source_asset", extras.source_asset)
		animation.set_meta("source_additive_type", extras.source_additive_type)
		animation.set_meta("authored_curves", extras.curves.keys())
		for side in ["left", "right"]:
			var track := animation.add_track(Animation.TYPE_VALUE)
			animation.track_set_path(track, NodePath(".:metadata/footstep_" + side))
			animation.track_set_interpolation_type(track, Animation.INTERPOLATION_NEAREST)
			animation.track_set_interpolation_loop_wrap(track, false)
			animation.track_insert_key(track, 0.0, 0.0)
			for event: Array in extras.get("footstep_notifies", []):
				if event[1] != side:
					continue
				var time: float = event[0]
				# Bracket the edges so nearest-key sampling switches at the notify time.
				if time > 0.001:
					animation.track_insert_key(track, time - 0.001, 0.0)
				var strength := 1.0 / maxf(0.01, event[2])
				animation.track_insert_key(track, time, strength)
				var end := minf(time + 0.05, animation.length)
				animation.track_insert_key(track, end - 0.001, strength)
				animation.track_insert_key(track, end, 0.0)
		for marker: Array in extras.sync_markers:
			animation.add_marker(marker[0], marker[1])
		for key in curves.get_meta_list():
			var track := animation.add_track(Animation.TYPE_VALUE)
			animation.track_set_path(track, NodePath("ALSCurves:metadata/" + str(key)))
			animation.track_set_interpolation_loop_wrap(track, false)
			# Explicit neutral values clear a previous clip's action-specific curves.
			for sample: Array in extras.curves.get(key, [[0.0, 0.0]]):
				animation.track_insert_key(track, sample[0], sample[1])
	# Godot adds bone tracks relative to skeleton rest. Use each ALS overlay’s authored reference.
	var skeleton: Skeleton3D = scene.get_node("ALS/Skeleton3D")
	var library := player.get_animation_library(&"")
	var standing := player.get_animation(&"stand_pose")
	library.add_animation(&"crouch_stop_overlay", _additive_clip(skeleton, player.get_animation(&"crouch_stop"), standing))
	library.add_animation(&"quick_step_left_overlay", _additive_clip(skeleton, player.get_animation(&"quick_step_left"), standing))
	library.add_animation(&"roll_step_overlay", _additive_clip(skeleton, player.get_animation(&"roll_recovery_step"), standing))
	for impact in ["light", "heavy"]:
		var landing := player.get_animation("land_" + impact + "_additive")
		var name := "moving_land" if impact == "light" else "moving_land_heavy"
		library.add_animation(name, _additive_clip(skeleton, landing, standing))
	var fall := player.get_animation(&"fall")
	for direction in ["base", "forward", "backward", "left", "right"]:
		var lean := player.get_animation("air_lean_" + direction)
		library.add_animation("fall_lean_" + direction, _additive_clip(skeleton, lean, fall, true))
	var lean_base := player.get_animation(&"lean_base")
	for direction in ["base", "forward", "backward", "left", "right"]:
		var lean := _additive_clip(skeleton, player.get_animation("lean_" + direction), lean_base, true)
		library.add_animation("ground_lean_" + direction, lean)
		if direction in ["left", "right"]:
			library.add_animation("sprint_lean_" + direction, lean)
	# Apply standing turn motion relative to the planted rifle stance.
	for clip in [&"rotate_left", &"rotate_right", &"turn", &"turn_right", &"turn_around_left", &"turn_around_right"]:
		library.add_animation(String(clip) + "_overlay", _additive_clip(skeleton, player.get_animation(clip), standing))
	# Unreal expands both dynamic adjustments against its standing reference pose.
	for side in ["left", "right"]:
		library.add_animation("crouch_adjust_overlay_" + side, _additive_clip(skeleton, player.get_animation("crouch_adjust_" + side), standing))
		var adjustment := player.get_animation("adjust_" + side)
		library.add_animation("adjust_overlay_" + side, _additive_clip(skeleton, adjustment, standing))
		var stop := player.get_animation(&"stop" if side == "left" else &"stop_right")
		library.add_animation("stop_overlay_" + side, _additive_clip(skeleton, stop, standing))
		var foot := "foot_l" if side == "left" else "foot_r"
		skeleton.set_meta("standing_" + foot, _standing_transform(skeleton, standing, skeleton.find_bone(foot)))
	return scene

func _standing_transform(skeleton: Skeleton3D, pose: Animation, bone: int) -> Transform3D:
	var result := Transform3D.IDENTITY
	while bone >= 0:
		var path := NodePath("ALS/Skeleton3D:" + String(skeleton.get_bone_name(bone)))
		var local := skeleton.get_bone_rest(bone)
		var rotation := pose.find_track(path, Animation.TYPE_ROTATION_3D)
		var position := pose.find_track(path, Animation.TYPE_POSITION_3D)
		if rotation >= 0:
			local.basis = Basis(pose.rotation_track_interpolate(rotation, 0))
		if position >= 0:
			local.origin = pose.position_track_interpolate(position, 0)
		result = local * result
		bone = skeleton.get_bone_parent(bone)
	return result

func _additive_clip(skeleton: Skeleton3D, source: Animation, base: Animation, pose_only := false) -> Animation:
	var result := Animation.new()
	if not pose_only:
		result.length = source.length
	for i in skeleton.get_bone_count():
		var path := NodePath("ALS/Skeleton3D:" + String(skeleton.get_bone_name(i)))
		var rest := skeleton.get_bone_rest(i)
		for type in [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D]:
			var reference := base.find_track(path, type)
			var sample := source.find_track(path, type)
			if reference == -1 and sample == -1:
				continue
			var count := source.track_get_key_count(sample) if sample >= 0 and not pose_only else 1
			var track := result.add_track(type)
			result.track_set_path(track, path)
			if type == Animation.TYPE_POSITION_3D:
				var from := base.position_track_interpolate(reference, 0) if reference >= 0 else rest.origin
				for key in count:
					var time := source.track_get_key_time(sample, key) if sample >= 0 and not pose_only else 0.0
					var to := source.position_track_interpolate(sample, time) if sample >= 0 else rest.origin
					result.track_insert_key(track, time, rest.origin + to - from)
			else:
				var rest_q := rest.basis.get_rotation_quaternion()
				var from := base.rotation_track_interpolate(reference, 0) if reference >= 0 else rest_q
				for key in count:
					var time := source.track_get_key_time(sample, key) if sample >= 0 and not pose_only else 0.0
					var to := source.rotation_track_interpolate(sample, time) if sample >= 0 else rest_q
					result.track_insert_key(track, time, (rest_q * from.inverse() * to).normalized())
	# Preserve the overlays' authored curves, including foot locks and SprintBlock.
	if not pose_only:
		for track in source.get_track_count():
			if source.track_get_type(track) == Animation.TYPE_VALUE:
				source.copy_track(track, result)
	return result
