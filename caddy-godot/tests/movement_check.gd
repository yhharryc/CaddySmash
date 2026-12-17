extends Node3D
## Headless verification that the ported movement reproduces the Unreal numbers.
##
##   godot --headless --path caddy-godot tests/movement_check.tscn
##
## Drives an ArcadeVehicle through scripted inputs and checks the values the UE
## tuning implies: top speed, steering rate, lateral friction retention, and the
## reverse-steering latch hysteresis.

const TICK := 1.0 / 60.0
## The wall sits far from the origin so the speed and friction checks, which run
## from (0,0,0), can never reach it. Geometry is built up front because the suite
## steps physics by hand and cannot add colliders mid-run.
const WALL_Z := -5000.0
## Same idea for the arena: far enough that no other check can drive into it.
const ARENA_CENTER := Vector3(0.0, 0.0, 8000.0)

## Pass --verbose-checks to log each check to user://check_progress.log as it
## starts. Written to a file rather than stdout because Godot's stdout is
## block-buffered when piped, so nothing appears until the process exits — which
## is useless for locating a hang.
@onready var verbose: bool = OS.get_cmdline_user_args().has("--verbose-checks")

var _progress_log: FileAccess = null

var _vehicle: ArcadeVehicle
## Stand-in opponent for the combat checks.
var _target: ArcadeVehicle
var _wall: StaticBody3D
var _arena: CircularArena
var _failures: PackedStringArray = []
var _results: PackedStringArray = []


func _ready() -> void:
	Engine.physics_ticks_per_second = 60
	_vehicle = _make_vehicle()
	add_child(_vehicle)
	_target = _make_vehicle()
	_target.name = "TargetVehicle"
	add_child(_target)
	# Parked out of the way; the combat checks move it where they need it.
	_target.global_position = Vector3(0.0, 0.35, 3000.0)
	_wall = _make_wall()
	add_child(_wall)
	_arena = CircularArena.new()
	_arena.position = ARENA_CENTER
	add_child(_arena)
	# One physics frame registers the bodies, then resume at idle time so
	# stepping _physics_process by hand does not fight the server's query flush.
	await get_tree().physics_frame
	await get_tree().process_frame
	_run()
	_report()
	get_tree().quit(1 if _failures.size() > 0 else 0)


func _make_wall() -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = Vector3(0.0, 0.35, WALL_Z)
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400.0, 2.0, 1.0)
	shape.shape = box
	body.add_child(shape)
	return body


## Parks the car 20 m short of the wall, pointing at it.
func _approach_wall() -> void:
	_reset()
	_vehicle.global_position = Vector3(0.0, 0.35, WALL_Z + 20.0)


func _make_vehicle() -> ArcadeVehicle:
	var vehicle := ArcadeVehicle.new()
	vehicle.tuning = load("res://resources/tuning/tuning_default.tres")
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.4, 0.875, 2.3)
	shape.shape = box
	vehicle.add_child(shape)
	return vehicle


## Steps the vehicle for a duration with fixed inputs. Returns seconds elapsed.
func _drive(seconds: float, throttle: float, brake: float, intent: Vector3, grip := 0.0) -> void:
	var steps := int(round(seconds / TICK))
	for i in steps:
		_vehicle.set_move_intent(intent)
		_vehicle.set_throttle_input(throttle)
		_vehicle.set_brake_reverse_input(brake)
		_vehicle.set_grip_input(grip)
		_vehicle._physics_process(TICK)


func _reset() -> void:
	_vehicle.velocity = Vector3.ZERO
	_vehicle.rotation = Vector3.ZERO
	_vehicle.global_position = Vector3(0.0, 0.35, 0.0)
	_vehicle.reverse_steering_active = false
	_vehicle.set_control_lock_enabled(false)
	# The stick-to-intent check leaves a held stick behind, and knockback DI reads
	# it: without this, every later knockback would be launched at an angle.
	_vehicle.stick_intent = Vector3.ZERO
	# A check that leaves an effect mid-flight (a knockback interrupted by death,
	# an aborted swing) would otherwise hand the next check a car that cannot drive.
	_vehicle.set_external_velocity_control_enabled(false)
	# Must be cleared, or checks that wait for the next collision see the previous
	# one still latched and skip their approach entirely.
	_vehicle.last_collision = null
	_vehicle.last_collision_time = -1.0


func _run() -> void:
	for check in [
		"_check_stick_to_world_intent",
		"_check_top_speed",
		"_check_acceleration_time",
		"_check_steering_rate",
		"_check_lateral_friction",
		"_check_sideways_deceleration",
		"_check_reverse_steering_latch",
		"_check_control_lock",
		"_check_wall_glide",
		"_check_attack",
		"_check_hitstun_lock",
		"_check_swing_clash",
		"_check_swing_arc",
		"_check_wall_bounce",
		"_check_collision_knockback",
		"_check_hitbox_debug",
		"_check_impact_adjudication",
		"_check_combat_reactions",
		"_check_directional_influence",
		"_check_knockback_momentum",
		"_check_arena",
		"_check_player_roster",
		"_check_scene_wiring",
		"_check_camera_framing",
		"_check_easing",
		"_check_feel",
		"_check_lean",
		"_check_charge_feel",
		"_check_drift_trail",
		"_check_shockwave_mesh",
		"_check_momentum",
		"_check_contest",
		"_check_hit_stop",
		"_check_impact_fx",
		"_check_collision_fx_toggles",
		"_check_handling_presets",
		"_check_prediction_groundwork",
		"_check_tuning_panel",
	]:
		_log_progress("start %s" % check)
		call(check)
		_log_progress("done  %s" % check)


func _log_progress(message: String) -> void:
	if not verbose:
		return
	if _progress_log == null:
		_progress_log = FileAccess.open("user://check_progress.log", FileAccess.WRITE)
	if _progress_log != null:
		_progress_log.store_line(message)
		_progress_log.flush()


# ---------------------------------------------------------------------------
# Combat
# ---------------------------------------------------------------------------

## Builds the raw collision payload the movement layer would hand to the
## adjudicator, so scoring can be checked without staging a real crash.
func _make_collision(
	normal_speed: float, target_is_vehicle := true, drifting := false
) -> VehicleCollisionEvent:
	var collision := VehicleCollisionEvent.new()
	collision.collider = _target
	collision.normal = Vector3.BACK
	collision.total_speed = maxf(normal_speed, 10.0)
	collision.normal_impact_speed = normal_speed
	collision.relative_normal_speed = normal_speed
	collision.target_is_vehicle = target_is_vehicle
	collision.is_drifting = drifting
	return collision


# ---------------------------------------------------------------------------
# Swing against swing
# ---------------------------------------------------------------------------

## Installs a combat node, clearing any a previous check queue_freed but left in
## the tree. Same single-frame hazard as _make_attack: a queue_freed node still
## answers VehicleCombat.find_for, which the clash resolution calls to find the
## swinging car's own combat.
func _install_combat(car: ArcadeVehicle) -> VehicleCombat:
	for child in car.get_children():
		if child is VehicleCombat:
			car.remove_child(child)
			child.free()
	var combat := VehicleCombat.new()
	combat.vehicle = car
	combat.tuning = load("res://resources/tuning/combat_default.tres")
	car.add_child(combat)
	combat._ready()
	return combat


## Back to full health, swings cleared, cooldowns spent, the attacker parked at
## the origin facing -Z. The caller places the target.
func _reset_clash_pair(
	own_combat: VehicleCombat,
	target_combat: VehicleCombat,
	attack: VehicleAttack,
	target_attack: VehicleAttack
) -> void:
	own_combat.revive()
	target_combat.revive()
	attack.abort_to_ready()
	target_attack.abort_to_ready()
	attack.cooldown_remaining = 0.0
	target_attack.cooldown_remaining = 0.0
	_vehicle.global_position = ATTACK_ORIGIN
	_vehicle.rotation.y = 0.0
	_vehicle.velocity = Vector3.ZERO
	_target.velocity = Vector3.ZERO


## Presses both buttons on the same tick and steps the two swings in lockstep,
## the way two players mashing at each other would.
func _step_clash(a: VehicleAttack, b: VehicleAttack, ticks: int) -> void:
	for i in ticks:
		a.set_attack_input_pressed(i == 0)
		b.set_attack_input_pressed(i == 0)
		a._physics_process(TICK)
		b._physics_process(TICK)


## Two committed swings that have each other in their cones trade position, not
## health. The asymmetric case matters as much as the clash itself: pressing the
## button while facing the wrong way must not protect anyone.
##
## Velocities are read straight after the clash rather than after a combat tick,
## because _start_knockback sets them at once and a tick would also apply DI.
func _check_swing_clash() -> void:
	_reset()
	var attack := _make_attack()
	var own_combat := _install_combat(_vehicle)
	own_combat.attack = attack

	var target_combat := _stage_target(2.5, 0.0)
	var target_attack := VehicleAttack.new()
	target_attack.vehicle = _target
	target_attack.tuning = load("res://resources/tuning/attack_default.tres")
	_target.add_child(target_attack)
	target_combat.attack = target_attack

	# Nose to nose: the attacker looks down -Z, the target turns to face it. Both
	# sticks are cleared so the knockback is not bent by a leftover DI input.
	_target.rotation.y = PI
	_vehicle.stick_intent = Vector3.ZERO
	_target.stick_intent = Vector3.ZERO

	var clashes := [0]
	attack.swing_clashed.connect(
		func(_other: ArcadeVehicle, _at: Vector3) -> void: clashes[0] += 1
	)
	var target_clashes := [0]
	target_attack.swing_clashed.connect(
		func(_other: ArcadeVehicle, _at: Vector3) -> void: target_clashes[0] += 1
	)

	_step_clash(attack, target_attack, 8)

	_expect(clashes[0] == 1, "two swings into each other clash once (%d)" % clashes[0])
	_expect(
		target_clashes[0] == 1,
		"the clash is announced on both cars (%d)" % target_clashes[0]
	)
	_record(
		"health lost by the swinger in a clash",
		own_combat.tuning.max_health - own_combat.health, "hp", 0.0, 0.001
	)
	_record(
		"health lost by the other car in a clash",
		target_combat.tuning.max_health - target_combat.health, "hp", 0.0, 0.001
	)
	_expect(
		own_combat.is_knocked_back() and target_combat.is_knocked_back(),
		"a clash shoves both cars"
	)
	_expect(
		not own_combat.is_staggered() and not target_combat.is_staggered(),
		"a clash does not spin either car out"
	)

	# Apart along the line between them: the attacker stands at +Z of the target,
	# so it goes further +Z and the target further -Z.
	# Straight apart, with no sideways drift: a nose-to-nose overlap is symmetric,
	# so its centre sits on the line between the cars.
	_expect(
		_vehicle.velocity.z > 0.0 and _target.velocity.z < 0.0
		and absf(_vehicle.velocity.x) < 0.001 and absf(_target.velocity.x) < 0.001,
		"a clash pushes the two cars straight apart (%v vs %v)"
		% [_vehicle.velocity, _target.velocity]
	)
	_record("clash push symmetry", _vehicle.velocity.z, "m/s", -_target.velocity.z, 0.001)
	_record(
		"clash push speed", _vehicle.get_planar_speed(), "m/s",
		own_combat.tuning.medium_knockback_speed, 0.001
	)

	# Both swings end and both pay the cooldown, or two players leaning on the
	# button would clash again on the very next frame.
	_expect(
		(
			attack.state == VehicleAttack.State.READY
			and target_attack.state == VehicleAttack.State.READY
		),
		"a clash ends both swings"
	)
	_expect(
		attack.cooldown_remaining > 0.0 and target_attack.cooldown_remaining > 0.0,
		"a clash charges both cooldowns (%.3f / %.3f)"
		% [attack.cooldown_remaining, target_attack.cooldown_remaining]
	)

	# Swinging the other way is no defence. At 3.2 m the target's area starts at
	# its own bumper, 4.35 m from the attacker, beyond the attacker's 3.8 reach,
	# so the areas never meet -- while the target's tail, 2.05 m out, is hit.
	own_combat.revive()
	target_combat.revive()
	attack.abort_to_ready()
	target_attack.abort_to_ready()
	attack.cooldown_remaining = 0.0
	target_attack.cooldown_remaining = 0.0
	_target.global_position = ATTACK_ORIGIN + Vector3(0.0, 0.0, -3.2)
	_target.rotation.y = 0.0
	var before := target_combat.health
	_step_clash(attack, target_attack, 8)
	_record(
		"damage to a car swinging away from the hit",
		before - target_combat.health, "hp", attack.tuning.light.damage, 0.001
	)
	_expect(clashes[0] == 1, "a swing facing away does not clash (%d)" % clashes[0])

	# The areas meeting is the whole rule. 6.5 m apart nose to nose, neither body
	# is in the other's reach (6.5 - 1.15 > 3.8), but the two 3.8 m areas overlap
	# in the middle -- the case that used to do nothing at all.
	var points: Array[Vector3] = []
	attack.swing_clashed.connect(
		func(_other: ArcadeVehicle, at: Vector3) -> void: points.append(at)
	)
	_reset_clash_pair(own_combat, target_combat, attack, target_attack)
	_target.global_position = ATTACK_ORIGIN + Vector3(0.0, 0.0, -6.5)
	_target.rotation.y = PI
	_step_clash(attack, target_attack, 8)
	_expect(clashes[0] == 2, "two swats meeting in the middle draw (%d)" % clashes[0])
	_expect(
		is_equal_approx(own_combat.health, own_combat.tuning.max_health)
		and is_equal_approx(target_combat.health, target_combat.tuning.max_health),
		"a draw at range hurts nobody"
	)
	_record(
		"draw contact, midway between two cars 6.5 m apart",
		points[0].z - ATTACK_ORIGIN.z if not points.is_empty() else 0.0, "m", -3.25, 0.001
	)

	# A glancing draw bounces each car away from where the areas met, not along
	# the line between the cars. The target sits ahead and to the right, facing
	# across the attacker's path.
	_reset_clash_pair(own_combat, target_combat, attack, target_attack)
	_target.global_position = ATTACK_ORIGIN + Vector3(4.0, 0.0, -4.0)
	_target.rotation.y = PI * 0.5
	points.clear()
	_step_clash(attack, target_attack, 8)
	_expect(clashes[0] == 3, "a glancing overlap draws too (%d)" % clashes[0])
	if not points.is_empty():
		var contact := points[0]
		var own_away := _vehicle.global_position - contact
		var target_away := _target.global_position - contact
		own_away.y = 0.0
		target_away.y = 0.0
		var own_push := Vector3(_vehicle.velocity.x, 0.0, _vehicle.velocity.z).normalized()
		var target_push := Vector3(_target.velocity.x, 0.0, _target.velocity.z).normalized()
		_expect(
			own_push.dot(own_away.normalized()) > 0.999
			and target_push.dot(target_away.normalized()) > 0.999,
			"each car bounces away from the contact point (%.3f, %.3f)"
			% [own_push.dot(own_away.normalized()), target_push.dot(target_away.normalized())]
		)
		var straight_apart := (_vehicle.global_position - _target.global_position)
		straight_apart.y = 0.0
		_expect(
			own_push.dot(straight_apart.normalized()) < 0.995,
			"which is not simply straight away from the other car (%.1f deg off)"
			% rad_to_deg(own_push.angle_to(straight_apart))
		)

	own_combat.revive()
	target_combat.revive()
	target_combat.attack = null
	target_attack.free()
	own_combat.free()
	attack.free()
	_reset()


## Every SwingArc currently parented to the scene, oldest first.
func _swing_arcs() -> Array[SwingArc]:
	var found: Array[SwingArc] = []
	for child in get_tree().current_scene.get_children():
		if child is SwingArc and not child.is_queued_for_deletion():
			found.append(child)
	return found


