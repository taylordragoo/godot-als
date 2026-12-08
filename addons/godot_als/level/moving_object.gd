extends AnimatableBody3D

const MOVEMENT_CURVE := preload("moving_object_curve.tres")

## End of the straight playground spline, relative to its starting position.
@export var travel_offset := Vector3.ZERO
## Seconds from one end of the spline to the other.
@export_range(0.01, 60.0, 0.01, "or_greater", "suffix:s") var leg_duration := 1.25

var _start: Vector3
var _time := 0.0

func _ready() -> void:
	_start = position

func _physics_process(delta: float) -> void:
	_time = fmod(_time + delta, 2.0 * leg_duration)
	var phase := pingpong(_time / leg_duration, 1.0)
	position = _start + travel_offset * MOVEMENT_CURVE.sample(phase)
