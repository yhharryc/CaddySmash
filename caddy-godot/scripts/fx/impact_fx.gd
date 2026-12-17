class_name ImpactFx
extends Node
## Drives the exaggerated hit emphasis: freeze, slow motion, shake, VFX.
##
## Four sources, deliberately different in weight:
##   - ClashArbiter.contest_resolved, the car-on-car collision. Full treatment,
##     scaled by closing speed and by who lost.
##   - VehicleAttack.state_changed, every swing hit or miss. Not emphasis but
##     the slash itself (SwingArc), so the swat is visible before it connects.
##   - VehicleAttack.swing_connected, a landed swat. Full treatment, scaled by
##     the move's reaction tier.
##   - VehicleAttack.swing_clashed, a draw. Its own beat: a longer freeze, a
##     cold clank glint instead of the warm ring, and both slashes held where
##     they met -- so a draw never reads as a hit.
##   - VehicleAttack.swing_hit_wall, a swing bouncing its car off a wall.
##     Lighter: nothing was hurt, but the rebound has to register.
##   - ArcadeVehicle.blocking_collision against anything that is not a car, i.e.
##     walls. Sparks and a little shake only; a wall scrape must never freeze the
##     match.
##
## ImpactAdjudicator.impact_dealt is the notification bus rather than a fifth
## source: ClashArbiter and VehicleAttack both re-emit it so the debug readout
## sees every hit, and the handler here skips car targets so the emphasis is
## never dosed twice.
##
## Kept apart from VehicleFeel because that layer is per-car and cosmetic, while
## these effects are global (time scale, the shared camera) and must be dosed
## once per hit rather than once per car.

## Camera rigs add themselves to this group so any car can shake the shot.
const CAMERA_RIG_GROUP := &"camera_rig"

@export var vehicle: ArcadeVehicle
@export var adjudicator: ImpactAdjudicator
@export var attack: VehicleAttack
@export var feel: VehicleFeel
@export var tuning: ImpactFxTuning
## Player colour, set by MatchManager, so a won contest is tinted by the winner.
@export var color: Color = Color(1.0, 0.85, 0.45)

## Which way the next slash sweeps; flipped per swing when alternating.
var _arc_side := 1.0


func _ready() -> void:
	if vehicle == null:
		vehicle = get_parent() as ArcadeVehicle
	if tuning == null:
		tuning = ImpactFxTuning.new()
	if adjudicator == null and vehicle != null:
		for child in vehicle.get_children():
			if child is ImpactAdjudicator:
				adjudicator = child
				break

	if attack == null and vehicle != null:
		attack = VehicleAttack.find_for(vehicle)

	if feel == null and vehicle != null:
		for child in vehicle.get_children():
			if child is VehicleFeel:
				feel = child
				break

	if adjudicator != null:
		adjudicator.impact_dealt.connect(_on_impact_dealt)
	if attack != null:
		attack.swing_connected.connect(_on_swing_connected)
		attack.swing_clashed.connect(_on_swing_clashed)
		attack.state_changed.connect(_on_attack_state_changed)
		attack.swing_hit_wall.connect(_on_swing_hit_wall)
	if vehicle != null:
		vehicle.blocking_collision.connect(_on_blocking_collision)
	ClashArbiter.contest_resolved.connect(_on_contest_resolved)


## The moment of decision. Both cars deform, but the loser far harder, and the
## shockwave takes the winner's colour so the result is legible in one frame.
##
## Global effects — hit stop, screen shake, the shared shockwave — are driven by
## one side only. The signal reaches every car's ImpactFx, so without this guard
## each contest would fire them twice.
func _on_contest_resolved(
	first: ArcadeVehicle,
	second: ArcadeVehicle,
	winner: ArcadeVehicle,
	outcome: ClashArbiter.Outcome,
	closing_speed: float,
	position: Vector3
) -> void:
	if vehicle != first and vehicle != second:
		return

	var is_clash := outcome == ClashArbiter.Outcome.CLASH
	var lost := not is_clash and vehicle != winner

	# Losing, or trading blows, deforms the body far more than winning does.
	if feel != null and feel.tuning.pulse_on_car_collisions:
		var strength := closing_speed
		if not is_clash and not lost:
			strength *= 0.35
		var away := (position - vehicle.global_position)
		away.y = 0.0
		feel.play_impact(strength, -away.normalized() if not away.is_zero_approx() else Vector3.BACK)

	if vehicle != first:
		return

	if tuning.enable_hit_stop and tuning.collision_hit_stop:
		# A clash is the heaviest moment in the game: nobody won, both are hurt.
		var freeze := tuning.heavy_freeze * (1.35 if is_clash else 1.0)
		var slow := tuning.heavy_slow * (1.3 if is_clash else 1.0)
		HitStop.request(freeze, slow, tuning.slow_scale)
	if tuning.enable_screen_shake and tuning.collision_screen_shake:
		_shake(tuning.heavy_trauma * (1.2 if is_clash else 1.0))
	if tuning.enable_vfx and tuning.collision_vfx:
		var tint := _winner_color(winner) if not is_clash else tuning.shockwave_color
		ImpactVfx.shockwave(_fx_parent(), position, tint, 1.0)
		ImpactVfx.spark_burst(_fx_parent(), position, tuning.spark_color, 1.0)