## The slash has to BE the hitbox: same reach, same cone, aimed along the facing
## captured at swing start, following the car's position but not its rotation.
## The shape is checked through edge_points rather than read back from the mesh,
## which the headless renderer does not hand back.
func _check_swing_arc() -> void:
	_reset()
	var attack := _make_attack()
	var fx := ImpactFx.new()
	fx.vehicle = _vehicle
	fx.attack = attack
	fx.tuning = load("res://resources/tuning/impact_fx_default.tres").duplicate()
	_vehicle.add_child(fx)
	var move: AttackMove = attack.tuning.light

	var before := _swing_arcs().size()
	attack.cooldown_remaining = 0.0
	_step_attack_once(attack, true)
	var arcs := _swing_arcs()
	_expect(
		arcs.size() == before + 1,
		"a swing draws exactly one slash, on the press (%d new)" % (arcs.size() - before)
	)
	if arcs.size() <= before:
		fx.free()
		attack.free()
		return
	var arc: SwingArc = arcs[arcs.size() - 1]

	_record("slash reach", arc.reach, "m", move.reach, 0.001)
	_record("slash half-angle", rad_to_deg(arc.half_angle_rad), "deg", move.half_angle_deg, 0.001)
	_record(
		"slash sweep spans wind-up and live cone",
		arc.sweep_seconds, "s", move.startup_seconds + move.active_seconds, 0.001
	)
	_expect(
		arc.direction.is_equal_approx(attack.swing_direction),
		"the slash is aimed along the captured swing direction"
	)

	# Every drawn point inside the cone, the outer rim on the reach exactly.
	var cos_limit := cos(arc.half_angle_rad) - 0.0001
	var inside := true
	var rim := 0.0
	for i in 41:
		for point in arc.edge_points(float(i) / 40.0):
			var planar := Vector3(point.x, 0.0, point.z)
			rim = maxf(rim, planar.length())
			if arc.direction.dot(planar.normalized()) < cos_limit:
				inside = false
	_expect(inside, "every point of the slash lies inside the attack cone")
	_record("slash outer rim", rim, "m", move.reach, 0.001)
	var tip := arc.edge_points(0.0)
	var middle := arc.edge_points(0.5)
	_expect(
		tip[0].is_equal_approx(tip[1]) and middle[0].length() < middle[1].length() - 0.5,
		"the crescent comes to a point at its ends and is thick in the middle"
	)
	_record(
		"slash blade depth at its middle",
		middle[1].length() - middle[0].length(), "m", fx.tuning.swing_arc_thickness, 0.001
	)
	# Half the 2.3 m body is 1.15; the blade must sit clear of it.
	_expect(
		middle[0].length() > 1.15,
		"the slash clears the body (%.2f m from centre)" % middle[0].length()
	)

	# The leading edge eases out: most of the span is covered early.
	arc._process(arc.sweep_seconds * 0.5)
	_expect(
		arc.sweep_progress() > 0.75,
		"the slash covers most of its span by half time (%.2f)" % arc.sweep_progress()
	)

	# Position follows the car; rotation never does, exactly like the hitbox.
	var aimed := arc.direction
	_vehicle.global_position += Vector3(2.0, 0.0, -1.0)
	_vehicle.rotation.y = 1.2
	arc._process(TICK)
	_record(
		"slash stays on the car",
		(arc.global_position - _vehicle.global_position).length(), "m", 0.0, 0.001
	)
	_expect(
		arc.direction.is_equal_approx(aimed) and arc.global_basis.is_equal_approx(Basis.IDENTITY),
		"turning the car does not drag the slash around"
	)

	# Consecutive swings alternate sides, so mashing reads as a flurry.
	attack.abort_to_ready()
	attack.cooldown_remaining = 0.0
	_step_attack_once(attack, false)
	_step_attack_once(attack, true)
	arcs = _swing_arcs()
	var second: SwingArc = arcs[arcs.size() - 1]
	_expect(
		second != arc and is_equal_approx(second.sweep_sign, -arc.sweep_sign),
		"the next slash sweeps the other way"
	)

	# Gone once it has faded.
	arc._process(arc.sweep_seconds + arc.linger_seconds)
	_expect(arc.is_queued_for_deletion(), "the slash frees itself once it fades")

	for leftover in _swing_arcs():
		leftover.free()
	arc.free()
	fx.free()
	attack.free()
	_reset()


# ---------------------------------------------------------------------------
# Wall bounce, collision knockback, hitbox overlay
# ---------------------------------------------------------------------------

## ClankGlints currently in the scene, for telling a draw's VFX from a hit's.
func _clank_glints() -> int:
	var count := 0
	for child in get_tree().current_scene.get_children():
		if String(child.name).begins_with("ClankGlint") and not child.is_queued_for_deletion():
			count += 1
	return count


## Steps the attack alone, so the car stays where the check put it.
func _swing_in_place(attack: VehicleAttack, ticks: int) -> void:
	for i in ticks:
		attack.set_attack_input_pressed(i == 0)
		attack._physics_process(TICK)


## A swing whose cone reaches the test wall bounces the car straight back off it,
## once, without hurting it. Out of reach, nothing happens.
func _check_wall_bounce() -> void:
	_reset()
	var attack := _make_attack()
	var combat := _install_combat(_vehicle)
	combat.attack = attack
	var move: AttackMove = attack.tuning.light

	# The wall's face is at WALL_Z + 0.5; park 2.5 m short of it, nose on.
	_vehicle.global_position = Vector3(0.0, 0.35, WALL_Z + 0.5 + 2.5)
	_vehicle.rotation.y = 0.0
	_vehicle.stick_intent = Vector3.ZERO

	var bounces := [0]
	var normals: Array[Vector3] = []
	attack.swing_hit_wall.connect(
		func(_at: Vector3, normal: Vector3) -> void:
			bounces[0] += 1
			normals.append(normal)
	)
	attack.cooldown_remaining = 0.0
	_swing_in_place(attack, 12)

	_expect(bounces[0] == 1, "a swing into a wall bounces once (%d)" % bounces[0])
	_expect(
		normals.size() == 1 and normals[0].z > 0.99,
		"the wall's normal points back out at the car (%s)" % str(normals)
	)
	_expect(combat.is_knocked_back(), "the swinger is knocked back off the wall")
	_expect(
		_vehicle.velocity.z > 0.0 and absf(_vehicle.velocity.x) < 0.001,
		"the bounce sends the car straight away from the wall (%v)" % _vehicle.velocity
	)
	_record(
		"wall bounce speed", _vehicle.get_planar_speed(), "m/s",
		combat.tuning.light_knockback_speed, 0.001
	)
	_record(
		"health lost bouncing off a wall",
		combat.tuning.max_health - combat.health, "hp", 0.0, 0.001
	)
	_expect(
		attack.state == VehicleAttack.State.READY and attack.cooldown_remaining > 0.0,
		"a wall ends the swing and charges the cooldown (%.3f)" % attack.cooldown_remaining
	)

	# Just out of reach: the rays fall short and the swing runs its course.
	combat.revive()
	attack.abort_to_ready()
	attack.cooldown_remaining = 0.0
	_vehicle.global_position = Vector3(0.0, 0.35, WALL_Z + 0.5 + move.reach + 0.4)
	_vehicle.velocity = Vector3.ZERO
	_swing_in_place(attack, 40)
	_expect(bounces[0] == 1, "a wall beyond reach is not bounced off (%d)" % bounces[0])
	_expect(not combat.is_knocked_back(), "and the car is not shoved")

	combat.revive()
	combat.attack = null
	combat.free()
	attack.free()
	_reset()


## A bump's shove ramps with closing speed instead of every real collision
## getting the heavy table's ~5.3 m. Read off knockback_started, which carries
## the speed and duration the shove was launched with.
func _check_collision_knockback() -> void:
	_reset()
	var combat := _install_combat(_vehicle)
	var tuning := combat.tuning
	var launches: Array[Vector2] = []
	combat.knockback_started.connect(
		func(_direction: Vector3, speed: float, duration: float) -> void:
			launches.append(Vector2(speed, duration))
	)

	var closing_speeds := [4.0, 8.0, 15.0, 25.0, 40.0]
	var shoves: Array[float] = []
	for closing in closing_speeds:
		combat.revive()
		_vehicle.global_position = Vector3(0.0, 0.35, 0.0)
		_vehicle.velocity = Vector3.ZERO
		_target.global_position = Vector3(0.0, 0.35, -6.0)
		var impact := ImpactEvent.new()
		impact.attacker = _target
		impact.target = _vehicle
		# HEAVY on purpose: that is what nearly every real bump scores, and the
		# shove must not read it.
		impact.tier = ImpactTier.Value.HEAVY
		impact.from_collision = true
		impact.effective_normal_speed = closing
		impact.normal = Vector3.BACK
		impact.apply_knockback = true
		launches.clear()
		combat.receive_impact(impact)
		var launch: Vector2 = launches[0] if not launches.is_empty() else Vector2.ZERO
		shoves.append(launch.x * launch.y)
		var t := combat.collision_strength(closing)
		_record(
			"collision shove at %.0f m/s closing" % closing,
			launch.x * launch.y,
			"m",
			lerpf(tuning.collision_knockback_min_speed, tuning.collision_knockback_max_speed, t)
			* lerpf(tuning.collision_knockback_min_duration, tuning.collision_knockback_max_duration, t),
			0.001
		)

	var rising := true
	for i in range(1, shoves.size() - 1):
		rising = rising and shoves[i] > shoves[i - 1]
	_expect(rising, "a harder bump shoves further (%s)" % str(shoves))
	var cap := tuning.collision_knockback_max_speed * tuning.collision_knockback_max_duration
	_expect(
		is_equal_approx(shoves[shoves.size() - 1], cap),
		"past full_at the shove is capped (%.2f m)" % shoves[shoves.size() - 1]
	)
	var old_heavy := tuning.heavy_knockback_speed * tuning.heavy_knockback_duration
	_expect(
		cap < old_heavy * 0.6,
		"the hardest bump shoves well under the old flat heavy (%.2f vs %.2f m)" % [cap, old_heavy]
	)

	# A swat or a clash is not a collision, and still reads its tier table.
	combat.revive()
	launches.clear()
	var swat := ImpactEvent.new()
	swat.attacker = _target
	swat.target = _vehicle
	swat.tier = ImpactTier.Value.MEDIUM
	swat.apply_knockback = true
	combat.receive_impact(swat)
	_record(
		"non-collision knockback still reads the tier table",
		launches[0].x if not launches.is_empty() else 0.0,
		"m/s", tuning.medium_knockback_speed, 0.001
	)

	combat.revive()
	combat.free()
	_reset()


## F4 draws the same cone the hit scan uses, and marks a hurtbox sitting in a
## live cone.
func _check_hitbox_debug() -> void:
	var attack := _make_attack()
	_stage_target(2.5, 0.0)
	var target_attack := VehicleAttack.new()
	target_attack.vehicle = _target
	target_attack.tuning = load("res://resources/tuning/attack_default.tres")
	_target.add_child(target_attack)
	var move: AttackMove = attack.tuning.light

	var lines := HitboxDebug.segments_for(_vehicle)
	var rim := 0.0
	var widest := 0.0
	var origin := _vehicle.global_position
	for line in lines:
		if line[2] != HitboxDebug.ready_color:
			continue
		for point in [line[0], line[1]]:
			var planar: Vector3 = point - origin
			planar.y = 0.0
			if planar.length() < 0.01:
				continue
			rim = maxf(rim, planar.length())
			widest = maxf(widest, rad_to_deg(Vector3.FORWARD.angle_to(planar)))
	_record("overlay cone reach", rim, "m", move.reach, 0.001)
	_record("overlay cone half-angle", widest, "deg", move.half_angle_deg, 0.01)

	_expect(
		HitboxDebug.hurtbox_color_for(_target) == HitboxDebug.hurtbox_color,
		"a hurtbox outside any live cone is drawn plain"
	)
	attack.swing_direction = Vector3.FORWARD
	attack._set_state(VehicleAttack.State.ACTIVE)
	_expect(
		HitboxDebug.hurtbox_color_for(_target) == HitboxDebug.live_color,
		"a hurtbox inside a live cone turns red"
	)
	attack.abort_to_ready()

	# Two committed swings whose areas meet: the overlap is outlined in white,
	# centred between two cars 6.5 m apart nose to nose.
	_target.global_position = ATTACK_ORIGIN + Vector3(0.0, 0.0, -6.5)
	_target.rotation.y = PI
	_expect(HitboxDebug.draw_segments().is_empty(), "no draw outline while neither swings")
	attack._begin_swing(VehicleAttack.Kind.LIGHT)
	target_attack._begin_swing(VehicleAttack.Kind.LIGHT)
	var overlap := HitboxDebug.draw_segments()
	var overlap_ok := not overlap.is_empty()
	for line in overlap:
		for point in [line[0], line[1]]:
			var along: float = point.z - ATTACK_ORIGIN.z
			overlap_ok = overlap_ok and along < -2.65 and along > -3.85 and line[2] == HitboxDebug.draw_color
	_expect(
		overlap_ok,
		"two committed areas that meet are outlined in white, between the cars (%d lines)"
		% overlap.size()
	)
	attack.abort_to_ready()
	target_attack.abort_to_ready()

	var was_shown: bool = HitboxDebug.shown
	var press := InputEventAction.new()
	press.action = "caddy_debug_hitboxes"
	press.pressed = true
	HitboxDebug._unhandled_input(press)
	_expect(HitboxDebug.shown != was_shown, "F4 toggles the hitbox overlay")
	HitboxDebug._unhandled_input(press)
	_expect(HitboxDebug.shown == was_shown, "and toggles it back")

	target_attack.free()
	attack.free()
	_reset()


func _check_impact_adjudication() -> void:
	var adjudicator := ImpactAdjudicator.new()
	adjudicator.vehicle = _vehicle
	adjudicator.tuning = load("res://resources/tuning/impact_default.tres")

	# Tier boundaries. Score equals effective normal speed at scale 1.
	_expect(
		adjudicator.adjudicate(_make_collision(2.0)) == null,
		"a 2.0 m/s tap scores below the light threshold and is dropped"
	)
	var light := adjudicator.adjudicate(_make_collision(3.0))
	_expect(
		light != null and light.tier == ImpactTier.Value.LIGHT,
		"3.0 m/s scores light"
	)
	adjudicator._cooldown_remaining = 0.0
	var medium := adjudicator.adjudicate(_make_collision(7.0))
	_expect(
		medium != null and medium.tier == ImpactTier.Value.MEDIUM,
		"7.0 m/s scores medium"
	)
	var heavy := adjudicator.adjudicate(_make_collision(12.0))
	_expect(
		heavy != null and heavy.tier == ImpactTier.Value.HEAVY,
		"12.0 m/s scores heavy"
	)

	# Collisions take no health. The score and the tier still come out, because
	# that is what picks the knockback table and settles the momentum contest.
	if heavy != null:
		_record("heavy collision damage at 12 m/s", heavy.damage, "hp", 0.0, 0.001)
	if light != null:
		_record("light collision damage at 3 m/s", light.damage, "hp", 0.0, 0.001)
	_expect(
		light != null and light.apply_knockback,
		"a collision that deals no damage still shoves"
	)

	# Dormant, not deleted: the switch brings the ported UE formula back exactly.
	var live_damage := ImpactTuning.new()
	live_damage.enable_collision_damage = true
	adjudicator.tuning = live_damage
	adjudicator._cooldown_remaining = 0.0
	var paid := adjudicator.adjudicate(_make_collision(12.0))
	_record(
		"heavy damage with collision damage switched back on",
		paid.damage if paid != null else 0.0, "hp", 12.0 * 1.2 * 1.55, 0.001
	)
	adjudicator.tuning = load("res://resources/tuning/impact_default.tres")
	adjudicator._cooldown_remaining = 0.0

	# Multipliers stack onto the score, which can promote a tier.
	var drift_hit := adjudicator.adjudicate(_make_collision(6.0, true, true))
	if drift_hit != null:
		_record("drift impact score at 6 m/s", drift_hit.impact_score, "", 6.0 * 1.1, 0.001)
		_expect(
			drift_hit.tier == ImpactTier.Value.MEDIUM,
			"the drift multiplier promotes a 6.0 m/s hit from light to medium"
		)

	# Gates.
	_expect(
		adjudicator.adjudicate(_make_collision(12.0, false)) == null,
		"hitting a wall scores nothing when a vehicle target is required"
	)
	var slow := _make_collision(12.0)
	slow.total_speed = 1.0
	_expect(
		adjudicator.adjudicate(slow) == null,
		"a hit below min_speed_for_event is dropped"
	)

	# Stagger gating follows the attacker's tuning, not the target's.
	_expect(
		light != null and not light.apply_stagger, "light impacts do not stagger by default"
	)
	_expect(medium != null and medium.apply_stagger, "medium impacts stagger")
	_expect(heavy != null and heavy.apply_stagger, "heavy impacts stagger")
	_expect(heavy != null and heavy.apply_knockback, "heavy impacts knock back")

	# Car-on-car no longer resolves here at all: it routes to ClashArbiter so the
	# pair is scored once from a pre-movement snapshot instead of by whoever
	# ticked first. The rate limit moved with it, from per-attacker to per-pair.
	adjudicator._cooldown_remaining = 0.0
	adjudicator._on_blocking_collision(_make_collision(12.0))
	_expect(
		is_zero_approx(adjudicator._cooldown_remaining),
		"a car-on-car hit no longer arms the per-attacker cooldown"
	)

	adjudicator.free()


