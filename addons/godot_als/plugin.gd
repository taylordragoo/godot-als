@tool
extends EditorPlugin

## Registers the ALS input actions and project settings when the addon is
## enabled, then saves the project so exported builds keep them.


func _enter_tree() -> void:
	if ALSInput.ensure():
		ProjectSettings.save()
	ALSInput.warn_if_not_jolt()