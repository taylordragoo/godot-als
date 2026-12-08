extends RefCounted

## Movement Details States in AB_Als_Standing. The four directional additives
## have their own clock, independent of the gait's left/right marker phase.
enum State { WALK, START, START_FROM_WALK, RUN, FIRST_PIVOT, SECOND_PIVOT }

const PoseTransition := preload("fall_transition.gd")
const PLAY_RATE := 1.25
const PIVOT_ACTIVATION_SPEED := 2.0

var state := State.WALK
var time := 0.0
var weight := 0.0
var _relevant := false
var _pivot_requested := false
var _transition: PoseTransition
var _inertia_duration := 0.0
var _fade_elapsed := 0.0
var _fade_duration := 0.0

func _init(rig: Skeleton3D) -> void:
	_transition = PoseTransition.new(rig)

func reset() -> void:
	state = State.WALK
	time = 0.0
	weight = 0.0
	_relevant = false
	_pivot_requested = false
	_inertia_duration = 0.0
	_fade_duration = 0.0
	_transition.reset()

func notify_reversal(speed: float) -> void:
	if _relevant:
		_pivot_requested = speed < PIVOT_ACTIVATION_SPEED

func update(delta: float, relevant: bool, running: bool, fully_grounded: bool,
		partial_stance: bool, run_pose: float) -> void:
	if not relevant:
		if _relevant:
			reset()
		return

	# The automatic transition tests the previous asset-player sample. At an
	# exact end boundary UE still evaluates the last key before leaving.
	var finished := time > 1.0 + 0.000001
	match state:
		State.WALK:
			if running:
				if fully_grounded:
					state = State.START if partial_stance else State.START_FROM_WALK
					time = 0.15 if partial_stance else 0.10
					_inertia_duration = 0.10 if _relevant else 0.0
				else:
					state = State.RUN
		State.START, State.START_FROM_WALK:
			if finished:
				_fade_duration = 0.20 if state == State.START else 0.10
				_fade_elapsed = 0.0
				state = State.RUN
		State.RUN, State.FIRST_PIVOT, State.SECOND_PIVOT:
			if _pivot_requested:
				state = State.SECOND_PIVOT if state == State.FIRST_PIVOT else State.FIRST_PIVOT
				time = 0.25
				_inertia_duration = 0.10
				_fade_duration = 0.0
				_pivot_requested = false
			elif state != State.RUN and finished:
				state = State.RUN
				_inertia_duration = 0.20
			elif state == State.RUN and not running and run_pose < 0.20:
				state = State.WALK

	_relevant = true
	weight = 0.0
	if state != State.WALK and state != State.RUN:
		time += delta * PLAY_RATE
		weight = 1.0
	elif _fade_duration > 0.0:
		_fade_elapsed += delta
		weight = 1.0 - smoothstep(0.0, _fade_duration, _fade_elapsed)
		if _fade_elapsed >= _fade_duration:
			_fade_duration = 0.0

func apply_transition(delta: float) -> void:
	if _relevant:
		if _inertia_duration > 0.0:
			_transition.begin(_inertia_duration)
			_inertia_duration = 0.0
		_transition.advance(delta, 1.0)
		_transition.remember_evaluated_pose(delta)