func _check_combat_reactions() -> void:
	var combat := VehicleCombat.new()
	combat.vehicle = _vehicle
	combat.tuning = load("res://resources/tuning/combat_default.tres")
	_vehicle.add_child(combat)

	_reset()
	_vehicle.global_position = Vector3.ZERO
	_target.global_position = Vector3(0.0, 0.35, -6.0)

	var impact := ImpactEvent.new()
	impact.attacker = _target
	impact.target = _vehicle
	impact.tier = ImpactTier.Value.HEAVY
	impact.damage = 20.0
	impact.normal = Vector3.BACK
	impact.apply_knockback = true
	impact.apply_stagger = true

	var start_health := combat.health
	combat.receive_impact(impact)

	_record("health after a 20 hp hit", combat.health, "hp", start_health - 20.0, 0.001)
	_expect(combat.is_knocked_back(), "a heavy impact starts knockback")
	_expect(combat.is_staggered(), "a heavy impact starts stagger")
	_expect(_vehicle.control_locked, "stagger locks out input")
	_expect(
		_vehicle.external_velocity_control, "knockback takes velocity control"
	)

	# Shoved directly away from the attacker, which is 6 m in front (-Z).
	var ticks := 0
	combat._physics_process(TICK)
	ticks += 1
	_expect(
		_vehicle.velocity.z > 0.0 and absf(_vehicle.velocity.x) < 0.001,
		"knockback shoves straight away from the attacker (%v)" % _vehicle.velocity
	)
	_record(
		"heavy knockback speed",
		_vehicle.get_planar_speed(),
		"m/s",
		combat.tuning.heavy_knockback_speed,
		0.001
	)

	# Hold for the whole window, then hand back with the carry ratio.
	while combat.is_knocked_back() and ticks < 200:
		combat._physics_process(TICK)
		ticks += 1
	_record(
		"knockback window",
		float(ticks) * TICK,
		"s",
		combat.tuning.heavy_knockback_duration,
		0.15
	)
	_expect(
		not _vehicle.external_velocity_control, "knockback hands velocity control back"
	)
	_record(
		"knockback carry speed",
		_vehicle.get_planar_speed(),
		"m/s",
		combat.tuning.heavy_knockback_speed * combat.tuning.heavy_knockback_carry,
		0.001
	)
	var knockback_ticks := ticks

	# Stagger keeps input locked at least until the shove ends, so control never
	# comes back mid-knockback. With both at 0.4 s they end on the same tick.
	while combat.is_staggered() and ticks < 400:
		combat._physics_process(TICK)
		ticks += 1
	_record(
		"heavy stagger input lock",
		float(ticks) * TICK,
		"s",
		combat.tuning.heavy_stagger_input_lock,
		0.08
	)
	_expect(ticks >= knockback_ticks, "stagger lasts at least as long as the knockback")
	_expect(not _vehicle.control_locked, "input unlocks when the stagger ends")

	# Getting shoved interrupts a swing. Unlike the dash this is not an ownership
	# conflict -- the swing never drives velocity -- it is a design call: you do
	# not get to finish your attack while being knocked about.
	var attack := _make_attack()
	combat.attack = attack
	_reset()
	_step_attack_once(attack, true)
	_expect(attack.is_active(), "attack is active before the interrupting hit")
	combat.receive_impact(impact)
	_expect(not attack.is_active(), "knockback interrupts an in-progress swing")
	_expect(
		_vehicle.external_velocity_control,
		"knockback owns velocity control after interrupting the swing"
	)

	# Damage floors at zero and fires destroyed exactly once.
	var destroyed_count := [0]
	combat.destroyed.connect(func() -> void: destroyed_count[0] += 1)
	combat.apply_damage(10000.0)
	_record("health floors at zero", combat.health, "hp", 0.0, 0.001)
	combat.apply_damage(10.0)
	_expect(
		destroyed_count[0] == 1,
		"destroyed fires once and a dead car takes no more damage (%d)" % destroyed_count[0]
	)

	attack.queue_free()
	combat.queue_free()


## Smash-style DI. Uses CombatTuning's script defaults (18°, dead zone 0.3, no
## speed influence) rather than the project .tres, so retuning DI in play does
## not break the suite.
func _check_directional_influence() -> void:
	var combat := VehicleCombat.new()
	combat.vehicle = _vehicle
	combat.tuning = CombatTuning.new()
	# DI alone: the attacker-momentum blend has its own check.
	combat.tuning.knockback_momentum_blend = 0.0
	_vehicle.add_child(combat)

	var impact := ImpactEvent.new()
	impact.attacker = _target
	impact.target = _vehicle
	impact.tier = ImpactTier.Value.HEAVY
	impact.apply_knockback = true

	# Attacker 6 m in front (-Z), so the undirected launch is straight +Z. Returns
	# the launch angle in degrees, positive toward +X.
	var launch := func(stick: Vector3) -> float:
		_reset()
		_vehicle.global_position = Vector3.ZERO
		_target.global_position = Vector3(0.0, 0.35, -6.0)
		_vehicle.stick_intent = stick
		combat.apply_reactions(impact)
		combat._physics_process(TICK)
		var v := _vehicle.velocity
		var angle := rad_to_deg(atan2(v.x, v.z))
		while combat.is_knocked_back():
			combat._physics_process(TICK)
		return angle

	_record("DI: no stick", launch.call(Vector3.ZERO), "deg", 0.0, 0.01)
	_record("DI: full stick across (+X)", launch.call(Vector3.RIGHT), "deg", 18.0, 0.01)
	_record("DI: full stick across (-X)", launch.call(Vector3.LEFT), "deg", -18.0, 0.01)
	_record("DI: stick along, away from attacker", launch.call(Vector3.BACK), "deg", 0.0, 0.01)
	_record("DI: stick along, toward attacker", launch.call(Vector3.FORWARD), "deg", 0.0, 0.01)
	_record("DI: half stick across", launch.call(Vector3.RIGHT * 0.5), "deg", 9.0, 0.01)
	_record(
		"DI: diagonal stick (45 deg off the launch)",
		launch.call((Vector3.RIGHT + Vector3.BACK).normalized()), "deg", 18.0 * sin(PI / 4.0), 0.01
	)
	_record("DI: stick inside the dead zone", launch.call(Vector3.RIGHT * 0.2), "deg", 0.0, 0.01)

	# Read when hitlag ends, not on contact: the freeze is the window to choose.
	_reset()
	_vehicle.global_position = Vector3.ZERO
	_target.global_position = Vector3(0.0, 0.35, -6.0)
	_vehicle.stick_intent = Vector3.RIGHT
	HitStop.freeze_remaining = 0.2
	combat.apply_reactions(impact)
	combat._physics_process(TICK)
	_expect(
		absf(_vehicle.velocity.x) < 0.001,
		"DI waits while the hit stop is frozen (%v)" % _vehicle.velocity
	)
	HitStop.freeze_remaining = 0.0
	combat._physics_process(TICK)
	_record(
		"DI: applied once the freeze ends",
		rad_to_deg(atan2(_vehicle.velocity.x, _vehicle.velocity.z)), "deg", 18.0, 0.01
	)
	# Read once: moving the stick later in the shove changes nothing.
	_vehicle.stick_intent = Vector3.LEFT
	combat._physics_process(TICK)
	_record(
		"DI: read once, not steered mid-shove",
		rad_to_deg(atan2(_vehicle.velocity.x, _vehicle.velocity.z)), "deg", 18.0, 0.01
	)
	while combat.is_knocked_back():
		combat._physics_process(TICK)
	HitStop.cancel()

	# Launch speed influence, when turned on.
	combat.tuning.knockback_di_speed_scale = 0.15
	var speed := func(stick: Vector3) -> float:
		_reset()
		_vehicle.global_position = Vector3.ZERO
		_target.global_position = Vector3(0.0, 0.35, -6.0)
		_vehicle.stick_intent = stick
		combat.apply_reactions(impact)
		combat._physics_process(TICK)
		var s := _vehicle.get_planar_speed()
		while combat.is_knocked_back():
			combat._physics_process(TICK)
		return s
	_record("DI speed: held away from the attacker", speed.call(Vector3.BACK), "m/s", 13.2 * 1.15, 0.001)
	_record("DI speed: held toward the attacker", speed.call(Vector3.FORWARD), "m/s", 13.2 * 0.85, 0.001)
	_record("DI speed: held across", speed.call(Vector3.RIGHT), "m/s", 13.2, 0.001)

	# A staggered car's controls are locked, but its stick still counts for DI.
	_reset()
	_vehicle.set_control_lock_enabled(true)
	_vehicle.set_move_intent_from_stick(Vector2(1.0, 0.0))
	_expect(not _vehicle.has_move_intent, "a locked car takes no steering intent")
	_record("locked car still records the stick for DI", _vehicle.stick_intent.x, "", 1.0, 0.001)
	_reset()

	combat.queue_free()


## Attacker-momentum blend. Uses CombatTuning's script default (0.35) so retuning
## it in play does not break the suite. The hit car sits at the origin with the
## attacker 6 m in front (-Z): straight away is +Z, and angles are toward +X.
func _check_knockback_momentum() -> void:
	var combat := VehicleCombat.new()
	combat.vehicle = _vehicle
	combat.tuning = CombatTuning.new()
	_vehicle.add_child(combat)
	var top_speed := _target.get_max_speed()

	var impact := ImpactEvent.new()
	impact.attacker = _target
	impact.target = _vehicle
	impact.tier = ImpactTier.Value.HEAVY
	impact.apply_knockback = true

	var launch := func(attacker_velocity: Vector3, stick: Vector3 = Vector3.ZERO) -> float:
		_reset()
		_vehicle.global_position = Vector3.ZERO
		_target.global_position = Vector3(0.0, 0.35, -6.0)
		_target.velocity = attacker_velocity
		# The suite steps physics by hand, so ClashArbiter's frame-start snapshot
		# still holds the target's velocity from a real frame long ago. Drop it so
		# the arbiter falls back to the velocity set above.
		ClashArbiter._snapshot.erase(_target.get_instance_id())
		_vehicle.stick_intent = stick
		combat.apply_reactions(impact)
		combat._physics_process(TICK)
		var v := _vehicle.velocity
		var angle := rad_to_deg(atan2(v.x, v.z))
		while combat.is_knocked_back():
			combat._physics_process(TICK)
		return angle

	var blend := combat.tuning.knockback_momentum_blend
	_record("momentum: stationary attacker", launch.call(Vector3.ZERO), "deg", 0.0, 0.01)
	_record(
		"momentum: full-speed 90 deg sideswipe",
		launch.call(Vector3.RIGHT * top_speed), "deg", rad_to_deg(atan(blend / (1.0 - blend))), 0.01
	)
	var half := blend * 0.5
	_record(
		"momentum: half-speed sideswipe",
		launch.call(Vector3.RIGHT * top_speed * 0.5), "deg", rad_to_deg(atan(half / (1.0 - half))), 0.01
	)
	_record("momentum: head-on (path already points away)", launch.call(Vector3.BACK * top_speed), "deg", 0.0, 0.01)
	_record(
		"momentum: attacker reversing away never pulls the car back",
		launch.call(Vector3.FORWARD * top_speed), "deg", 0.0, 0.01
	)
	_expect(_vehicle.velocity.z >= 0.0, "momentum never launches the car toward the attacker")
	# Travelling diagonally away (+X, -Z): only the sideways half of the path counts.
	var sideways := blend * sqrt(0.5)
	_record(
		"momentum: diagonal-away path keeps only its sideways share",
		launch.call((Vector3.RIGHT + Vector3.FORWARD).normalized() * top_speed), "deg",
		rad_to_deg(atan(sideways / (1.0 - blend))), 0.01
	)
	# Applied before DI, so DI rotates the blended launch. The stick (+X) is no
	# longer square to that launch, so DI adds max_angle * cos(blended angle).
	var blended := rad_to_deg(atan(blend / (1.0 - blend)))
	_record(
		"momentum then DI: sideswipe plus stick toward +X",
		launch.call(Vector3.RIGHT * top_speed, Vector3.RIGHT), "deg",
		blended + combat.tuning.knockback_di_max_angle_deg * cos(deg_to_rad(blended)), 0.01
	)

	combat.tuning.knockback_momentum_blend = 0.0
	_record(
		"momentum: blend 0 leaves the launch straight away",
		launch.call(Vector3.RIGHT * top_speed), "deg", 0.0, 0.001
	)

	_target.velocity = Vector3.ZERO
	_reset()
	combat.queue_free()


# ---------------------------------------------------------------------------
# Collision response
# ---------------------------------------------------------------------------

func _check_wall_glide() -> void:
	# Head-on into a flat wall. The arcade response must convert the impact into
	# a slide rather than stopping the car, and pick the side move intent asks for.
	_approach_wall()
	var events: Array[VehicleCollisionEvent] = []
	_vehicle.blocking_collision.connect(func(e: VehicleCollisionEvent) -> void: events.append(e))

	var guard := 0
	while _vehicle.last_collision == null and guard < 600:
		_drive(TICK, 1.0, 0.0, Vector3.FORWARD)
		guard += 1
	_expect(_vehicle.last_collision != null, "head-on impact produces a collision event")

	var hit: VehicleCollisionEvent = _vehicle.last_collision
	if hit != null:
		_expect(
			hit.collider == _wall, "collision event reports the wall as collider"
		)
		_expect(
			hit.normal_impact_speed > _vehicle.tuning.min_normal_impact_speed_for_glide,
			"head-on impact registers a hard normal impact (%.2f)" % hit.normal_impact_speed
		)
		_expect(
			absf(hit.normal.y) < 0.001,
			"collision normal is flattened to the ground plane (y %.4f)" % hit.normal.y
		)

	# One tick later the car must still be moving, and moving sideways.
	_drive(TICK, 1.0, 0.0, Vector3.FORWARD)
	var glide_speed := _vehicle.get_planar_speed()
	_expect(
		glide_speed >= _vehicle.tuning.min_wall_glide_speed * _vehicle.tuning.speed_retain_ratio * 0.5,
		"head-on hit keeps a minimum glide instead of stopping dead (%.2f m/s)" % glide_speed
	)
	_expect(
		absf(_vehicle.velocity.x) > absf(_vehicle.velocity.z),
		"post-impact travel is along the wall, not into it (%v)" % _vehicle.velocity
	)

	# Move intent must be able to choose which way it glides off a dead-on hit.
	var right_x := _glide_direction_for_intent(Vector3.RIGHT)
	var left_x := _glide_direction_for_intent(Vector3.LEFT)
	_expect(
		right_x > 0.0 and left_x < 0.0,
		"wall glide input assist steers the slide (right %.2f, left %.2f)" % [right_x, left_x]
	)
	_expect(
		is_equal_approx(absf(right_x), absf(left_x)),
		"the glide is symmetric either way (%.3f vs %.3f)" % [absf(right_x), absf(left_x)]
	)

	_expect(events.size() >= 1, "blocking_collision fired %d time(s)" % events.size())


## A dead-on hit leaves no tangent to slide along, so the response picks a side
## from move intent. Exercised directly rather than through a staged crash: the
## side intent has to be held on the exact contact tick, and a car steering that
## way would have turned off the wall before reaching it. With forward intent the
## two candidate tangents tie exactly, which is what made the staged version
## always resolve to +X regardless of the side asked for.
func _glide_direction_for_intent(intent: Vector3) -> float:
	_reset()
	_vehicle.set_move_intent(intent)
	var head_on_velocity := Vector3(0.0, 0.0, -_vehicle.tuning.max_forward_speed)
	var wall_normal := Vector3(0.0, 0.0, 1.0)
	return _vehicle._compute_arcade_wall_glide_velocity(head_on_velocity, wall_normal, TICK).x


# ---------------------------------------------------------------------------
# Light attack
# ---------------------------------------------------------------------------

## The attack checks run in their own corner of the world: the cone walks the
## whole `vehicles` group, so a car another check parked near the origin would
## otherwise wander into the swing.
const ATTACK_ORIGIN := Vector3(7000.0, 0.35, 0.0)


func _make_attack() -> VehicleAttack:
	# Earlier checks queue_free theirs, which does not take effect until the frame
	# ends -- and the whole suite runs inside one frame. A stale node is still a
	# child and still answers VehicleAttack.find_for, which the clash check calls,
	# so it has to go now rather than later.
	for child in _vehicle.get_children():
		if child is VehicleAttack:
			_vehicle.remove_child(child)
			child.free()
	var attack := VehicleAttack.new()
	attack.vehicle = _vehicle
	attack.tuning = load("res://resources/tuning/attack_default.tres")
	_vehicle.add_child(attack)
	return attack


## Steps attack then vehicle, matching the physics priority ordering in-game.
func _step_attack(
	attack: VehicleAttack, seconds: float, held: bool, throttle := 0.0
) -> void:
	for i in int(round(seconds / TICK)):
		_step_attack_once(attack, held, throttle)


func _step_attack_once(attack: VehicleAttack, held: bool, throttle := 0.0) -> void:
	attack.set_attack_input_pressed(held)
	_vehicle.set_throttle_input(throttle)
	_vehicle.set_brake_reverse_input(0.0)
	attack._physics_process(TICK)
	_vehicle._physics_process(TICK)


