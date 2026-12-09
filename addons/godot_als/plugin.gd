@tool
extends EditorPlugin

## Sets up the ALS movement collision layer when the addon is enabled.


func _enter_tree() -> void:
	if ALSInput.ensure():
		ProjectSettings.save()
	ALSInput.warn_if_not_jolt()