extends AnimatableBody3D

## UE's positive yaw around Z maps to negative rotation around Godot's Y.
@export var yaw_degrees_per_second := -100.0

var _initial_basis: Basis
var _angle := 0.0

func _ready() -> void:
	_initial_basis = basis

func _physics_process(delta: float) -> void:
	_angle = fmod(_angle + deg_to_rad(yaw_degrees_per_second) * delta, TAU)
	basis = _initial_basis * Basis(Vector3.UP, _angle)