## Getting hit keeps a car from swinging until the shove (and the stagger's input
## lock) is over, each behind its own switch. Attack before combat each tick,
## the in-game physics priority order.
func _check_hitstun_lock() -> void:
	_reset()
	var attack := _make_attack()
	# Duplicated: the .tres is shared by every check in the suite.
	attack.tuning = attack.tuning.duplicate()
	var combat := _install_combat(_vehicle)

	var step := func(held: bool) -> void:
		attack.set_attack_input_pressed(held)
		attack._physics_process(TICK)
		combat._physics_process(TICK)
	var fresh := func() -> void:
		combat.revive()
		attack.abort_to_ready()
		attack.cooldown_remaining = 0.0
		step.call(false)
	var shove := func() -> void:
		var impact := ImpactEvent.new()
		impact.target = _vehicle
		impact.tier = ImpactTier.Value.LIGHT
		impact.knockback_direction = Vector3.BACK
		impact.apply_knockback = true
		impact.apply_stagger = false
		combat.receive_impact(impact)
	var stagger := func() -> void:
		var impact := ImpactEvent.new()
		impact.target = _vehicle
		impact.tier = ImpactTier.Value.LIGHT
		impact.normal = Vector3.FORWARD
		impact.apply_knockback = false
		impact.apply_stagger = true
		combat.receive_impact(impact)

	# Pressing during the shove starts nothing, for the whole shove.
	fresh.call()
	shove.call()
	_expect(combat.is_knocked_back(), "the test impact shoves the car")
	_expect(attack.is_in_hitstun(), "a shoved car reports hitstun")
	step.call(true)
	var swung_while_shoved := attack.state != VehicleAttack.State.READY
	var guard := 0
	while combat.is_knocked_back() and guard < 120:
		step.call(true)
		swung_while_shoved = swung_while_shoved or attack.state != VehicleAttack.State.READY
		guard += 1
	_expect(not swung_while_shoved, "no swing starts while being shoved")
	_expect(not attack.is_in_hitstun(), "hitstun ends with the shove")

	# Once it is over, a fresh press swings at once.
	step.call(false)
	step.call(true)
	_expect(
		attack.state != VehicleAttack.State.READY,
		"a press after the shove swings straight away (%d)" % attack.state
	)

	# A press just before the shove ends is buffered, not dropped.
	fresh.call()
	shove.call()
	guard = 0
	while combat.knockback_remaining > 2.5 * TICK and guard < 120:
		step.call(false)
		guard += 1
	step.call(true)
	var buffered_swing := false
	for i in 8:
		step.call(false)
		buffered_swing = buffered_swing or attack.state != VehicleAttack.State.READY
	_expect(buffered_swing, "a press near the end of the shove fires when it ends")

	# The switch off restores the old behaviour: swing out of the shove.
	fresh.call()
	attack.tuning.lock_during_knockback = false
	shove.call()
	step.call(true)
	_expect(
		combat.is_knocked_back() and attack.state != VehicleAttack.State.READY,
		"with Lock During Knockback off, a shoved car can swing"
	)
	attack.tuning.lock_during_knockback = true

	# Stagger has its own switch.
	fresh.call()
	stagger.call()
	_expect(combat.is_staggered(), "the test impact staggers the car")
	step.call(true)
	_expect(
		attack.state == VehicleAttack.State.READY,
		"no swing starts while staggered (%d)" % attack.state
	)
	fresh.call()
	attack.tuning.lock_during_stagger = false
	stagger.call()
	step.call(true)
	_expect(
		combat.is_staggered() and attack.state != VehicleAttack.State.READY,
		"with Lock During Stagger off, a staggered car can swing"
	)

	# Freed now, not queued: the suite runs in one frame and later checks look
	# these up with find_for.
	combat.revive()
	_vehicle.remove_child(combat)
	combat.free()
	_vehicle.remove_child(attack)
	attack.free()


## Faces the attacker down -Z and puts a live target `distance` away at `angle`
## degrees off the nose. Returns the target's combat node.
func _stage_target(distance: float, angle_deg: float) -> VehicleCombat:
	_vehicle.global_position = ATTACK_ORIGIN
	_vehicle.rotation.y = 0.0
	_vehicle.velocity = Vector3.ZERO

	var offset := Vector3(0.0, 0.0, -distance).rotated(Vector3.UP, deg_to_rad(angle_deg))
	_target.global_position = ATTACK_ORIGIN + offset
	# The hurtbox is the car's box, so its yaw changes what is in reach. Reset to
	# nose-on so every check starts from the same body.
	_target.rotation.y = 0.0
	_target.velocity = Vector3.ZERO
	_target.set_external_velocity_control_enabled(false)
	_target.set_control_lock_enabled(false)

	var combat := VehicleCombat.find_for(_target)
	if combat == null:
		combat = VehicleCombat.new()
		combat.vehicle = _target
		combat.tuning = load("res://resources/tuning/combat_default.tres")
		_target.add_child(combat)
		combat._ready()
	combat.revive()
	return combat


## Runs one full swing and reports how much health the target lost.
func _swing_damage(
	attack: VehicleAttack, distance: float, angle_deg: float, target_yaw := 0.0
) -> float:
	var combat := _stage_target(distance, angle_deg)
	_target.rotation.y = target_yaw
	var before := combat.health
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	_step_attack_once(attack, true)
	_step_attack(attack, 0.6, false)
	return before - combat.health


func _check_attack() -> void:
	var attack := _make_attack()
	var move: AttackMove = attack.tuning.light
	_expect(move != null, "the attack tuning resource ships a light move")

	# A target dead ahead and inside the cone takes exactly the move's damage.
	var dead_ahead := _swing_damage(attack, 2.5, 0.0)
	_record("light swat damage, dead ahead", dead_ahead, "hp", move.damage, 0.001)

	# The target is hit through its real box. Nose-on, its near edge is 1.15 m
	# (half its 2.3 m length) in front of its centre, so a car whose centre sits
	# past the rim is still hit while that edge is inside it.
	var radius := 1.15
	_record("damage just inside reach", _swing_damage(attack, move.reach - 0.2, 0.0), "hp", move.damage, 0.001)
	_record(
		"damage with the centre past the rim but the body inside",
		_swing_damage(attack, move.reach + radius - 0.15, 0.0), "hp", move.damage, 0.001
	)
	_record(
		"damage with the whole body beyond reach",
		_swing_damage(attack, move.reach + radius + 0.3, 0.0), "hp", 0.0, 0.001
	)

	# Angle. Inside the half-angle lands, outside it misses -- this is what makes
	# it a cone in front rather than a radius around the car.
	_record(
		"damage inside the cone edge",
		_swing_damage(attack, 2.5, move.half_angle_deg - 8.0),
		"hp", move.damage, 0.001
	)
	# At 2.5 m and 70 degrees off the nose the centre is outside the 60 degree
	# cone, but the box's near corner sits at 39 degrees: a hit. At 100 degrees
	# the nearest corner is at 68 degrees: a miss.
	_record(
		"damage with the centre outside the cone but a corner inside",
		_swing_damage(attack, 2.5, 70.0), "hp", move.damage, 0.001
	)
	_record(
		"damage with the whole body outside the cone edge",
		_swing_damage(attack, 2.5, 100.0), "hp", 0.0, 0.001
	)

	# A box, not a circle: the same car at the same distance is in reach nose-on
	# (near edge 1.15 m closer than its centre) and out of reach side-on (0.7).
	var box_distance := move.reach + 0.9
	_record(
		"damage to a car nose-on at %.1f m" % box_distance,
		_swing_damage(attack, box_distance, 0.0), "hp", move.damage, 0.001
	)
	_record(
		"damage to the same car side-on at %.1f m" % box_distance,
		_swing_damage(attack, box_distance, 0.0, PI * 0.5), "hp", 0.0, 0.001
	)
	_record("damage directly behind", _swing_damage(attack, 2.5, 180.0), "hp", 0.0, 0.001)

	# Once per swing, not once per active frame. Without the already-hit set the
	# cone would tick damage every frame it stayed live and delete a car instantly.
	var combat := _stage_target(2.5, 0.0)
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	var before := combat.health
	_step_attack_once(attack, true)
	_step_attack(attack, 0.6, false)
	_expect(
		attack.hits_this_swing == 1,
		"one swing registers exactly one hit on one car (%d)" % attack.hits_this_swing
	)
	_record("health lost to a single swing", before - combat.health, "hp", move.damage, 0.001)

	# Phase order and the startup gate: nothing may land during the wind-up.
	combat = _stage_target(2.5, 0.0)
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	_step_attack_once(attack, true)
	_expect(
		attack.state == VehicleAttack.State.STARTUP,
		"the press enters startup (%d)" % attack.state
	)
	_expect(
		is_equal_approx(combat.health, combat.tuning.max_health),
		"no damage during startup -- the cone is not live yet"
	)
	_step_attack(attack, move.startup_seconds, false)
	_expect(
		attack.state == VehicleAttack.State.ACTIVE or attack.hits_this_swing == 1,
		"startup hands off to the live cone"
	)
	var guard := 0
	while attack.state != VehicleAttack.State.READY and guard < 300:
		_step_attack_once(attack, false)
		guard += 1
	_expect(attack.state == VehicleAttack.State.READY, "the swing completes back to ready")
	_record(
		"cooldown the moment the swing ends", attack.cooldown_remaining, "s",
		move.cooldown_seconds, 0.02
	)

	# Total swing length, counted from the press itself. Each phase ends on the
	# first tick at or past its duration, so the total runs up to one tick long
	# per phase -- the bound is asserted rather than an exact figure, so this
	# does not break if the physics rate changes.
	_stage_target(2.5, 0.0)
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	var ticks := 0
	_step_attack_once(attack, true)
	ticks += 1
	while attack.state != VehicleAttack.State.READY and ticks < 300:
		_step_attack_once(attack, false)
		ticks += 1
	var swing_seconds := float(ticks) * TICK
	var nominal := move.startup_seconds + move.active_seconds + move.recovery_seconds
	_expect(
		swing_seconds >= nominal and swing_seconds <= nominal + 3.0 * TICK,
		"a swing runs startup+active+recovery (%.3f s, nominal %.3f)"
		% [swing_seconds, nominal]
	)

	# The swing must not take the car over: a quick swat is not a mobility move,
	# which is the whole difference from the dash it replaced.
	_expect(
		not _vehicle.external_velocity_control,
		"swinging never takes velocity control"
	)

	# Cooldown gates a retrigger.
	_stage_target(2.5, 0.0)
	attack.cooldown_remaining = move.cooldown_seconds
	_step_attack_once(attack, true)
	_expect(
		attack.state == VehicleAttack.State.READY,
		"cooldown blocks a retrigger (%.2f s left)" % attack.cooldown_remaining
	)

	# ...but the press is buffered, so it fires as soon as the cooldown clears
	# rather than being silently dropped.
	attack.cooldown_remaining = 0.05
	_step_attack_once(attack, true)
	_step_attack(attack, 0.1, false)
	_expect(
		attack.state != VehicleAttack.State.READY or attack.hits_this_swing > 0,
		"a press during cooldown is buffered and fires when it clears"
	)
	_step_attack(attack, 0.6, false)

	# Knockback comes from the target's own tuned table, not from a second set of
	# numbers living in the attack.
	combat = _stage_target(2.5, 0.0)
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	_step_attack_once(attack, true)
	_step_attack(attack, move.startup_seconds + TICK, false)
	_expect(
		combat.is_knocked_back(),
		"a landed swat starts the target's knockback"
	)
	_step_attack(attack, 0.6, false)

	# Reaction tier: light by default, so it must NOT stagger -- impact_default has
	# stagger_on_light off and the swat agrees with it.
	_expect(
		not move.apply_stagger,
		"the light move does not stagger, matching stagger_on_light"
	)

	# A dead car cannot be hit again.
	combat = _stage_target(2.5, 0.0)
	combat.health = 0.0
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	_step_attack_once(attack, true)
	_step_attack(attack, 0.6, false)
	_expect(attack.hits_this_swing == 0, "an eliminated car is not struck again")
	combat.revive()

	# Heavy: a hold past the threshold fires the heavy on release, through the very
	# same state machine. Proves the framework is general rather than light-shaped.
	var heavy := AttackMove.new()
	heavy.display_name = "Heavy probe"
	heavy.reach = 5.0
	heavy.half_angle_deg = 35.0
	heavy.damage = 150.0
	heavy.startup_seconds = 0.18
	heavy.cooldown_seconds = 0.5
	attack.tuning = attack.tuning.duplicate()
	attack.tuning.heavy = heavy

	combat = _stage_target(5.6, 0.0)
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	_expect(
		is_zero_approx(attack.hold_alpha()),
		"hold alpha is zero before the button goes down"
	)
	# Held past the threshold, then released. The light fires first (it is on
	# press), so the target is revived before the heavy is measured.
	# Held down throughout: the light fires on press and runs its course, and
	# because nothing re-presses, no second light fires while the button stays
	# down. The target sits at 5.6 m -- its nose 4.45 m out, beyond the light's
	# 3.8 reach and inside the heavy's 5.0 -- so only the heavy can score, which
	# is what isolates it.
	_step_attack(attack, 0.9, true)
	_expect(
		attack.hold_alpha() >= 0.999,
		"holding past the threshold fills hold alpha (%.2f)" % attack.hold_alpha()
	)
	_expect(
		attack.state == VehicleAttack.State.READY,
		"the light has run its course while the button is still held (%d)" % attack.state
	)
	var heavy_before := combat.health
	_record(
		"light damage at 5.6 m (beyond its reach)",
		combat.tuning.max_health - heavy_before, "hp", 0.0, 0.001
	)
	_step_attack_once(attack, false)
	_step_attack(attack, 0.9, false)
	_expect(
		attack.current_kind == VehicleAttack.Kind.HEAVY,
		"releasing a long hold runs the heavy move"
	)
	_record(
		"heavy damage at 5.6 m (beyond the light's reach)",
		heavy_before - combat.health, "hp", heavy.damage, 0.001
	)

	# Rewind: the swing is simulation state, so a prediction rewind has to restore
	# it. Without this a resimulated client diverges the moment it swings.
	attack.tuning.heavy = null
	_stage_target(2.5, 0.0)
	attack.cooldown_remaining = 0.0
	attack.abort_to_ready()
	_step_attack_once(attack, true)
	var snapshot := attack.capture_state()
	var expected_state := attack.state
	var expected_elapsed := attack.state_elapsed
	_step_attack(attack, 0.6, false)
	attack.apply_state(snapshot)
	_expect(
		attack.state == expected_state
		and is_equal_approx(attack.state_elapsed, expected_elapsed),
		"attack capture_state -> run the swing -> apply_state rewinds the phase"
	)

	attack.abort_to_ready()
	_expect(attack.state == VehicleAttack.State.READY, "abort returns to ready")
	_target.global_position = Vector3(0.0, 0.35, 3000.0)
	attack.queue_free()


## With a world-fixed camera yaw of 0 (how the UE boom was configured), stick up
## must point at -Z and stick right at +X. A sign flip here steers the car the
## wrong way without failing any of the speed or friction checks.
func _check_stick_to_world_intent() -> void:
	_reset()
	_vehicle.intent_yaw_source = null

	_vehicle.set_move_intent_from_stick(Vector2(0.0, 1.0))
	_expect(
		_vehicle.move_intent.is_equal_approx(Vector3.FORWARD),
		"stick up -> world forward (got %v)" % _vehicle.move_intent
	)
	_vehicle.set_move_intent_from_stick(Vector2(1.0, 0.0))
	_expect(
		_vehicle.move_intent.is_equal_approx(Vector3.RIGHT),
		"stick right -> world right (got %v)" % _vehicle.move_intent
	)
	_vehicle.set_move_intent_from_stick(Vector2(0.05, 0.0))
	_expect(not _vehicle.has_move_intent, "sub-dead-zone stick clears intent")


func _check_top_speed() -> void:
	_reset()
	_drive(6.0, 1.0, 0.0, Vector3.FORWARD)
	var speed := _vehicle.get_planar_speed()
	_record("top speed (full throttle, 6s)", speed, "m/s", 22.0, 0.05)
	_expect(
		_vehicle.get_forward_speed() <= _vehicle.tuning.max_forward_speed + 0.01,
		"forward speed must stay clamped to max_forward_speed"
	)


func _check_acceleration_time() -> void:
	_reset()
	var elapsed := 0.0
	while _vehicle.get_forward_speed() < 20.0 and elapsed < 5.0:
		_drive(TICK, 1.0, 0.0, Vector3.FORWARD)
		elapsed += TICK
	# Closed form for v <- (v + 62*dt) * (1 - 0.3*dt) at 60 Hz reaches 20 m/s on
	# tick 21, so anything other than 0.350s means the gas model drifted.
	_record("0 -> 20 m/s", elapsed, "s", 21.0 * TICK, 0.02)


func _check_steering_rate() -> void:
	# Drifting steering is 540 * 1.35 = 729 deg/s.
	_reset()
	_drive(2.0, 1.0, 0.0, Vector3.FORWARD)
	var start_yaw := _vehicle.rotation.y
	_drive(0.1, 1.0, 0.0, Vector3.LEFT)
	var rate := rad_to_deg(absf(angle_difference(start_yaw, _vehicle.rotation.y))) / 0.1
	_record("drift steering rate", rate, "deg/s", 729.0, 0.02)

	_reset()
	_drive(2.0, 1.0, 0.0, Vector3.FORWARD, 1.0)
	start_yaw = _vehicle.rotation.y
	_drive(0.1, 1.0, 0.0, Vector3.LEFT, 1.0)
	rate = rad_to_deg(absf(angle_difference(start_yaw, _vehicle.rotation.y))) / 0.1
	_record("grip steering rate", rate, "deg/s", 540.0, 0.02)

	# Below min_speed_for_steering the body must not rotate at all.
	_reset()
	_drive(0.5, 0.0, 0.0, Vector3.LEFT)
	_expect(
		is_zero_approx(_vehicle.rotation.y),
		"must not steer below min_speed_for_steering (got yaw %.4f)" % _vehicle.rotation.y
	)


func _check_lateral_friction() -> void:
	# Spin the car 90 degrees off its velocity, then watch the slip decay.
	# The window is 0.3s deliberately: by ~0.7s grip has pulled total speed under
	# stop_speed_threshold and _perform_movement snaps to rest, which would
	# measure the stop threshold instead of the friction curve.
	# Retention is (1 - friction/60)^18: 0.9583^18 and 0.875^18.
	var drift_retained := _measure_slip_retention(0.0)
	var grip_retained := _measure_slip_retention(1.0)
	_record("slip retained after 0.3s (drift)", drift_retained * 100.0, "%", 46.48, 0.03)
	_record("slip retained after 0.3s (grip)", grip_retained * 100.0, "%", 9.04, 0.03)
	_expect(
		drift_retained > grip_retained * 4.0,
		"drift must hold slip far longer than grip (%.4f vs %.4f)" % [drift_retained, grip_retained]
	)

	# And grip must fully arrest the slide within a second.
	_reset()
	_drive(3.0, 1.0, 0.0, Vector3.FORWARD, 1.0)
	_vehicle.rotation.y = PI * 0.5
	_drive(1.0, 0.0, 0.0, Vector3.ZERO, 1.0)
	_expect(
		_vehicle.velocity.is_zero_approx(),
		"grip must bring a pure slide to rest within 1s (left %.4f m/s)"
		% _vehicle.get_planar_speed()
	)