func _winner_color(winner: ArcadeVehicle) -> Color:
	var fx := _fx_for(winner)
	return fx.color if fx != null else tuning.shockwave_color


## The ImpactFx on another car, or null. A swat is announced only on the
## attacker, so the attacker reaches across to deform the car it hit.
static func _fx_for(car: ArcadeVehicle) -> ImpactFx:
	if car == null:
		return null
	for child in car.get_children():
		if child is ImpactFx:
			return child
	return null


## Deformation only, for another car's ImpactFx to call. The attacker owns the
## global beat for a swat, but each car has to squash its own mesh through its
## own feel tuning.
func play_body_impact(normal_impact_speed: float, world_normal: Vector3) -> void:
	if feel != null:
		feel.play_impact(normal_impact_speed, world_normal)


# ---------------------------------------------------------------------------
# Swings
# ---------------------------------------------------------------------------

## A landed swat. Fired only on the attacker, so unlike contest_resolved the
## global beat is already dosed once and needs no guard -- but the car that took
## it cannot hear this, so its deformation is pushed from here.
func _on_swing_connected(impact: ImpactEvent) -> void:
	_emphasise(
		impact.tier,
		impact.position,
		tuning.swing_emphasis_scale,
		tuning.spark_color,
		color
	)

	# Attacker -> target, the direction the shove took. play_impact squashes
	# toward where the hit came from, so each car is handed the way it is facing
	# the contact: the attacker forward along the swing, the target back along it.
	var away := _swing_direction(impact)
	if feel != null:
		feel.play_impact(
			tuning.swing_pulse_speed
			* clampf(tuning.swing_attacker_pulse_scale, 0.0, 1.0),
			-away
		)
	var target_fx := _fx_for(impact.target)
	if target_fx != null:
		target_fx.play_body_impact(tuning.swing_pulse_speed, away)


## The slash, on every swing, hit or miss. Drawn from the press rather than from
## when the cone goes live, so a 0.06 s wind-up still answers instantly; the
## sweep spans wind-up and live window together. Keyed off state_changed rather
## than swing_started so a remote car whose snapshots skipped the wind-up and
## landed straight in ACTIVE still draws one.
func _on_attack_state_changed(
	new_state: VehicleAttack.State, previous_state: VehicleAttack.State
) -> void:
	if not tuning.enable_swing_arc or attack == null or vehicle == null:
		return
	var began := (
		new_state == VehicleAttack.State.STARTUP
		or (
			new_state == VehicleAttack.State.ACTIVE
			and previous_state == VehicleAttack.State.READY
		)
	)
	if not began:
		return

	var move := attack.current_move()
	var sweep := move.active_seconds
	if new_state == VehicleAttack.State.STARTUP:
		sweep += move.startup_seconds
	SwingArc.spawn(
		_fx_parent(),
		vehicle,
		attack.swing_direction,
		move,
		maxf(tuning.swing_arc_min_sweep, sweep),
		_arc_side,
		color,
		tuning
	)
	if tuning.swing_arc_alternate:
		_arc_side = -_arc_side


## Planar attacker -> target, falling back to the stored normal and then to the
## nose, so a hit rebuilt from a network packet still deforms sensibly.
func _swing_direction(impact: ImpactEvent) -> Vector3:
	var away := Vector3.ZERO
	if impact.attacker != null and impact.target != null:
		away = impact.target.global_position - impact.attacker.global_position
	if away.is_zero_approx():
		away = impact.normal
	away.y = 0.0
	if away.is_zero_approx():
		return vehicle.planar_forward() if vehicle != null else Vector3.FORWARD
	return away.normalized()


## A draw. Fired on both cars, so the global beat is gated to one of them -- the
## same once-per-event problem contest_resolved solves with `if vehicle !=
## first`, settled the same deterministic way. Each car still holds its own
## slash and squashes its own body.
##
## The freeze is what the draw is about: both cars and both slashes stop dead
## for clash_freeze, the glint flares through it on real time, and the
## knockback the attack already started underneath plays out as it lifts.
func _on_swing_clashed(other: ArcadeVehicle, position: Vector3) -> void:
	_hold_own_slashes()
	if feel != null and vehicle != null:
		var away := position - vehicle.global_position
		away.y = 0.0
		feel.play_impact(
			tuning.clash_pulse_speed,
			-away.normalized() if not away.is_zero_approx() else Vector3.BACK
		)

	if (
		other != null
		and vehicle != null
		and vehicle.get_instance_id() > other.get_instance_id()
	):
		return
	if tuning.enable_hit_stop:
		HitStop.request(tuning.clash_freeze, tuning.clash_slow, tuning.slow_scale)
	if tuning.enable_screen_shake:
		_shake(tuning.clash_trauma)
	if tuning.enable_vfx:
		ImpactVfx.clank(
			_fx_parent(), position, tuning.clash_spark_color, tuning.clash_glint_size
		)
		ImpactVfx.spark_burst(_fx_parent(), position, tuning.clash_spark_color, 0.75)


