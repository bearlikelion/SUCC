class_name SUCCCamera
extends SpringArm3D

# Camera rig for SUCC, wrapping a SpringArm3D and Camera3D.
# Mouse look yaws the owner SUCC around Y and pitches this node around X.


# SUCC.camera_mode_changed fires for the same transition; connect either, not both.
signal mode_changed(mode: SUCC.CameraMode)


const PITCH_LIMIT_DEG: float = 89.0


@export var invert_mouse_y: bool = false
# Node that receives mouse yaw. Falls back to the parent when unset.
@export var yaw_target: Node3D


## Radians; the view's rotation.x, kept as a scalar so view tilt cannot flip it at the limit.
var pitch: float = 0.0
## Radians the view has turned that the body has not yet; add to its rotation.y for the view yaw.
var pending_yaw: float = 0.0

var _accumulated: Vector2 = Vector2.ZERO
var _yaw: float = 0.0
var _roll: float = 0.0
var _step_offset: float = 0.0
var _bob_offset: float = 0.0
var _bob_time: float = 0.0
# Physics tick count minus wall time in ticks, resynced every frame.
var _tick_clock_offset: float = 0.0
var _frame_time_ticks: float = 0.0
var _timed_frame: int = -1

@onready var camera: Camera3D = _find_camera()
# Eye height before bob and step offsets.
@onready var view_height: float = position.y


func _ready() -> void:
	pitch = rotation.x
	# The owner places this every frame from its interpolated origin.
	top_level = true
	# Emitted ahead of every _physics_process, so each reader in a tick sees the turned body.
	get_tree().physics_frame.connect(_on_physics_frame)
	get_tree().process_frame.connect(_on_process_frame)


func place(origin: Vector3, yaw: float) -> void:
	_yaw = yaw
	global_transform = Transform3D(
		Basis.from_euler(Vector3(pitch, yaw, _roll)),
		origin + Vector3.UP * (view_height + _step_offset + _bob_offset),
	)


func _find_camera() -> Camera3D:
	for child: Node in get_children():
		if child is Camera3D:
			return child
		for grandchild: Node in child.get_children():
			if grandchild is Camera3D:
				return grandchild
	return null


func set_step_offset(offset: float) -> void:
	_step_offset = offset


# Quake V_CalcBob: a sine over a fixed cycle, scaled by horizontal speed.
func update_bob(delta: float, horizontal_speed: float, grounded: bool,
		config: SUCCConfig) -> void:
	if config.bob_amount <= 0.0:
		_bob_offset = 0.0
		return

	# Airborne bob would fight the jump arc, so ease it out instead of freezing it.
	if not grounded:
		_bob_offset = move_toward(_bob_offset, 0.0, config.bob_max * 4.0 * delta)
		return

	_bob_time = fmod(_bob_time + delta, config.bob_cycle)
	var cycle: float = _bob_time / config.bob_cycle
	if cycle < config.bob_up:
		cycle = PI * cycle / config.bob_up
	else:
		cycle = PI + PI * (cycle - config.bob_up) / (1.0 - config.bob_up)

	var bob: float = horizontal_speed * config.bob_amount
	bob = bob * 0.3 + bob * 0.7 * sin(cycle)
	_bob_offset = clampf(bob, -config.bob_max, config.bob_max)


# Quake V_CalcRoll: tilt proportional to sideways velocity, capped at tilt_angle.
# Positive roll leans left, so strafing right needs a negative angle.
func update_tilt(delta: float, velocity: Vector3, config: SUCCConfig) -> void:
	if config.tilt_angle <= 0.0:
		_roll = move_toward(_roll, 0.0, deg_to_rad(60.0) * delta)
		return
	var side: float = velocity.dot(Vector3.RIGHT.rotated(Vector3.UP, _yaw))
	var lean: float = 1.0 if side < 0.0 else -1.0
	side = absf(side)
	var value: float = config.tilt_angle
	if side < config.tilt_speed:
		value = side * value / config.tilt_speed
	_roll = deg_to_rad(value * lean)


func handle_input(event: InputEvent, config: SUCCConfig) -> void:
	if not (event is InputEventMouseMotion):
		return
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		return
	var motion: InputEventMouseMotion = event
	# screen_relative skips the content scale factor, so sensitivity does not shift
	# with window size; relative also drifts right under Firefox pointer lock.
	var relative: Vector2 = motion.screen_relative
	relative *= config.mouse_sensitivity * deg_to_rad(config.degrees_per_unit)
	_accumulated += relative
	_apply_rotation()


## Turns the view by radians as mouse motion does, for look sources such as a gamepad stick
func turn(radians: Vector2) -> void:
	_accumulated += radians
	_apply_rotation()


func _get_yaw_body() -> Node3D:
	return yaw_target if yaw_target else get_parent() as Node3D


func _turn_body(body: Node3D, yaw: float) -> void:
	body.rotate_object_local(Vector3.UP, yaw)
	body.orthonormalize()


func _on_physics_frame() -> void:
	var poll_tick: float = _tick_clock_offset + _get_frame_time_ticks()
	var body: Node3D = _get_yaw_body()
	if pending_yaw == 0.0 or body == null:
		return
	var yaw: float = yaw_for_tick(
		pending_yaw, Engine.get_physics_frames(), poll_tick, _get_tick_fraction()
	)
	pending_yaw -= yaw
	_turn_body(body, yaw)


func _on_process_frame() -> void:
	_tick_clock_offset = Engine.get_physics_frames() + _get_tick_fraction() \
		- _get_frame_time_ticks()


# Mouse motion arrives once per frame, so a tick must leave the share that came after it.
static func yaw_for_tick(
		pending: float, tick: int, poll_tick: float, poll_fraction: float) -> float:
	var ticks_left: int = clampi(
		roundi(poll_tick - poll_fraction) - tick, 0, Engine.max_physics_steps_per_frame - 1
	)
	return pending / (1.0 + ticks_left + poll_fraction)


# Sampled on the frame's first call, or slow ticks would skew the clock.
func _get_frame_time_ticks() -> float:
	if _timed_frame != Engine.get_process_frames():
		_timed_frame = Engine.get_process_frames()
		_frame_time_ticks = Time.get_ticks_usec() * 1e-6 * Engine.physics_ticks_per_second
	return _frame_time_ticks


# The physics jitter fix can push the fraction slightly out of range.
func _get_tick_fraction() -> float:
	return clampf(Engine.get_physics_interpolation_fraction(), 0.0, 1.0)


func _apply_rotation() -> void:
	var body: Node3D = _get_yaw_body()
	if body == null:
		return
	# A turn made inside a tick is already sampled at the tick rate.
	if body is SUCC and not Engine.is_in_physics_frame():
		pending_yaw -= _accumulated.x
	else:
		_turn_body(body, -_accumulated.x)

	var invert: float = -1.0 if invert_mouse_y else 1.0
	pitch = clampf(
		pitch - invert * _accumulated.y,
		deg_to_rad(-PITCH_LIMIT_DEG),
		deg_to_rad(PITCH_LIMIT_DEG),
	)
	_accumulated = Vector2.ZERO


func apply_mode(mode: SUCC.CameraMode, config: SUCCConfig) -> void:
	match mode:
		SUCC.CameraMode.FIRST_PERSON:
			spring_length = 0.0
		SUCC.CameraMode.THIRD_PERSON:
			spring_length = config.third_person_distance
	mode_changed.emit(mode)