## Measured with the throttle HELD. Drift persisting is a property of being on
## the power; off-throttle the car is supposed to scrub sideways momentum, so
## measuring that case would be testing the deceleration, not the drift.
## Throttle only touches the forward axis, so it cannot skew a lateral reading.
func _measure_slip_retention(grip: float) -> float:
	_reset()
	_drive(3.0, 1.0, 0.0, Vector3.FORWARD, grip)
	# Rotate the body without touching velocity: pure lateral slip.
	_vehicle.rotation.y = PI * 0.5
	var initial := absf(_vehicle.get_lateral_speed())
	_drive(18.0 * TICK, 1.0, 0.0, Vector3.ZERO, grip)
	return absf(_vehicle.get_lateral_speed()) / maxf(0.0001, initial)


## Deceleration used to act along the nose only, so momentum pointing sideways
## was immune to releasing the throttle and immune to the brake. A car could
## glide sideways for seconds with no input able to stop it.
func _check_sideways_deceleration() -> void:
	var slide := func(throttle: float, brake: float, seconds: float) -> float:
		_reset()
		_drive(3.0, 1.0, 0.0, Vector3.FORWARD)
		_vehicle.rotation.y = PI * 0.5
		var initial := absf(_vehicle.get_lateral_speed())
		_drive(seconds, throttle, brake, Vector3.ZERO)
		return absf(_vehicle.get_lateral_speed()) / maxf(0.0001, initial)

	var on_power: float = slide.call(1.0, 0.0, 0.3)
	var off_power: float = slide.call(0.0, 0.0, 0.3)
	var braking: float = slide.call(0.0, 1.0, 0.3)

	_expect(
		off_power < on_power * 0.5,
		"releasing the throttle scrubs a sideways slide (%.1f%% left vs %.1f%% on power)"
		% [off_power * 100.0, on_power * 100.0]
	)
	_expect(
		braking < off_power,
		"braking scrubs a slide harder than coasting (%.1f%% vs %.1f%%)"
		% [braking * 100.0, off_power * 100.0]
	)
	_expect(
		braking < 0.02,
		"full brake nearly kills a sideways slide in 0.3s (%.1f%% left)" % (braking * 100.0)
	)

	# And braking to a stop must actually stop, not run through zero into reverse.
	_reset()
	_drive(3.0, 1.0, 0.0, Vector3.FORWARD)
	_drive(0.45, 0.0, 1.0, Vector3.FORWARD)
	_expect(
		_vehicle.get_planar_speed() < 0.5,
		"braking from top speed comes to rest (%.2f m/s)" % _vehicle.get_planar_speed()
	)
	_expect(
		_vehicle.get_forward_speed() > -0.5,
		"braking does not launch the car backwards through zero (%.2f m/s)"
		% _vehicle.get_forward_speed()
	)
	# Holding the brake past the dwell still gives you reverse.
	_drive(1.0, 0.0, 1.0, Vector3.FORWARD)
	_expect(
		_vehicle.get_forward_speed() < -1.0,
		"holding the brake past the dwell still reverses (%.2f m/s)"
		% _vehicle.get_forward_speed()
	)


func _check_reverse_steering_latch() -> void:
	_reset()
	_expect(not _vehicle.reverse_steering_active, "latch starts off")

	# Braking from rest accelerates backwards at 40 m/s^2, so a single tick is
	# all the room there is below the 1.2 m/s enter speed.
	_drive(TICK, 0.0, 1.0, Vector3.FORWARD)
	_expect(
		-_vehicle.get_forward_speed() < _vehicle.tuning.reverse_steering_enter_speed,
		"one tick of reverse stays under enter speed (rev %.2f)" % -_vehicle.get_forward_speed()
	)
	_expect(
		not _vehicle.reverse_steering_active,
		"latch must stay off below enter speed (rev %.2f)" % -_vehicle.get_forward_speed()
	)
	_drive(1.0, 0.0, 1.0, Vector3.FORWARD)
	_expect(
		_vehicle.reverse_steering_active,
		"latch must arm once reversing past enter speed (rev %.2f)" % -_vehicle.get_forward_speed()
	)
	_record("reverse top speed", absf(_vehicle.get_forward_speed()), "m/s", 22.0, 0.05)

	# Coasting back toward the exit speed (0.7) releases it. From 22 m/s at the
	# 26 m/s^2 coast that takes ~0.8 s, so allow a full second.
	_drive(1.0, 0.0, 0.0, Vector3.FORWARD)
	_expect(
		not _vehicle.reverse_steering_active,
		"latch must release below exit speed (rev %.2f)" % -_vehicle.get_forward_speed()
	)


func _check_control_lock() -> void:
	_reset()
	_drive(2.0, 1.0, 0.0, Vector3.FORWARD)
	_vehicle.set_control_lock_enabled(true)
	_drive(0.5, 1.0, 1.0, Vector3.LEFT, 1.0)
	_expect(
		is_zero_approx(_vehicle.throttle_input) and not _vehicle.has_move_intent,
		"control lock must swallow all input"
	)
	_expect(
		_vehicle.is_drifting,
		"control lock must fall back to the drifty resting state"
	)


# ---------------------------------------------------------------------------
# Arena and roster
# ---------------------------------------------------------------------------

func _check_arena() -> void:
	var segments := _arena.wall_segments
	var wall := _arena.get_node_or_null("Wall")
	_expect(wall != null, "arena builds a wall body")
	if wall != null:
		# One CollisionShape3D plus one MeshInstance3D per segment.
		_record("wall child nodes", float(wall.get_child_count()), "", float(segments * 2), 0.001)

	# Spawns: evenly spaced on the inner ring, each facing the middle.
	var count := 4
	var centre := _arena.global_position
	for i in count:
		var spawn := _arena.get_spawn_transform(i, count)
		var offset := spawn.origin - centre
		offset.y = 0.0
		var expected_radius: float = _arena.radius * _arena.spawn_ring_fraction
		_expect(
			absf(offset.length() - expected_radius) < 0.01,
			"spawn %d sits on the inner ring (%.2f vs %.2f)" % [i, offset.length(), expected_radius]
		)
		# -Z is forward in Godot, so the nose is the negated third basis column.
		var facing := -spawn.basis.z
		_expect(
			facing.dot(-offset.normalized()) > 0.999,
			"spawn %d faces the centre (dot %.4f)" % [i, facing.dot(-offset.normalized())]
		)

	var first := _arena.get_spawn_transform(0, count).origin
	var second := _arena.get_spawn_transform(1, count).origin
	var separation := (first - centre).angle_to(second - centre)
	_record("spawn separation for 4 players", rad_to_deg(separation), "deg", 90.0, 0.01)

	# The ring wall must actually contain the car. Drive flat out at it.
	_reset()
	_vehicle.global_position = centre + Vector3(0.0, 0.35, 0.0)
	_drive(6.0, 1.0, 0.0, Vector3.RIGHT)
	var escaped := _vehicle.global_position - centre
	escaped.y = 0.0
	_expect(
		escaped.length() < _arena.radius,
		"the ring wall contains the car (%.2f m from centre, radius %.1f)"
		% [escaped.length(), _arena.radius]
	)
	_expect(
		_vehicle.last_collision != null,
		"driving into the ring wall registers a collision"
	)


func _check_player_roster() -> void:
	PlayerRoster.clear()
	_expect(PlayerRoster.count() == 0, "roster starts empty")

	var keyboard := InputDevice.keyboard()
	var pad_a := InputDevice.gamepad(0)
	var pad_b := InputDevice.gamepad(1)

	var slot_one := PlayerRoster.join(keyboard)
	_expect(slot_one != null and slot_one.index == 0, "first device takes seat P1")
	_expect(
		PlayerRoster.join(keyboard) == null, "the same device cannot take a second seat"
	)

	var slot_two := PlayerRoster.join(pad_a)
	_expect(slot_two != null and slot_two.index == 1, "second device takes seat P2")
	_expect(PlayerRoster.count() == 2, "roster holds two players")
	_expect(
		PlayerRoster.has_device(pad_a) and not PlayerRoster.has_device(pad_b),
		"roster reports device membership correctly"
	)

	# A freed seat is reused rather than leaving a gap.
	_expect(PlayerRoster.leave(keyboard), "a joined device can leave")
	_expect(PlayerRoster.count() == 1, "leaving frees the seat")
	var rejoin := PlayerRoster.join(pad_b)
	_expect(
		rejoin != null and rejoin.index == 0, "the lowest free seat is reused, not appended"
	)

	# Capacity.
	PlayerRoster.clear()
	for i in 5:
		PlayerRoster.join(InputDevice.gamepad(i))
	_expect(
		PlayerRoster.count() == PlayerRoster.MAX_PLAYERS,
		"roster caps at %d players (got %d)" % [PlayerRoster.MAX_PLAYERS, PlayerRoster.count()]
	)

	# Distinct colours, so players can tell their car apart.
	var colors := {}
	for slot in PlayerRoster.players:
		colors[slot.color()] = true
	_expect(colors.size() == PlayerRoster.count(), "each seat gets its own colour")

	PlayerRoster.clear()
	PlayerRoster.ensure_at_least_one()
	_expect(
		PlayerRoster.count() == 1 and PlayerRoster.players[0].device.is_keyboard(),
		"an empty roster falls back to one keyboard player"
	)
	PlayerRoster.clear()


# ---------------------------------------------------------------------------
# Scene wiring and camera
# ---------------------------------------------------------------------------

## Guards the node_paths trap: an @export node reference written into a .tscn as
## a bare NodePath resolves to null unless the node header declares it in
## node_paths. It fails silently, and every script here has a get_parent()
## fallback, so the only symptom was features quietly doing nothing — the dash
## never fired in game because Driver.skill was null.
func _check_scene_wiring() -> void:
	var scene := load("res://scenes/vehicle.tscn") as PackedScene
	var car := scene.instantiate() as ArcadeVehicle
	add_child(car)
	car.global_position = Vector3(0.0, 0.35, -3000.0)

	var driver: PlayerVehicleDriver = null
	var attack: VehicleAttack = null
	var adjudicator: ImpactAdjudicator = null
	for child in car.get_children():
		if child is PlayerVehicleDriver:
			driver = child
		elif child is VehicleAttack:
			attack = child
		elif child is ImpactAdjudicator:
			adjudicator = child
	var combat := VehicleCombat.find_for(car)

	_expect(driver != null, "vehicle scene has a driver")
	_expect(attack != null, "vehicle scene has an attack node")
	_expect(combat != null, "vehicle scene has a combat node")
	_expect(adjudicator != null, "vehicle scene has an impact adjudicator")

	_expect(
		driver != null and driver.attack == attack,
		"driver.attack resolves - without it the attack button does nothing"
	)
	_expect(driver != null and driver.vehicle == car, "driver.vehicle resolves")
	_expect(attack != null and attack.vehicle == car, "attack.vehicle resolves")
	_expect(
		combat != null and combat.attack == attack,
		"combat.attack resolves - without it knockback cannot interrupt a swing"
	)
	_expect(combat != null and combat.vehicle == car, "combat.vehicle resolves")
	_expect(
		adjudicator != null and adjudicator.vehicle == car, "adjudicator.vehicle resolves"
	)
	_expect(
		attack != null and attack.tuning != null and attack.tuning.light != null,
		"attack tuning resource and its light move are assigned"
	)
	# The momentum node must NOT be wired to the attack: the swat deliberately
	# grants no momentum, unlike the dash it replaced.
	var momentum_node: VehicleMomentum = null
	for child in car.get_children():
		if child is VehicleMomentum:
			momentum_node = child
	_expect(momentum_node != null, "vehicle scene has a momentum node")

	# End to end: press the attack button and confirm the car swings.
	if driver != null and attack != null:
		driver.device = null
		_expect(not attack.is_active(), "attack starts inactive")
		attack.set_attack_input_pressed(true)
		attack._physics_process(TICK)
		_expect(
			attack.is_active(),
			"pressing the attack button starts a swing on the very next tick"
		)
		attack.abort_to_ready()

	car.queue_free()


## The one that actually matters: does the shipping match scene frame its own
## arena? Read from the scene's own values so retuning either one is caught.
## Instantiated but never added to the tree - it must not build arena geometry
## on top of the cars the other checks are using.
func _check_match_scene_framing() -> void:
	var scene := load("res://scenes/arena_match.tscn") as PackedScene
	var root := scene.instantiate()

	var arena := root.get_node("Arena") as CircularArena
	var rig := root.get_node("CameraRig") as VehicleCameraRig
	if arena == null or rig == null:
		_expect(false, "match scene exposes an Arena and a CameraRig")
		root.free()
		return

	_expect(rig.tuning.center_bias >= 0.999, "match camera is fully anchored to the arena")
	_expect(
		rig.tuning.base_pitch_deg <= -60.0,
		"match camera looks steeply down on the arena (%.0f deg)" % rig.tuning.base_pitch_deg
	)
	_expect(rig.tuning.fit_ground_radius > 0.0, "match camera uses fitted framing")

	var height := rig._fitted_arm_length() * sin(deg_to_rad(absf(rig.tuning.base_pitch_deg)))
	var half_view := height * tan(deg_to_rad(rig.tuning.base_fov * 0.5))
	_expect(
		half_view >= arena.radius,
		"the whole arena fits in frame (%.1f m view vs %.1f m arena)"
		% [half_view, arena.radius]
	)
	_record("match view half-height", half_view, "m", arena.radius * 1.15, 0.1)

	root.free()


func _check_camera_framing() -> void:
	var rig := VehicleCameraRig.new()
	var camera := Camera3D.new()
	camera.name = "Camera3D"
	rig.add_child(camera)
	rig.tuning = CameraTuning.new()
	rig.tuning.base_pitch_deg = -85.0
	rig.tuning.base_fov = 90.0
	rig.tuning.fit_ground_radius = 30.0
	rig.tuning.center_bias = 1.0
	rig.center_anchor = _arena
	add_child(rig)

	# Arm length must put the requested ground radius inside the vertical FOV.
	var arm := rig._fitted_arm_length()
	var height := arm * sin(deg_to_rad(85.0))
	var half_view := height * tan(deg_to_rad(45.0))
	_record("fitted camera arm length", arm, "m", 30.0 / sin(deg_to_rad(85.0)), 0.01)
	_expect(
		half_view >= rig.tuning.fit_ground_radius - 0.01,
		"the fitted arm covers the requested ground radius (%.1f m vs %.1f m)"
		% [half_view, rig.tuning.fit_ground_radius]
	)
	_check_match_scene_framing()

	# Fully anchored: the shot holds the arena centre no matter where cars are.
	_reset()
	_vehicle.global_position = _arena.global_position + Vector3(20.0, 0.35, 0.0)
	rig.set_targets([_vehicle] as Array[ArcadeVehicle])
	var focus := rig._focus_point()
	_expect(
		focus.distance_to(_arena.global_position) < 0.01,
		"center_bias 1 locks focus to the arena (%.2f m off)"
		% focus.distance_to(_arena.global_position)
	)

	# And with the anchor off it goes back to following the car.
	rig.tuning.center_bias = 0.0
	focus = rig._focus_point()
	_expect(
		focus.distance_to(_vehicle.global_position) < 0.01,
		"center_bias 0 follows the car again"
	)

	# Shake: trauma accumulates, is squared on the way out, and decays to rest.
	_expect(rig._shake_offset().is_zero_approx(), "no shake while trauma is zero")
	rig.add_trauma(1.0)
	_expect(is_equal_approx(rig.trauma, 1.0), "trauma accumulates up to 1")
	rig._shake_time = 3.0
	var full := rig._shake_offset().length()
	rig.trauma = 0.5
	var half := rig._shake_offset().length()
	_expect(
		full > 0.0 and half < full * 0.3,
		"shake is squared, so half the trauma is far less than half the shake (%.3f vs %.3f)"
		% [half, full]
	)
	rig.trauma = 1.0
	var decay_ticks := 0
	while rig.trauma > 0.0 and decay_ticks < 600:
		rig._update_shake(TICK)
		decay_ticks += 1
	_record(
		"trauma decay time", float(decay_ticks) * TICK, "s", 1.0 / rig.tuning.trauma_decay, 0.05
	)

	rig.queue_free()


