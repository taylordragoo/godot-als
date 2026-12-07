extends RefCounted

## Draw the character and its held props on the same clock as the capsule and camera.
## Gameplay continues to read the finished physics pose for IK and collision.

var _body: Node3D
var _rig: Skeleton3D
var _skin: SkinReference
var _bones := PackedInt32Array()
var _bind_poses: Array[Transform3D] = []
var _previous: Array[Transform3D] = []
var _mounts: Array[BoneAttachment3D] = []
var _mount_modes: Array[Node.PhysicsInterpolationMode] = []

func _init(body: Node3D, rig: Skeleton3D, mesh: MeshInstance3D, mounts: Array[Node]) -> void:
	_body = body
	_rig = rig
	_skin = mesh.get_skin_reference()
	var skin := _skin.get_skin()
	for i in skin.get_bind_count():
		var name := skin.get_bind_name(i)
		_bones.append(rig.find_bone(name) if name != &"" else skin.get_bind_bone(i))
		_bind_poses.append(skin.get_bind_pose(i))
	_previous.resize(_bones.size())
	_mounts.assign(mounts)
	_rig.tree_exiting.connect(stop)

func capture() -> void:
	if not _rig.is_physics_interpolated_and_enabled():
		stop()
		return
	# The external hand sockets are children of the capsule. Capture the bones
	# in that same space, including the model's turn and the wrist's counter-rotation.
	var rig_in_body := _body.global_transform.affine_inverse() * _rig.global_transform
	for i in _bones.size():
		_previous[i] = rig_in_body * _rig.get_bone_global_pose(_bones[i])
	if not RenderingServer.frame_pre_draw.is_connected(_draw):
		# BoneAttachment3D otherwise shows the newest physics pose immediately.
		for mount in _mounts:
			_mount_modes.append(mount.physics_interpolation_mode)
			mount.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_ON
		RenderingServer.frame_pre_draw.connect(_draw)

func _draw() -> void:
	if not _rig.can_process():
		return
	var fraction := Engine.get_physics_interpolation_fraction()
	var palette := _skin.get_skeleton()
	var rig_in_body := _body.global_transform.affine_inverse() * _rig.global_transform
	var body_in_drawn_rig := _rig.get_global_transform_interpolated().affine_inverse() * _body.get_global_transform_interpolated()
	for i in _bones.size():
		var pose := _previous[i].interpolate_with(rig_in_body * _rig.get_bone_global_pose(_bones[i]), fraction)
		RenderingServer.skeleton_bone_set_transform(palette, i, body_in_drawn_rig * pose * _bind_poses[i])

func stop() -> void:
	if RenderingServer.frame_pre_draw.is_connected(_draw):
		RenderingServer.frame_pre_draw.disconnect(_draw)
		for i in _mounts.size():
			if is_instance_valid(_mounts[i]):
				_mounts[i].physics_interpolation_mode = _mount_modes[i]
		_mount_modes.clear()