## This car's slashes stop where they met the other blade instead of sweeping
## on through it.
func _hold_own_slashes() -> void:
	if vehicle == null:
		return
	for child in _fx_parent().get_children():
		var arc := child as SwingArc
		if arc != null and arc.vehicle == vehicle:
			arc.interrupt()


## The swing reached a wall and bounced its car off. Without a beat the bounce
## reads as the car glitching backwards rather than as a strike landing.
func _on_swing_hit_wall(position: Vector3, normal: Vector3) -> void:
	var tier := ImpactTier.Value.LIGHT
	if attack != null:
		tier = attack.current_move().wall_bounce_tier as ImpactTier.Value
	_emphasise(
		tier, position, tuning.swing_wall_emphasis_scale, tuning.spark_color, color
	)
	# play_impact squashes toward where the hit came from: the wall, which is
	# against the normal.
	if feel != null:
		feel.play_impact(tuning.swing_pulse_speed, normal)


## The global beat for a hit: freeze, slow, shake, ring, sparks. Factored out so
## the swat, the wall bounce and the wall-free scored hit dose it identically.
## The contest keeps its own copy because its weights come from closing speed,
## and the draw has its own because it must never look like a hit.
func _emphasise(
	tier: ImpactTier.Value,
	position: Vector3,
	emphasis: float,
	sparks: Color,
	ring: Color
) -> void:
	var weight := maxf(0.0, emphasis)
	var at := position
	if at.is_zero_approx() and vehicle != null:
		at = vehicle.global_position

	if tuning.enable_hit_stop:
		HitStop.request(
			_freeze_for(tier) * weight, _slow_for(tier) * weight, tuning.slow_scale
		)
	if tuning.enable_screen_shake:
		_shake(_trauma_for(tier) * weight)
	if tuning.enable_vfx:
		var strength := _strength_for(tier) * weight
		ImpactVfx.spark_burst(_fx_parent(), at, sparks, strength)
		ImpactVfx.shockwave(_fx_parent(), at, ring, strength)


## Scored hit. Car-on-car is skipped here because ClashArbiter and VehicleAttack
## both re-emit this signal for the debug readout, and the contest and swing
## handlers already drive the effects — handling both would fire everything
## twice. Which leaves nothing, while require_vehicle_target is on; it stays for
## the day a scored hit against something that is not a car exists.
func _on_impact_dealt(impact: ImpactEvent) -> void:
	if impact.target is ArcadeVehicle:
		return
	_emphasise(
		impact.tier, impact.position, 1.0, tuning.spark_color, tuning.shockwave_color
	)


## Wall contact. Scaled right down, and skipped entirely for car-on-car so the
## scored path above stays the single source of emphasis for real hits.
func _on_blocking_collision(event: VehicleCollisionEvent) -> void:
	if event.target_is_vehicle:
		return

	var strength := clampf(event.normal_impact_speed / 14.0, 0.0, 1.0)
	if strength < 0.25:
		return

	if tuning.enable_screen_shake:
		_shake(strength * tuning.wall_trauma_scale)
	if tuning.enable_vfx and tuning.wall_sparks:
		ImpactVfx.spark_burst(
			_fx_parent(), event.position, tuning.spark_color, strength * 0.6
		)


func _shake(trauma: float) -> void:
	if trauma <= 0.0:
		return
	for rig in get_tree().get_nodes_in_group(CAMERA_RIG_GROUP):
		if rig is VehicleCameraRig:
			rig.add_trauma(trauma)


## Effects are parented to the scene root, not the car: a spawned burst must
## outlive the hit and must not inherit the car's squash and stretch.
func _fx_parent() -> Node:
	var scene_root := get_tree().current_scene
	return scene_root if scene_root != null else get_tree().root


func _freeze_for(tier: ImpactTier.Value) -> float:
	match tier:
		ImpactTier.Value.HEAVY:
			return tuning.heavy_freeze
		ImpactTier.Value.MEDIUM:
			return tuning.medium_freeze
		_:
			return tuning.light_freeze


func _slow_for(tier: ImpactTier.Value) -> float:
	match tier:
		ImpactTier.Value.HEAVY:
			return tuning.heavy_slow
		ImpactTier.Value.MEDIUM:
			return tuning.medium_slow
		_:
			return tuning.light_slow


func _trauma_for(tier: ImpactTier.Value) -> float:
	match tier:
		ImpactTier.Value.HEAVY:
			return tuning.heavy_trauma
		ImpactTier.Value.MEDIUM:
			return tuning.medium_trauma
		_:
			return tuning.light_trauma


func _strength_for(tier: ImpactTier.Value) -> float:
	match tier:
		ImpactTier.Value.HEAVY:
			return 1.0
		ImpactTier.Value.MEDIUM:
			return 0.62
		_:
			return 0.3