## Charging must visibly build: the wiggle speeds up and the deformation deepens
## the closer the dash gets to firing.
func _check_charge_feel() -> void:
	var scene := load("res://scenes/vehicle.tscn") as PackedScene
	var car := scene.instantiate() as ArcadeVehicle
	add_child(car)
	car.global_position = Vector3(0.0, 0.35, -4500.0)

	var feel: VehicleFeel = null
	var attack: VehicleAttack = null
	for child in car.get_children():
		if child is VehicleFeel:
			feel = child
		elif child is VehicleAttack:
			attack = child
	if feel == null or attack == null:
		_expect(false, "vehicle scene exposes feel and attack for the charge check")
		car.queue_free()
		return

	feel.tuning = feel.tuning.duplicate()
	feel.tuning.enable_engine_vibration = false
	feel.tuning.enable_acceleration_deform = false

	# The charge layer is driven by the hold toward the HEAVY, so it needs a heavy
	# configured to read anything at all. With none, hold_alpha is pinned to 0 --
	# which is itself the first thing worth checking, since the light swat must
	# not wiggle.
	attack.tuning = attack.tuning.duplicate()
	attack.tuning.heavy = null
	attack.set_attack_input_pressed(true)
	attack._press_seconds = 10.0
	var no_heavy: Dictionary = feel._charge_swing()
	_expect(
		is_zero_approx(no_heavy["yaw"]) and no_heavy["offset"].is_zero_approx(),
		"no charge wiggle when there is no heavy to hold toward"
	)

	var heavy := AttackMove.new()
	attack.tuning.heavy = heavy

	# Button up: no wiggle.
	attack.set_attack_input_pressed(false)
	var idle: Dictionary = feel._charge_swing()
	_expect(
		is_zero_approx(idle["yaw"]) and idle["offset"].is_zero_approx(),
		"no charge wiggle while the button is up"
	)

	# Early hold versus full hold: both the rate and the throw must grow.
	attack.set_attack_input_pressed(true)
	attack._press_seconds = attack.tuning.hold_seconds_for_heavy * 0.1
	feel._charge_phase = 0.0
	feel._charge_anticipation(0.25)
	var early_phase := feel._charge_phase

	attack._press_seconds = attack.tuning.hold_seconds_for_heavy
	feel._charge_phase = 0.0
	feel._charge_anticipation(0.25)
	var late_phase := feel._charge_phase
	_expect(
		late_phase > early_phase * 2.0,
		"the wiggle speeds up as the hold fills (%.2f -> %.2f rad)" % [early_phase, late_phase]
	)

	# Peak swing magnitude across a full wiggle cycle, low hold vs full hold.
	var early_swing := _peak_swing(feel, attack, 0.15)
	var late_swing := _peak_swing(feel, attack, 1.0)
	_expect(
		late_swing > early_swing * 2.0,
		"the tail swings wider as the hold fills (%.4f -> %.4f m)"
		% [early_swing, late_swing]
	)

	# And the anticipation squash compresses the length axis.
	attack._press_seconds = attack.tuning.hold_seconds_for_heavy
	feel._charge_phase = 0.0
	var squash: Vector3 = feel._charge_anticipation(0.0)
	_expect(
		squash.z < 0.0 and squash.x > 0.0,
		"holding compresses the length and widens the body (%v)" % squash
	)

	attack.set_attack_input_pressed(false)
	car.queue_free()


func _peak_swing(feel: VehicleFeel, attack: VehicleAttack, alpha: float) -> float:
	attack._press_seconds = attack.tuning.hold_seconds_for_heavy * alpha
	feel._charge_phase = 0.0
	var peak := 0.0
	for i in 120:
		feel._charge_anticipation(TICK)
		peak = maxf(peak, absf(float(feel._charge_swing()["offset"].x)))
	return peak


## The ribbon is a momentum readout, not a slide readout: low momentum lays
## nothing down even mid-slide, and mid or high always lays one down even in a
## straight line. It has to agree with the outline or the two would contradict.
func _check_drift_trail() -> void:
	var trail := DriftTrail.new()
	trail.vehicle = _vehicle
	trail.tuning = load("res://resources/tuning/drift_trail_default.tres")
	var momentum := VehicleMomentum.new()
	momentum.vehicle = _vehicle
	momentum.tuning = load("res://resources/tuning/momentum_default.tres")
	_vehicle.add_child(momentum)
	trail.momentum = momentum
	_vehicle.add_child(trail)

	_reset()
	momentum.tier = MomentumTier.Value.LOW
	_expect(is_zero_approx(trail.emission_strength()), "a parked car lays no trail")

	# Low momentum lays nothing down even in a full slide.
	_drive(3.0, 1.0, 0.0, Vector3.FORWARD)
	_vehicle.rotation.y = PI * 0.5
	momentum.tier = MomentumTier.Value.LOW
	_expect(
		trail.slip_ratio() > 0.5 and is_zero_approx(trail.emission_strength()),
		"low momentum lays no trail even while sliding hard (slip %.2f)" % trail.slip_ratio()
	)

	# Mid momentum lays one down even driving dead straight.
	_reset()
	_drive(3.0, 1.0, 0.0, Vector3.FORWARD)
	momentum.tier = MomentumTier.Value.MID
	_expect(
		is_zero_approx(trail.slip_ratio()) and trail.emission_strength() > 0.0,
		"mid momentum lays a trail with no slide at all (%.2f)" % trail.emission_strength()
	)

	# High is stronger than mid at the same slip.
	var mid_strength := trail.emission_strength()
	momentum.tier = MomentumTier.Value.HIGH
	_expect(
		trail.emission_strength() > mid_strength,
		"high momentum lays a stronger trail than mid (%.2f vs %.2f)"
		% [trail.emission_strength(), mid_strength]
	)

	# Sliding still widens the ribbon within a tier.
	_vehicle.rotation.y = PI * 0.5
	_expect(
		trail.emission_strength() >= mid_strength,
		"sliding does not weaken the ribbon"
	)
	momentum.tier = MomentumTier.Value.HIGH

	# Samples accumulate along the slide, then age out once it stops.
	for i in 40:
		_vehicle._physics_process(TICK)
		trail._process(TICK)
	var laid := trail._left.size()
	_expect(laid > 0, "the slide laid down %d ribbon segments" % laid)

	_reset()
	momentum.tier = MomentumTier.Value.LOW
	for i in int(ceil(trail.tuning.lifetime / TICK)) + 10:
		trail._process(TICK)
	_expect(
		trail._left.is_empty() and trail._right.is_empty(),
		"ribbon segments age out after their lifetime"
	)

	trail.queue_free()
	momentum.queue_free()


func _check_shockwave_mesh() -> void:
	var mesh := ImpactVfx.spiky_ring_mesh(12, 0.62, 1.0, 0.74)
	_expect(mesh.get_surface_count() == 1, "the shockwave ring builds one surface")

	var vertices: PackedVector3Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	# 12 spikes -> 24 segments -> 2 triangles each -> 6 verts per segment.
	_record("ring vertex count", float(vertices.size()), "", 24.0 * 6.0, 0.001)

	var shortest := INF
	var longest := 0.0
	var flat := true
	for vertex in vertices:
		var radius := Vector2(vertex.x, vertex.z).length()
		shortest = minf(shortest, radius)
		longest = maxf(longest, radius)
		if absf(vertex.y) > 0.0001:
			flat = false
	_expect(flat, "the ring is flat on the ground plane")
	_expect(
		longest > 0.99 and shortest < 0.63,
		"the ring spans inner rim to spike tip (%.2f to %.2f)" % [shortest, longest]
	)
	# A plain torus would have a single outer radius; alternating radii is what
	# makes the silhouette spiky rather than round.
	var outer_radii := {}
	for vertex in vertices:
		var radius := Vector2(vertex.x, vertex.z).length()
		if radius > 0.7:
			outer_radii[snappedf(radius, 0.01)] = true
	_expect(
		outer_radii.size() >= 2,
		"the outer edge alternates between spike and notch radii (%d distinct)"
		% outer_radii.size()
	)


## Momentum is the contest rule, so it has to be both correct and stable — a
## flickering tier would make the outline strobe and the rule feel arbitrary.
func _check_momentum() -> void:
	var momentum := VehicleMomentum.new()
	momentum.vehicle = _vehicle
	momentum.tuning = load("res://resources/tuning/momentum_default.tres").duplicate()
	_vehicle.add_child(momentum)
	var tuning: MomentumTuning = momentum.tuning

	# Speed picks the base tier.
	for case in [
		{"speed": 2.0, "tier": MomentumTier.Value.LOW, "name": "crawling"},
		{"speed": 13.0, "tier": MomentumTier.Value.MID, "name": "cruising"},
		{"speed": 21.0, "tier": MomentumTier.Value.HIGH, "name": "flat out"},
	]:
		_reset()
		momentum.tier = MomentumTier.Value.LOW
		momentum._time_in_tier = 10.0
		_vehicle.velocity = Vector3(0.0, 0.0, -float(case["speed"]))
		_settle_momentum(momentum, 20)
		_expect(
			momentum.tier == case["tier"],
			"%s (%.0f m/s) reads %s, got %s"
			% [
				case["name"],
				case["speed"],
				MomentumTier.name_of(case["tier"]),
				MomentumTier.name_of(momentum.tier),
			]
		)

	# Hysteresis: dipping just under the gate must not drop the tier, or the
	# outline strobes whenever speed hovers on a boundary.
	_reset()
	_vehicle.velocity = Vector3(0.0, 0.0, -21.0)
	_settle_momentum(momentum, 30)
	_expect(momentum.tier == MomentumTier.Value.HIGH, "reached high before the dip test")
	_vehicle.velocity = Vector3(0.0, 0.0, -(tuning.high_speed - tuning.tier_drop_margin * 0.5))
	_settle_momentum(momentum, 30)
	_expect(
		momentum.tier == MomentumTier.Value.HIGH,
		"a dip inside the drop margin holds the tier (%s)" % MomentumTier.name_of(momentum.tier)
	)
	# Falling clear of the margin does drop it.
	_vehicle.velocity = Vector3(0.0, 0.0, -(tuning.high_speed - tuning.tier_drop_margin * 2.0))
	_settle_momentum(momentum, 30)
	_expect(
		momentum.tier == MomentumTier.Value.MID,
		"falling clear of the margin drops the tier (%s)" % MomentumTier.name_of(momentum.tier)
	)

	# A real slide is worth a tier. Note this uses slip, not is_drifting, which
	# is true by default and so would promote everyone permanently.
	_reset()
	_vehicle.velocity = Vector3(0.0, 0.0, -4.0)
	_settle_momentum(momentum, 30)
	var without_slip := momentum.tier
	_vehicle.rotation.y = PI * 0.5
	_vehicle.velocity = Vector3(0.0, 0.0, -12.0)
	_settle_momentum(momentum, 30)
	_expect(
		momentum.slip() >= tuning.slip_for_bump and momentum.tier > without_slip,
		"a genuine slide raises the tier (%s -> %s, slip %.1f)"
		% [
			MomentumTier.name_of(without_slip),
			MomentumTier.name_of(momentum.tier),
			momentum.slip(),
		]
	)

	# Nothing forces the top tier any more. The brake-dash used to; the light
	# attack that replaced it deliberately grants no momentum, so a parked car
	# swinging must stay at LOW -- otherwise a stationary player would be as
	# dangerous to collide with as one at full speed.
	_reset()
	var attack := _make_attack()
	_vehicle.velocity = Vector3.ZERO
	momentum.tier = MomentumTier.Value.LOW
	momentum._time_in_tier = 10.0
	_step_attack_once(attack, true)
	_settle_momentum(momentum, 20)
	_expect(
		momentum.tier == MomentumTier.Value.LOW,
		"swinging from a standstill grants no momentum (%s)"
		% MomentumTier.name_of(momentum.tier)
	)
	attack.abort_to_ready()
	attack.queue_free()

	momentum.queue_free()


func _settle_momentum(momentum: VehicleMomentum, ticks: int) -> void:
	for i in ticks:
		momentum._physics_process(TICK)


## The contest itself: order-independent, decided by momentum, winner clean.
func _check_contest() -> void:
	var scene := load("res://scenes/vehicle.tscn") as PackedScene
	var a := scene.instantiate() as ArcadeVehicle
	var b := scene.instantiate() as ArcadeVehicle
	add_child(a)
	add_child(b)
	a.name = "ContestA"
	b.name = "ContestB"
	a.global_position = Vector3(0.0, 0.35, -6800.0)
	b.global_position = Vector3(0.0, 0.35, -6797.0)

	var combat_a := VehicleCombat.find_for(a)
	var combat_b := VehicleCombat.find_for(b)
	var momentum_a := ClashArbiter.momentum_for(a)
	var momentum_b := ClashArbiter.momentum_for(b)
	_expect(
		combat_a != null and momentum_a != null,
		"the vehicle scene carries combat and momentum nodes"
	)
	if combat_a == null or combat_b == null or momentum_a == null or momentum_b == null:
		a.queue_free()
		b.queue_free()
		return

	# Closing head-on at 10 m/s each: 20 m/s of closing speed either way round.
	var closing_setup := func() -> void:
		a.velocity = Vector3(0.0, 0.0, 10.0)
		b.velocity = Vector3(0.0, 0.0, -10.0)
		# revive, not a health assignment: it also clears a knockback left running
		# by the previous sub-case, which is what these now assert on.
		combat_a.revive()
		combat_b.revive()
		ClashArbiter._pair_cooldowns.clear()
		ClashArbiter._resolved_this_frame.clear()
		ClashArbiter._snapshot.clear()
		ClashArbiter._tier_snapshot.clear()
		ClashArbiter._slip_snapshot.clear()
		ClashArbiter._pending.clear()

	# A contact is only queued when reported. Applying it mid-frame moved the hit
	# car that frame only if it had not moved yet -- a player-number bias -- so
	# every contest lands together at the top of the next frame instead.
	closing_setup.call()
	momentum_a.tier = MomentumTier.Value.HIGH
	momentum_b.tier = MomentumTier.Value.LOW
	ClashArbiter.report(a, b, Vector3.BACK, a.global_position)
	_expect(
		not combat_b.is_knocked_back(),
		"a reported contact is not applied mid-frame"
	)
	ClashArbiter.resolve_pending()
	_expect(combat_b.is_knocked_back(), "it is applied when the pending contests resolve")

	# The tier the contest is settled on is the one snapshotted at frame start,
	# not whatever a momentum node that already ran this frame changed it to.
	closing_setup.call()
	ClashArbiter._tier_snapshot[a.get_instance_id()] = MomentumTier.Value.LOW
	ClashArbiter._tier_snapshot[b.get_instance_id()] = MomentumTier.Value.HIGH
	momentum_a.tier = MomentumTier.Value.HIGH
	momentum_b.tier = MomentumTier.Value.LOW
	ClashArbiter.report(a, b, Vector3.BACK, a.global_position)
	ClashArbiter.resolve_pending()
	_expect(
		combat_a.is_knocked_back() and not combat_b.is_knocked_back(),
		"the contest uses the frame-start tiers, not ones changed mid-frame"
	)

	# Higher momentum plows through: it is handed no reactions at all, while the
	# loser is shoved and spun. With collision damage gone that is the whole of
	# what a contest decides, so it is read off knockback rather than health.
	closing_setup.call()
	momentum_a.tier = MomentumTier.Value.HIGH
	momentum_b.tier = MomentumTier.Value.LOW
	ClashArbiter.report(a, b, Vector3.BACK, a.global_position)
	ClashArbiter.resolve_pending()
	_expect(not combat_a.is_knocked_back(), "the higher-momentum car is not shoved")
	_expect(combat_b.is_knocked_back(), "the lower-momentum car is shoved")
	_expect(
		is_equal_approx(combat_b.health, combat_b.tuning.max_health),
		"a 20 m/s head-on takes no health (%.1f lost)"
		% (combat_b.tuning.max_health - combat_b.health)
	)
	var loser_knockback := combat_b.knockback_remaining

	# Reversing who reports the contact must change nothing.
	closing_setup.call()
	ClashArbiter.report(b, a, Vector3.BACK, a.global_position)
	ClashArbiter.resolve_pending()
	_expect(
		not combat_a.is_knocked_back() and combat_b.is_knocked_back(),
		"the same car loses when the loser reports the contact"
	)
	_record(
		"loser knockback, contact reported by the other car",
		combat_b.knockback_remaining, "s", loser_knockback, 0.001
	)

	# Equal momentum is a clash: both are shoved, neither is spared.
	closing_setup.call()
	momentum_b.tier = MomentumTier.Value.HIGH
	ClashArbiter.report(a, b, Vector3.BACK, a.global_position)
	ClashArbiter.resolve_pending()
	_expect(
		combat_a.is_knocked_back() and combat_b.is_knocked_back(),
		"an equal-momentum clash shoves both cars"
	)
	_record(
		"clash knockback symmetry", combat_a.knockback_remaining, "s",
		combat_b.knockback_remaining, 0.001
	)

	# One resolution per pair per frame, however many times it is reported.
	closing_setup.call()
	var resolutions := [0]
	var count_resolution := func(
		_first: ArcadeVehicle,
		_second: ArcadeVehicle,
		_winner: ArcadeVehicle,
		_outcome: ClashArbiter.Outcome,
		_closing: float,
		_at: Vector3
	) -> void:
		resolutions[0] += 1
	ClashArbiter.contest_resolved.connect(count_resolution)
	ClashArbiter.report(a, b, Vector3.BACK, a.global_position)
	ClashArbiter.report(b, a, Vector3.BACK, a.global_position)
	ClashArbiter.report(a, b, Vector3.BACK, a.global_position)
	ClashArbiter.resolve_pending()
	ClashArbiter.contest_resolved.disconnect(count_resolution)
	_expect(
		resolutions[0] == 1,
		"repeat reports in the same frame resolve the pair only once (%d)"
		% resolutions[0]
	)

	ClashArbiter._pair_cooldowns.clear()
	a.queue_free()
	b.queue_free()


func _check_hit_stop() -> void:
	HitStop.cancel()
	_expect(not HitStop.is_active(), "hit stop starts idle")
	_expect(is_equal_approx(Engine.time_scale, 1.0), "time scale starts at 1")

	# Merging: the strongest freeze and the longest slow survive, so four cars
	# colliding in one frame cannot cancel each other out.
	HitStop.request(0.05, 0.1, 0.4)
	HitStop.request(0.02, 0.3, 0.3)
	_record("merged freeze", HitStop.freeze_remaining, "s", 0.05, 0.001)
	_record("merged slow", HitStop.slow_remaining, "s", 0.3, 0.001)
	_expect(
		HitStop.slow_scale <= 0.3 + 0.001,
		"the deepest requested slow scale wins (%.2f)" % HitStop.slow_scale
	)
	_expect(HitStop.is_active(), "hit stop reports active")

	HitStop.cancel()
	_expect(
		not HitStop.is_active() and is_equal_approx(Engine.time_scale, 1.0),
		"cancel restores full speed"
	)


## Exercises the real FX path end to end: a scored hit must freeze time, shake
## the shot and spawn visuals. Headless has no renderer, but the nodes and their
## tweens are still built, so this catches construction errors.
func _check_impact_fx() -> void:
	HitStop.cancel()

	var rig := VehicleCameraRig.new()
	var camera := Camera3D.new()
	camera.name = "Camera3D"
	rig.add_child(camera)
	rig.tuning = CameraTuning.new()
	add_child(rig)

	var adjudicator := ImpactAdjudicator.new()
	adjudicator.vehicle = _vehicle
	adjudicator.tuning = load("res://resources/tuning/impact_default.tres")
	_vehicle.add_child(adjudicator)

	# Built before the fx nodes: ImpactFx auto-finds its attack in _ready, and
	# _make_attack also clears any a previous check left behind.
	var attack := _make_attack()
	var target_attack := VehicleAttack.new()
	target_attack.vehicle = _target
	target_attack.tuning = load("res://resources/tuning/attack_default.tres")
	_target.add_child(target_attack)

	var fx := ImpactFx.new()
	fx.vehicle = _vehicle
	fx.adjudicator = adjudicator
	fx.tuning = load("res://resources/tuning/impact_fx_default.tres").duplicate()
	_vehicle.add_child(fx)

	# The car that took the swat has to deform on its own mesh, which means its
	# own ImpactFx -- the attacker reaches across to it.
	var target_fx := ImpactFx.new()
	target_fx.vehicle = _target
	target_fx.tuning = fx.tuning
	_target.add_child(target_fx)

	# Car-on-car effects come off the contest signal now, not impact_dealt: the
	# arbiter re-emits impact_dealt for the debug readout, and handling both
	# would fire hit stop, shake and VFX twice for one crash.
	var before := get_child_count()
	ClashArbiter.contest_resolved.emit(
		_vehicle,
		_target,
		_vehicle,
		ClashArbiter.Outcome.DECIDED,
		20.0,
		Vector3(0.0, 0.35, -100.0)
	)

	_record("heavy hit freeze", HitStop.freeze_remaining, "s", fx.tuning.heavy_freeze, 0.001)
	_record("heavy hit slow", HitStop.slow_remaining, "s", fx.tuning.heavy_slow, 0.001)
	_expect(
		is_equal_approx(rig.trauma, fx.tuning.heavy_trauma),
		"a heavy hit shakes the camera (trauma %.2f)" % rig.trauma
	)
	_expect(
		get_child_count() > before,
		"a heavy hit spawns visual effects (%d new nodes)" % (get_child_count() - before)
	)

	# Everything below runs with the car-collision switches off, so each swat,
	# draw and wall expectation also proves those switches leave them alone.
	fx.tuning.collision_vfx = false
	fx.tuning.collision_hit_stop = false
	fx.tuning.collision_screen_shake = false

	# A landed swat reads like a hit. Announced only on the attacker, so one
	# emphasis is dosed without a once-per-event guard.
	HitStop.cancel()
	rig.trauma = 0.0
	var contact := Vector3(0.0, 0.35, -100.0)
	var swat := ImpactEvent.new()
	swat.attacker = _vehicle
	swat.target = _target
	swat.tier = ImpactTier.Value.LIGHT
	swat.position = contact
	before = get_child_count()
	var glints_before := _clank_glints()
	attack.swing_connected.emit(swat)
	_expect(
		_clank_glints() == glints_before,
		"a landed swat does not clank -- that is reserved for a draw"
	)
	_record(
		"swat freeze",
		HitStop.freeze_remaining,
		"s",
		fx.tuning.light_freeze * fx.tuning.swing_emphasis_scale,
		0.001
	)
	_expect(
		is_equal_approx(rig.trauma, fx.tuning.light_trauma * fx.tuning.swing_emphasis_scale),
		"a landed swat shakes the camera (trauma %.2f)" % rig.trauma
	)
	_expect(
		get_child_count() > before,
		"a landed swat spawns visual effects (%d new nodes)" % (get_child_count() - before)
	)

	# A draw has its own beat: a longer freeze than the swat, a clank glint, and
	# this car's slash held where it met the other one.
	HitStop.cancel()
	rig.trauma = 0.0
	var slash := SwingArc.spawn(
		self, _vehicle, Vector3.FORWARD, attack.tuning.light, 0.15, 1.0, fx.color, fx.tuning
	)
	slash.elapsed = 0.04
	var progress_at_draw := slash.sweep_progress()
	before = get_child_count()
	glints_before = _clank_glints()
	attack.swing_clashed.emit(_target, contact)
	_record("draw freeze", HitStop.freeze_remaining, "s", fx.tuning.clash_freeze, 0.001)
	_expect(
		fx.tuning.clash_freeze > fx.tuning.light_freeze * fx.tuning.swing_emphasis_scale,
		"a draw freezes longer than a landed swat"
	)
	_expect(_clank_glints() == glints_before + 1, "a draw spawns its clank glint")
	slash._process(0.05)
	_record(
		"slash progress after a draw", slash.sweep_progress(), "", progress_at_draw, 0.001
	)
	slash.free()
	_expect(
		rig.trauma > fx.tuning.light_trauma,
		"a clash shakes harder than a landed swat (%.2f)" % rig.trauma
	)
	_expect(
		get_child_count() > before,
		"a clash spawns visual effects (%d new nodes)" % (get_child_count() - before)
	)

	# swing_clashed fires on both cars, so the global beat has to be dosed once.
	# The higher instance id stands down, which is _target here because _vehicle
	# was built first.
	HitStop.cancel()
	rig.trauma = 0.0
	target_attack.swing_clashed.emit(_vehicle, contact)
	_expect(
		not HitStop.is_active(),
		"the second car in a clash does not freeze time again"
	)
	_expect(
		is_zero_approx(rig.trauma),
		"the second car in a clash does not shake the camera again (%.2f)" % rig.trauma
	)

	# A wall scrape must shake a little but never freeze the match.
	HitStop.cancel()
	rig.trauma = 0.0
	var wall_hit := VehicleCollisionEvent.new()
	wall_hit.target_is_vehicle = false
	wall_hit.normal_impact_speed = 12.0
	wall_hit.position = Vector3(0.0, 0.35, -100.0)
	_vehicle.blocking_collision.emit(wall_hit)
	_expect(not HitStop.is_active(), "a wall scrape never freezes time")
	_expect(rig.trauma > 0.0, "a wall scrape still shakes a little (%.2f)" % rig.trauma)
	_expect(
		rig.trauma < fx.tuning.heavy_trauma,
		"a wall scrape shakes less than a scored hit"
	)

	HitStop.cancel()
	# freed rather than queued: the suite runs inside one frame, and a lingering
	# ImpactFx or VehicleAttack still answers the static find_for lookups.
	target_fx.free()
	target_attack.free()
	fx.free()
	attack.free()
	adjudicator.queue_free()
	rig.queue_free()


## The car-collision switches mute a crash completely -- shockwave, sparks,
## freeze, shake and both cars' squash -- while a wall hit keeps its own. Built
## from the real vehicle scene so the Feel and ImpactFx wiring is the shipped one.
## (The swat and draw staying untouched is covered in _check_impact_fx.)
func _check_collision_fx_toggles() -> void:
	HitStop.cancel()

	var rig := VehicleCameraRig.new()
	var camera := Camera3D.new()
	camera.name = "Camera3D"
	rig.add_child(camera)
	rig.tuning = CameraTuning.new()
	add_child(rig)

	var scene := load("res://scenes/vehicle.tscn") as PackedScene
	var cars: Array[ArcadeVehicle] = []
	var feels: Array[VehicleFeel] = []
	# Duplicated because the .tres files are shared by every car in the suite.
	var feel_tuning: FeelTuning = null
	var fx_tuning: ImpactFxTuning = null
	for i in 2:
		var car := scene.instantiate() as ArcadeVehicle
		add_child(car)
		car.global_position = Vector3(float(i) * 3.0, 0.35, -5000.0)
		cars.append(car)
		for child in car.get_children():
			if child is VehicleFeel:
				if feel_tuning == null:
					feel_tuning = (child as VehicleFeel).tuning.duplicate()
					feel_tuning.enable_engine_vibration = false
				(child as VehicleFeel).tuning = feel_tuning
				feels.append(child)
			elif child is ImpactFx:
				if fx_tuning == null:
					fx_tuning = (child as ImpactFx).tuning.duplicate()
				(child as ImpactFx).tuning = fx_tuning
	_expect(feels.size() == 2 and fx_tuning != null, "vehicle scene has Feel and ImpactFx")
	if feels.size() != 2 or fx_tuning == null:
		for car in cars:
			car.free()
		rig.queue_free()
		return

	var contact := Vector3(1.5, 0.35, -5000.0)
	var crash := func() -> void:
		HitStop.cancel()
		rig.trauma = 0.0
		for feel in feels:
			feel._impact_elapsed = -1.0
			feel._impact_strength = 0.0
		ClashArbiter.contest_resolved.emit(
			cars[0], cars[1], cars[0], ClashArbiter.Outcome.DECIDED, 20.0, contact
		)
	var pulsing := func(feel: VehicleFeel) -> bool:
		return feel._impact_elapsed >= 0.0

	fx_tuning.collision_vfx = false
	fx_tuning.collision_hit_stop = false
	fx_tuning.collision_screen_shake = false
	feel_tuning.pulse_on_car_collisions = false

	var before := get_child_count()
	crash.call()
	_expect(not HitStop.is_active(), "collision hit stop off: a crash does not freeze time")
	_expect(
		is_zero_approx(rig.trauma),
		"collision shake off: a crash does not shake the camera (%.2f)" % rig.trauma
	)
	_expect(
		get_child_count() == before,
		"collision vfx off: a crash spawns no shockwave or sparks (%d new nodes)"
		% (get_child_count() - before)
	)
	_expect(
		not pulsing.call(feels[0]) and not pulsing.call(feels[1]),
		"collision pulse off: neither car squashes from the contest"
	)

	# The raw blocking collision reaches Feel separately from the contest.
	var bump := VehicleCollisionEvent.new()
	bump.target_is_vehicle = true
	bump.normal_impact_speed = 12.0
	bump.normal = Vector3.BACK
	bump.position = contact
	cars[0].blocking_collision.emit(bump)
	_expect(
		not pulsing.call(feels[0]),
		"collision pulse off: the raw car bump does not squash the body either"
	)

	# Walls are not crashes: they keep their squash, shake and sparks.
	rig.trauma = 0.0
	before = get_child_count()
	var wall := VehicleCollisionEvent.new()
	wall.target_is_vehicle = false
	wall.normal_impact_speed = 12.0
	wall.normal = Vector3.BACK
	wall.position = contact
	cars[0].blocking_collision.emit(wall)
	_expect(pulsing.call(feels[0]), "a wall hit still squashes with the collision pulse off")
	_expect(rig.trauma > 0.0, "a wall hit still shakes with collision shake off")
	_expect(get_child_count() > before, "a wall hit still sparks with collision vfx off")

	# And back on, the same crash gets the full treatment again.
	fx_tuning.collision_vfx = true
	fx_tuning.collision_hit_stop = true
	fx_tuning.collision_screen_shake = true
	feel_tuning.pulse_on_car_collisions = true
	before = get_child_count()
	crash.call()
	_expect(HitStop.is_active(), "collision hit stop on: a crash freezes time")
	_expect(rig.trauma > 0.0, "collision shake on: a crash shakes the camera")
	_expect(get_child_count() > before, "collision vfx on: a crash spawns its shockwave")
	_expect(
		pulsing.call(feels[0]) and pulsing.call(feels[1]),
		"collision pulse on: both cars squash from the contest"
	)

	HitStop.cancel()
	for car in cars:
		car.free()
	rig.queue_free()


## The handling presets have to be genuinely different, ordered, and applied to
## every car — comparing feel is meaningless if the two sides of a fight are on
## different numbers.
func _check_handling_presets() -> void:
	var switcher := TuningPresetSwitcher.new()
	switcher.show_label = false
	add_child(switcher)

	_expect(
		switcher.presets.size() == TuningPresetSwitcher.DEFAULT_PRESET_PATHS.size(),
		"every default preset loads (%d of %d)"
		% [switcher.presets.size(), TuningPresetSwitcher.DEFAULT_PRESET_PATHS.size()]
	)
	if switcher.presets.is_empty():
		switcher.queue_free()
		return

	# Ordered from snappiest to heaviest, and every step is a real change.
	var previous := INF
	var all_named := true
	for preset in switcher.presets:
		_expect(
			preset.forward_acceleration < previous,
			"preset '%s' accelerates slower than the one before (%.0f)"
			% [preset.preset_name, preset.forward_acceleration]
		)
		previous = preset.forward_acceleration
		if preset.preset_name.is_empty():
			all_named = false
		# Top speed is held constant on purpose: the only variable under test is
		# how long the car takes to get there.
		_expect(
			is_equal_approx(preset.max_forward_speed, 22.0),
			"preset '%s' keeps top speed at 22 m/s" % preset.preset_name
		)
	_expect(all_named, "every preset carries a name for the on-screen readout")

	# Applying reaches every car in the group, not just the first.
	var applied: VehicleTuning = switcher.presets[2]
	switcher.apply_preset(2)
	_expect(
		_vehicle.tuning == applied and _target.tuning == applied,
		"applying a preset reaches every car in the match"
	)
	_expect(switcher.active_preset() == applied, "the switcher reports the active preset")

	# Cycling wraps in both directions.
	switcher.apply_preset(0)
	switcher.cycle(-1)
	_expect(
		switcher.active_index == switcher.presets.size() - 1,
		"cycling back from the first preset wraps to the last (%d)" % switcher.active_index
	)
	switcher.cycle(1)
	_expect(switcher.active_index == 0, "cycling forward wraps back to the first")

	# And the presets actually change how the car drives.
	var fast := _time_to_speed(switcher.presets[0], 18.0)
	var slow := _time_to_speed(switcher.presets[switcher.presets.size() - 1], 18.0)
	_record("time to HIGH gate, snappiest preset", fast, "s", 0.32, 0.15)
	_expect(
		slow > fast * 2.0,
		"the heaviest preset takes far longer to reach the HIGH gate (%.2fs vs %.2fs)"
		% [slow, fast]
	)

	# Leave the cars on the shipping tuning for anything that runs after.
	_vehicle.tuning = load("res://resources/tuning/tuning_default.tres")
	_target.tuning = _vehicle.tuning
	switcher.queue_free()


func _time_to_speed(tuning: VehicleTuning, target_speed: float) -> float:
	var previous := _vehicle.tuning
	_vehicle.tuning = tuning
	_reset()
	var elapsed := 0.0
	var guard := 0
	while _vehicle.get_planar_speed() < target_speed and guard < 1200:
		_drive(TICK, 1.0, 0.0, Vector3.FORWARD)
		elapsed += TICK
		guard += 1
	_vehicle.tuning = previous
	return elapsed


## Groundwork for client prediction. Prediction is "rewind to the last confirmed
## state, replay the inputs since". These checks assert the three things that has
## to rest on: input survives serialisation, state round-trips exactly, and a
## replay of the same inputs from the same state lands in the same place.
func _check_prediction_groundwork() -> void:
	# 1. Input survives the wire.
	var input := VehicleInput.make(
		1234, Vector2(-0.4, 0.85), 1.0, 0.25, 0.5, true
	)
	var restored := VehicleInput.from_dict(input.to_dict())
	_expect(
		restored.tick == input.tick and restored.matches(input),
		"VehicleInput survives a dict round-trip (%s)" % restored.describe()
	)
	_expect(
		not restored.matches(VehicleInput.make(1234, Vector2.ZERO, 0.0, 0.0, 0.0, false)),
		"matches() actually distinguishes different input"
	)

	# 2. Vehicle state round-trips exactly.
	_reset()
	_drive(1.5, 1.0, 0.0, Vector3.RIGHT)
	var snapshot := _vehicle.capture_state()
	var expected_position := _vehicle.global_position
	var expected_velocity := _vehicle.velocity
	var expected_yaw := _vehicle.rotation.y

	_drive(1.0, 0.0, 1.0, Vector3.LEFT)
	_vehicle.apply_state(snapshot)
	_expect(
		_vehicle.global_position.is_equal_approx(expected_position)
		and _vehicle.velocity.is_equal_approx(expected_velocity)
		and is_equal_approx(_vehicle.rotation.y, expected_yaw),
		"vehicle capture_state -> mutate -> apply_state restores exactly"
	)

	# 3. Attack state round-trips, including mid-swing.
	var attack := _make_attack()
	_reset()
	# An earlier check leaves this car's combat node mid-shove, and a shoved car
	# cannot start a swing (AttackTuning.lock_during_knockback).
	var leftover_combat := VehicleCombat.find_for(_vehicle)
	if leftover_combat != null:
		leftover_combat.revive()
	_step_attack_once(attack, true)
	_expect(
		attack.state == VehicleAttack.State.STARTUP,
		"attack is mid-swing before the snapshot (%d)" % attack.state
	)
	var attack_snapshot := attack.capture_state()
	var expected_phase := attack.state

	_step_attack(attack, 0.8, false)
	attack.apply_state(attack_snapshot)
	_expect(
		attack.state == expected_phase,
		"attack capture_state -> finish the swing -> apply_state rewinds mid-swing"
	)
	attack.abort_to_ready()
	attack.queue_free()

	# 4. The one that matters: replay determinism. Same state plus same inputs
	# must reproduce the same result, or prediction can never reconcile.
	var scripted: Array[VehicleInput] = []
	for i in 90:
		scripted.append(
			VehicleInput.make(
				i,
				Vector2(sin(float(i) * 0.11), 1.0),
				1.0,
				0.35 if i > 60 else 0.0,
				0.0,
				false
			)
		)

	_reset()
	var start_state := _vehicle.capture_state()
	var first_pass := _replay(scripted)
	_vehicle.apply_state(start_state)
	var second_pass := _replay(scripted)

	_expect(
		first_pass["pos"].is_equal_approx(second_pass["pos"]),
		"replaying the same inputs from the same state lands in the same place (%.4f m apart)"
		% first_pass["pos"].distance_to(second_pass["pos"])
	)
	_expect(
		first_pass["vel"].is_equal_approx(second_pass["vel"])
		and is_equal_approx(first_pass["yaw"], second_pass["yaw"]),
		"replay reproduces velocity and heading too"
	)


## Applies a scripted input sequence through the same path the driver uses.
func _replay(inputs: Array[VehicleInput]) -> Dictionary:
	for input in inputs:
		_vehicle.set_move_intent_from_stick(input.move_stick)
		_vehicle.set_throttle_input(input.throttle)
		_vehicle.set_brake_reverse_input(input.brake)
		_vehicle.set_grip_input(input.grip)
		_vehicle.simulate(TICK)
	return _vehicle.capture_state()


func _check_tuning_panel() -> void:
	# Never point the panel at the shipping resource: a stray save would rewrite
	# the real tuning file.
	var tuning: VehicleTuning = load("res://resources/tuning/tuning_default.tres").duplicate()
	var panel := TuningPanel.new()
	add_child(panel)
	panel.setup(tuning, "Test")

	_expect(panel.dirty_count() == 0, "a freshly built panel has nothing dirty")
	_expect(
		panel._labels.has("max_forward_speed") and panel._labels.has("drift_lateral_friction"),
		"the panel reflects exported properties into rows"
	)
	_expect(
		panel._labels.has("collision_response_mode"),
		"enum properties get a row too"
	)

	# Editing writes straight through to the resource and marks the row dirty.
	panel._on_edited("max_forward_speed", 30.0)
	_expect(
		is_equal_approx(tuning.max_forward_speed, 30.0),
		"editing applies to the resource immediately"
	)
	_expect(panel.dirty_count() == 1, "the edited property is marked dirty")
	var label: RichTextLabel = panel._labels["max_forward_speed"]
	_expect(
		label.text.contains("[b]") and label.text.contains(TuningPanel.DIRTY_COLOR.to_html(false)),
		"a dirty row is bold and recoloured"
	)
	_expect(
		panel.describe_changes().contains("max_forward_speed"),
		"the confirm summary names the changed property"
	)

	# Setting it back by hand clears the dirty mark rather than leaving it stuck.
	panel._on_edited("max_forward_speed", 22.0)
	_expect(
		panel.dirty_count() == 0,
		"returning a value to its baseline clears the dirty mark"
	)

	panel._on_edited("max_forward_speed", 40.0)
	panel._on_edited("linear_drag", 0.9)
	_expect(panel.dirty_count() == 2, "multiple edits accumulate")
	panel.revert()
	_expect(
		panel.dirty_count() == 0
		and is_equal_approx(tuning.max_forward_speed, 22.0)
		and is_equal_approx(tuning.linear_drag, 0.3),
		"revert restores every edited value"
	)

	panel.queue_free()


# ---------------------------------------------------------------------------
# Feel
# ---------------------------------------------------------------------------

## Every easing curve must hit its endpoints and, critically, must not be linear
## anywhere - a linear scale change is exactly what these exist to avoid.
func _check_easing() -> void:
	var curves := {
		"out_cubic": Callable(Easing, "out_cubic"),
		"in_out_cubic": Callable(Easing, "in_out_cubic"),
		"out_back": Callable(Easing, "out_back"),
		"out_elastic": Callable(Easing, "out_elastic"),
	}

	for name in curves:
		var f: Callable = curves[name]
		_expect(
			absf(float(f.call(0.0))) < 0.001 and absf(float(f.call(1.0)) - 1.0) < 0.001,
			"%s runs 0 to 1" % name
		)
		# Compare against the straight line between the endpoints. A linear curve
		# would sit on it the whole way; an eased one departs from it.
		var max_deviation := 0.0
		for i in range(1, 20):
			var t := float(i) / 20.0
			max_deviation = maxf(max_deviation, absf(float(f.call(t)) - t))
		_expect(max_deviation > 0.05, "%s is not linear (max deviation %.3f)" % [name, max_deviation])

	_expect(
		Easing.out_back(0.62) > 1.0, "out_back overshoots past its target for the pop"
	)

	# Pulse envelopes must start and end at rest, and peak in between.
	for pulse_name in ["pulse", "pulse_back"]:
		var f := Callable(Easing, pulse_name)
		_expect(
			absf(float(f.call(0.0))) < 0.001 and absf(float(f.call(1.0))) < 0.001,
			"%s starts and ends at rest" % pulse_name
		)
		var peak := 0.0
		for i in range(1, 100):
			peak = maxf(peak, float(f.call(float(i) / 100.0)))
		_expect(peak >= 0.99, "%s reaches full strength (%.3f)" % [pulse_name, peak])
	_expect(
		Easing.pulse_back(0.12) > 1.0, "pulse_back overshoots on the attack"
	)


func _check_feel() -> void:
	var scene := load("res://scenes/vehicle.tscn") as PackedScene
	var car := scene.instantiate() as ArcadeVehicle
	add_child(car)
	car.global_position = Vector3(0.0, 0.35, -4000.0)

	var visual := car.get_node_or_null("Visual") as Node3D
	var feel: VehicleFeel = null
	for child in car.get_children():
		if child is VehicleFeel:
			feel = child
	_expect(visual != null, "vehicle scene has a Visual root for the meshes")
	_expect(feel != null, "vehicle scene has a feel node")
	_expect(
		feel != null and feel.visual_root == visual,
		"feel.visual_root resolves to the Visual node"
	)
	if feel == null or visual == null:
		car.queue_free()
		return

	# Isolate the one-shot pulses. Engine idle vibration is continuous by design,
	# so with it on the mesh never sits exactly at rest and "settles" is
	# unmeasurable. Duplicated because the .tres is shared between all cars.
	feel.tuning = feel.tuning.duplicate()
	feel.tuning.enable_engine_vibration = false

	# The whole safety property of this layer: it deforms the mesh, never the body.
	var body_transform := car.global_transform
	var body_scale := car.scale
	feel.play_impact(12.0, Vector3.BACK)
	for i in 6:
		feel._process(TICK)
	_expect(
		car.global_transform.is_equal_approx(body_transform) and car.scale.is_equal_approx(body_scale),
		"feel never moves or scales the collision body"
	)
	_expect(
		not visual.scale.is_equal_approx(Vector3.ONE),
		"an impact deforms the visual mesh (scale %v)" % visual.scale
	)

	# The pulse has to come back to rest on its own.
	var settle := int(ceil(feel.tuning.impact_pulse_duration / TICK)) + 60
	for i in settle:
		feel._process(TICK)
	_expect(
		visual.scale.is_equal_approx(Vector3.ONE)
		and visual.position.is_equal_approx(Vector3.ZERO),
		"the impact pulse settles back to rest (scale %v, pos %v)"
		% [visual.scale, visual.position]
	)

	# A harder hit landing mid-pulse restarts it; a weaker one must not stomp it.
	feel.play_impact(12.0, Vector3.BACK)
	feel._process(TICK)
	var strong := feel._impact_strength
	feel.play_impact(2.0, Vector3.BACK)
	_expect(
		is_equal_approx(feel._impact_strength, strong),
		"a weaker hit does not interrupt a stronger pulse"
	)
	feel.play_impact(12.0, Vector3.BACK)
	_expect(is_zero_approx(feel._impact_elapsed), "an equal or harder hit restarts the pulse")

	# Impact direction is stored in local space so the squash follows the body.
	car.rotation.y = PI * 0.5
	feel.play_impact(12.0, Vector3.BACK)
	_expect(
		absf(feel._impact_local_dir.x) > 0.9,
		"a hit from behind a turned car squashes across its local axis (%v)"
		% feel._impact_local_dir
	)

	# The swing pop fires when the cone goes live, and a heavy pops harder than
	# a light.
	var feel_attack := VehicleAttack.new()
	feel_attack.vehicle = car
	feel.attack = feel_attack
	feel_attack.current_kind = VehicleAttack.Kind.HEAVY
	feel._on_attack_state_changed(VehicleAttack.State.ACTIVE, VehicleAttack.State.STARTUP)
	var heavy_strength := feel._swing_strength
	feel_attack.current_kind = VehicleAttack.Kind.LIGHT
	feel._on_attack_state_changed(VehicleAttack.State.ACTIVE, VehicleAttack.State.STARTUP)
	_expect(
		feel._swing_strength < heavy_strength,
		"a light swat pops less than a heavy (%.2f vs %.2f)"
		% [feel._swing_strength, heavy_strength]
	)

	# Startup must NOT pop -- the stretch reads as the swat connecting.
	feel._swing_elapsed = -1.0
	feel._on_attack_state_changed(VehicleAttack.State.STARTUP, VehicleAttack.State.READY)
	_expect(
		feel._swing_elapsed < 0.0,
		"the wind-up does not fire the pop; only the live cone does"
	)

	# And the swing stretch runs along the length axis, not uniformly.
	feel._on_attack_state_changed(VehicleAttack.State.ACTIVE, VehicleAttack.State.STARTUP)
	feel._process(TICK * 3.0)
	var swing_scale := feel._swing_scale(0.0)
	_expect(
		swing_scale.z > 0.0 and swing_scale.x < 0.0,
		"the swing stretches length and squashes width (%v)" % swing_scale
	)
	feel_attack.free()
	feel.attack = null

	# The point of the rework: a hit must make the car BIGGER. Shrinking read as
	# the car losing rather than as it landing a hit.
	feel._impact_elapsed = -1.0
	feel._swing_elapsed = -1.0
	feel.play_impact(12.0, Vector3.BACK)
	var peak := Vector3.ONE
	for i in 12:
		feel._process(TICK)
		if visual.scale.length() > peak.length():
			peak = visual.scale
	_expect(
		peak.x > 1.0 and peak.y > 1.0 and peak.z > 1.0,
		"an impact grows the car on every axis (%v)" % peak
	)
	_record("impact peak swell", peak.length() / Vector3.ONE.length(), "x", 1.35, 0.25)

	# The outline shell has to exist, flash, and then go away again.
	_expect(not feel._outlines.is_empty(), "impact outline meshes were built")
	_expect(
		feel._outlines[0].visible and feel._outline_materials[0].grow_amount > 0.0,
		"the outline is showing while the impact plays"
	)
	for i in int(ceil(feel.tuning.impact_pulse_duration / TICK)) + 30:
		feel._process(TICK)
	_expect(not feel._outlines[0].visible, "the outline hides once the impact ends")

	# Engine idle: a continuous wobble that stays inside its configured ceiling.
	feel.tuning.enable_engine_vibration = true
	feel.tuning.enable_acceleration_deform = false
	feel._swing_elapsed = -1.0
	feel._impact_elapsed = -1.0
	var lowest := 2.0
	var highest := 0.0
	for i in 240:
		feel._process(TICK)
		lowest = minf(lowest, visual.scale.x)
		highest = maxf(highest, visual.scale.x)
	_expect(highest - lowest > 0.001, "engine idle keeps the body breathing (%.4f)" % (highest - lowest))
	_expect(
		highest - 1.0 <= feel.tuning.engine_max_variance + 0.001
		and 1.0 - lowest <= feel.tuning.engine_max_variance + 0.001,
		"engine idle stays inside max_variance (%.4f to %.4f)" % [lowest, highest]
	)

	car.queue_free()


## Lean rolls the body on its low bottom edge, so a big angle never pushes it
## through the floor, and the direction setting picks which side goes down.
func _check_lean() -> void:
	var scene := load("res://scenes/vehicle.tscn") as PackedScene
	var car := scene.instantiate() as ArcadeVehicle
	add_child(car)
	car.global_position = Vector3(0.0, 0.35, -4100.0)

	var visual := car.get_node_or_null("Visual") as Node3D
	var body := car.get_node_or_null("Visual/Body") as MeshInstance3D
	var feel: VehicleFeel = null
	for child in car.get_children():
		if child is VehicleFeel:
			feel = child
	if feel == null or visual == null or body == null:
		_expect(false, "vehicle scene exposes Visual/Body and feel for the lean check")
		car.queue_free()
		return

	# Only the lean: everything else also moves or scales the mesh.
	feel.tuning = feel.tuning.duplicate()
	feel.tuning.enable_engine_vibration = false
	feel.tuning.enable_acceleration_deform = false
	feel.tuning.enable_impact_pulse = false
	feel.tuning.max_lateral_lean_roll_deg = 25.0
	var rest_floor := _body_bottom(visual, body)["y"] as float

	# Sliding right at well past full-lean speed, held until the ease settles.
	var settle := func() -> void:
		car.velocity = car.planar_right() * feel.tuning.lateral_speed_for_max_lean * 1.5
		for i in 240:
			feel._process(TICK)

	settle.call()
	var on_edge: Dictionary = _body_bottom(visual, body)
	_expect(
		absf(rad_to_deg(absf(visual.rotation.z)) - 25.0) < 0.5,
		"a full slide reaches max lean (%.1f deg)" % rad_to_deg(absf(visual.rotation.z))
	)
	_expect(
		on_edge["y"] >= rest_floor - 0.005,
		"rolling on the low edge keeps the body out of the floor (bottom %.3f, rest %.3f)"
		% [on_edge["y"], rest_floor]
	)
	_expect(
		on_edge["x"] > 0.0,
		"by default the body rolls toward the slide (low side x %.2f)" % on_edge["x"]
	)

	feel.tuning.lean_into_turn = true
	settle.call()
	_expect(
		(_body_bottom(visual, body)["x"] as float) < 0.0,
		"lean_into_turn banks the other way (low side x %.2f)" % _body_bottom(visual, body)["x"]
	)

	# Without the pivot the body rolls about its centre and the low side sinks.
	feel.tuning.lean_into_turn = false
	feel.tuning.lean_pivot_on_low_edge = false
	settle.call()
	var centred: Dictionary = _body_bottom(visual, body)
	_expect(
		centred["y"] < rest_floor - 0.05,
		"a centre pivot sinks the low side (bottom %.3f vs rest %.3f)" % [centred["y"], rest_floor]
	)

	# And it all comes back to rest once the slide stops.
	feel.tuning.lean_pivot_on_low_edge = true
	car.velocity = Vector3.ZERO
	for i in 240:
		feel._process(TICK)
	_expect(
		visual.position.length() < 0.001 and absf(visual.rotation.z) < 0.001,
		"the lean settles back to rest (pos %v, roll %.4f)" % [visual.position, visual.rotation.z]
	)

	car.queue_free()


## Lowest corner of the body mesh in the car's space, and which side it is on.
func _body_bottom(visual: Node3D, body: MeshInstance3D) -> Dictionary:
	var box := body.mesh.get_aabb()
	var to_car := visual.transform * body.transform
	var lowest := {"y": INF, "x": 0.0}
	for i in 8:
		var corner := to_car * box.get_endpoint(i)
		if corner.y < lowest["y"]:
			lowest = {"y": corner.y, "x": corner.x}
	return lowest


func _record(label: String, value: float, unit: String, expected: float, tolerance: float) -> void:
	var ok := absf(value - expected) <= absf(expected) * tolerance
	_results.append(
		"  %-34s %9.3f %-6s (expect %.3f +/- %.0f%%)  %s"
		% [label, value, unit, expected, tolerance * 100.0, "ok" if ok else "MISMATCH"]
	)
	if not ok:
		_failures.append("%s = %.3f %s, expected %.3f" % [label, value, unit, expected])


func _expect(condition: bool, message: String) -> void:
	_results.append("  %-6s %s" % ["ok" if condition else "FAILED", message])
	if not condition:
		_failures.append(message)


func _report() -> void:
	print("\n=== arcade vehicle movement check ===")
	for line in _results:
		print(line)
	if _failures.is_empty():
		print("\nall checks passed\n")
		return
	print("\n%d FAILURE(S):" % _failures.size())
	for failure in _failures:
		print("  - " + failure)
	print("")
