class_name VehicleAttack
extends Node
## The car's strike. Replaces BrakeDashSkill on the same node slot and button.
##
## The dash it replaced never dealt damage: it pinned the car to HIGH momentum
## and let the collision contest do the work. This does the opposite -- it deals
## damage directly and grants no momentum at all, so a cornered car has an answer
## to someone circling at speed instead of needing more speed of its own.
##
## STARTUP -> ACTIVE -> RECOVERY, over whichever AttackMove the input picked. The
## state machine knows nothing about light or heavy beyond which resource it was
## handed, which is what makes the heavy a resource rather than a rewrite.
##
## Hits are handed to the target's VehicleCombat as an ImpactEvent, the same type
## a collision produces, so the tuned knockback, stagger and DI all apply without
## a second code path.
##
## Swing against swing is the exception: two committed swings whose areas
## overlap draw instead, taking no damage and bouncing each car away from where
## the areas met. See _check_clash.

## Ticks ahead of the vehicle, in the slot the dash held, so a hit's knockback
## lands the same frame it was dealt.
const _ATTACK_PRIORITY := -5

enum State {
	READY,
	STARTUP,
	ACTIVE,
	RECOVERY,
}

enum Kind {
	LIGHT,
	HEAVY,
}

signal state_changed(new_state: State, previous_state: State)
## Fired when the wind-up begins, before the cone is live.
signal swing_started(kind: Kind, direction: Vector3)
## Fired once per car struck.
signal swing_connected(impact: ImpactEvent)
## Fired when recovery ends. hit_count is how many cars the swing caught.
signal swing_finished(hit_count: int)
## Two swings cancelled each other. Fired on both cars, with the point between
## them, so a listener does not need to know which side noticed it.
signal swing_clashed(other: ArcadeVehicle, position: Vector3)
## The cone reached a wall and the swinger bounced off it. `normal` points
## out of the wall, which is the way the car is sent.
signal swing_hit_wall(position: Vector3, normal: Vector3)

@export var vehicle: ArcadeVehicle
@export var tuning: AttackTuning

var state := State.READY
var state_elapsed := 0.0
var cooldown_remaining := 0.0
var attack_input_pressed := false
## Which move is running, or was last run.
var current_kind := Kind.LIGHT
## Fanned across the cone to look for a wall in reach. Odd, so one runs dead
## ahead. Seven rays across 120 degrees leaves 20 between them, which at full
## reach is a 1.3 m gap -- narrower than any wall or obstacle in the arena.
const _WALL_RAYS := 7

## Facing captured when the swing started. The cone is measured against this
## rather than live facing, so the hitbox cannot be steered mid-swing.
var swing_direction := Vector3.FORWARD
var hits_this_swing := 0

var _was_pressed := false
var _press_seconds := 0.0
var _heavy_requested := false
var _buffered_kind := Kind.LIGHT
var _buffer_remaining := 0.0
var _already_hit: Array[ArcadeVehicle] = []
var _bounced_this_swing := false
var _combat_node: VehicleCombat


func _ready() -> void:
	process_physics_priority = _ATTACK_PRIORITY
	if vehicle == null:
		vehicle = get_parent() as ArcadeVehicle
	_tuning()


## Tuning comes from the scene, but a node built in code -- a test harness, a
## probe, a car assembled at runtime -- has not run _ready yet. Everything
## reads through this so a missing resource degrades to defaults instead of
## erroring. VehicleFeel calls hold_alpha() every frame, which would otherwise
## make that a crash per frame rather than a missing effect.
func _tuning() -> AttackTuning:
	if tuning == null:
		tuning = AttackTuning.new()
	return tuning


## Finds the VehicleAttack belonging to a vehicle, or null if it has none.
static func find_for(target: ArcadeVehicle) -> VehicleAttack:
	if target == null:
		return null
	for child in target.get_children():
		if child is VehicleAttack:
			return child
	return null


## Rewind support for client prediction, the same contract BrakeDashSkill had: a
## rewind that restores the car but not the swing resimulates from the wrong
## phase and diverges. _already_hit is duplicated because it is a reference.
func capture_state() -> Dictionary:
	return {
		"state": state,
		"elapsed": state_elapsed,
		"cooldown": cooldown_remaining,
		"pressed": attack_input_pressed,
		"was_pressed": _was_pressed,
		"press_s": _press_seconds,
		"heavy_req": _heavy_requested,
		"kind": current_kind,
		"direction": swing_direction,
		"hits": hits_this_swing,
		"buffered": _buffered_kind,
		"buffer": _buffer_remaining,
		"already_hit": _already_hit.duplicate(),
		"bounced": _bounced_this_swing,
	}


func apply_state(snapshot: Dictionary) -> void:
	state = snapshot.get("state", state)
	state_elapsed = snapshot.get("elapsed", state_elapsed)
	cooldown_remaining = snapshot.get("cooldown", cooldown_remaining)
	attack_input_pressed = snapshot.get("pressed", attack_input_pressed)
	_was_pressed = snapshot.get("was_pressed", _was_pressed)
	_press_seconds = snapshot.get("press_s", _press_seconds)
	_heavy_requested = snapshot.get("heavy_req", _heavy_requested)
	current_kind = snapshot.get("kind", current_kind)
	swing_direction = snapshot.get("direction", swing_direction)
	hits_this_swing = snapshot.get("hits", hits_this_swing)
	_buffered_kind = snapshot.get("buffered", _buffered_kind)
	_buffer_remaining = snapshot.get("buffer", _buffer_remaining)
	var restored: Array[ArcadeVehicle] = []
	restored.assign(snapshot.get("already_hit", []))
	_already_hit = restored
	_bounced_this_swing = snapshot.get("bounced", _bounced_this_swing)


func is_active() -> bool:
	return state != State.READY


## True while the cone is live -- the window a hit can actually land in.
func is_striking() -> bool:
	return state == State.ACTIVE


## True from the moment a swing is committed until its cone closes, wind-up
## included. The clash test uses this rather than is_striking() for two reasons:
## a car that committed a few frames later should trade rather than be hit out
## of its own swing, and two cars swinging on the same frame would otherwise be
## decided by _physics_process order, which is tree order, which is player
## number -- the same bias ClashArbiter exists to keep out of collisions.
func is_committed() -> bool:
	return state == State.STARTUP or state == State.ACTIVE


## How far another car's collision box is grown for this car's swing.
func hurtbox_padding() -> float:
	return maxf(0.0, _tuning().hurtbox_padding)


func can_trigger_now() -> bool:
	return (
		_tuning().enable_attack
		and state == State.READY
		and cooldown_remaining <= 0.0001
		and not is_in_hitstun()
	)


## True while being hit keeps this car from starting a swing: shoved by a
## knockback or locked by a stagger, each behind its own switch in AttackTuning.
## Read off VehicleCombat rather than mirrored here, so the lock always matches
## the shove and stagger as they stand -- including the reactions the host
## replays on an online client's own car.
func is_in_hitstun() -> bool:
	var combat := _combat()
	if combat == null:
		return false
	var config := _tuning()
	return (
		(config.lock_during_knockback and combat.is_knocked_back())
		or (config.lock_during_stagger and combat.is_staggered())
	)


## Cached because can_trigger_now runs every tick a buffered press is waiting.
func _combat() -> VehicleCombat:
	if _combat_node == null or not is_instance_valid(_combat_node):
		_combat_node = VehicleCombat.find_for(vehicle)
	return _combat_node


## 0..1 toward the heavy threshold, for the feel layer's wind-up. Stays 0 when no
## heavy exists, so nothing visibly charges toward a move that cannot fire.
func hold_alpha() -> float:
	var config := _tuning()
	if config.heavy == null or config.hold_seconds_for_heavy <= 0.0001:
		return 0.0
	if not attack_input_pressed:
		return 0.0
	return clampf(_press_seconds / config.hold_seconds_for_heavy, 0.0, 1.0)


func set_attack_input_pressed(pressed: bool) -> void:
	attack_input_pressed = pressed


## The move currently running, or the light as a stand-in while idle.
func current_move() -> AttackMove:
	return _move_for(current_kind)


func _move_for(kind: Kind) -> AttackMove:
	var config := _tuning()
	if kind == Kind.HEAVY and config.heavy != null:
		return config.heavy
	if config.light != null:
		return config.light
	# Keeps the state machine running with sane numbers on a car whose tuning
	# resource was never filled in, rather than erroring every frame.
	return AttackMove.new()


func _physics_process(delta: float) -> void:
	if vehicle == null or delta <= 0.0001:
		return

	cooldown_remaining = maxf(0.0, cooldown_remaining - delta)
	_buffer_remaining = maxf(0.0, _buffer_remaining - delta)

	if not _tuning().enable_attack:
		if state != State.READY:
			abort_to_ready()
		_was_pressed = attack_input_pressed
		return

	_read_trigger(delta)

	if state != State.READY:
		state_elapsed += delta
		match state:
			State.STARTUP:
				_tick_startup()
			State.ACTIVE:
				_tick_active()
			State.RECOVERY:
				_tick_recovery()
	elif _buffer_remaining > 0.0 and can_trigger_now():
		_begin_swing(_buffered_kind)

	_was_pressed = attack_input_pressed


## Light on press, heavy on release once held past the threshold. A press that
## cannot fire yet is buffered rather than dropped.
func _read_trigger(delta: float) -> void:
	if attack_input_pressed:
		_press_seconds += delta
		if (
			_tuning().heavy != null
			and not _heavy_requested
			and _press_seconds >= _tuning().hold_seconds_for_heavy
		):
			_heavy_requested = true

	var pressed_edge: bool = attack_input_pressed and not _was_pressed
	var released_edge: bool = _was_pressed and not attack_input_pressed

	if pressed_edge:
		_press_seconds = 0.0
		_heavy_requested = false
		_request(Kind.LIGHT)

	if released_edge:
		if _heavy_requested:
			_request(Kind.HEAVY)
		_press_seconds = 0.0
		_heavy_requested = false


func _request(kind: Kind) -> void:
	if can_trigger_now():
		_begin_swing(kind)
		return
	_buffered_kind = kind
	_buffer_remaining = maxf(0.0, _tuning().input_buffer_seconds)


# ---------------------------------------------------------------------------
# Phases
# ---------------------------------------------------------------------------

func _begin_swing(kind: Kind) -> void:
	current_kind = kind
	hits_this_swing = 0
	_already_hit.clear()
	_bounced_this_swing = false
	_buffer_remaining = 0.0

	swing_direction = vehicle.planar_forward()
	if swing_direction.is_zero_approx():
		swing_direction = Vector3.FORWARD
	swing_direction = swing_direction.normalized()

	_set_state(State.STARTUP)
	swing_started.emit(current_kind, swing_direction)

	# A zero startup should put the cone live on this very frame rather than
	# waiting a tick, so a 0 in the tuning means what it says.
	_tick_startup()


func _tick_startup() -> void:
	if state_elapsed >= maxf(0.0, current_move().startup_seconds):
		_set_state(State.ACTIVE)
		_strike()


func _tick_active() -> void:
	_strike()
	# A clash or a wall bounce inside the strike ends the swing. Without this the
	# phase machine would march a swing that is no longer running into recovery.
	if state != State.ACTIVE:
		return
	if state_elapsed >= maxf(0.0001, current_move().active_seconds):
		_set_state(State.RECOVERY)


func _tick_recovery() -> void:
	if state_elapsed >= maxf(0.0, current_move().recovery_seconds):
		var landed := hits_this_swing
		cooldown_remaining = maxf(0.0, current_move().cooldown_seconds)
		_set_state(State.READY)
		swing_finished.emit(landed)


func abort_to_ready() -> void:
	_set_state(State.READY)
	hits_this_swing = 0
	_already_hit.clear()
	_bounced_this_swing = false
	_buffer_remaining = 0.0
	_press_seconds = 0.0
	_heavy_requested = false


## Online clients: mirrors the host's swing onto a car this machine does not
## simulate, so the feel layer and HUD still play. Fires the same signals a local
## transition would.
func apply_network_state(new_state: State, kind: Kind, cooldown: float) -> void:
	cooldown_remaining = cooldown
	current_kind = kind
	if new_state == state:
		return

	var previous := state
	# Captured before the transition is announced, so a listener -- the slash
	# VFX reads it off state_changed -- sees this swing's facing rather than the
	# last one's. Also taken when the snapshots skipped the wind-up entirely.
	var began := (
		new_state == State.STARTUP
		or (previous == State.READY and new_state != State.READY)
	)
	if began:
		swing_direction = vehicle.planar_forward()
		if swing_direction.is_zero_approx():
			swing_direction = Vector3.FORWARD
		swing_direction = swing_direction.normalized()
	_set_state(new_state)
	if new_state == State.STARTUP:
		swing_started.emit(current_kind, swing_direction)
	elif new_state == State.READY and previous != State.READY:
		swing_finished.emit(hits_this_swing)


func _set_state(new_state: State) -> void:
	var previous := state
	state = new_state
	state_elapsed = 0.0
	if previous != new_state:
		state_changed.emit(new_state, previous)


# ---------------------------------------------------------------------------
# Hit detection
# ---------------------------------------------------------------------------

## One live frame of the swing. Draws first: a swing that meets another swing
## lands on nobody. Then cars, then walls, so a car pinned against a wall still
## takes the hit before the swinger bounces away.
func _strike() -> void:
	_check_clash()
	if state != State.ACTIVE:
		return
	_scan_cone()
	if state == State.ACTIVE:
		_probe_wall(current_move())


## Every car in the group is tested against this swing's area. Walking the group
## rather than sweeping a shape keeps this deterministic under a prediction
## rewind, which re-runs these same frames and must reach the same answer.
func _scan_cone() -> void:
	var move := current_move()
	if move.max_targets > 0 and hits_this_swing >= move.max_targets:
		return

	for node in vehicle.get_tree().get_nodes_in_group(ClashArbiter.VEHICLE_GROUP):
		var other := node as ArcadeVehicle
		if other == null or other == vehicle or _already_hit.has(other):
			continue
		var contact := contact_point(other)
		if not contact.is_finite():
			continue

		_land_hit(other, contact, move)

		if state != State.ACTIVE:
			return
		if move.max_targets > 0 and hits_this_swing >= move.max_targets:
			return


## This swing's area on the ground plane: from the bumper out to the reach,
## across the cone, aimed along the facing captured at swing start and centred on
## the car where it is now. See AttackArea.
func area_polygon() -> PackedVector2Array:
	var move := current_move()
	return AttackArea.sector(
		vehicle.global_position,
		swing_direction,
		move.inner_reach,
		move.reach,
		deg_to_rad(clampf(move.half_angle_deg, 1.0, 180.0))
	)


## Where this swing's area meets `car`'s collision box, or a non-finite vector
## when it does not. One test for the hit scan and the F4 overlay, so the two
## cannot drift apart.
func contact_point(car: ArcadeVehicle) -> Vector3:
	if car == null or vehicle == null:
		return Vector3.INF
	var at := AttackArea.contact(area_polygon(), AttackArea.hurtbox(car, hurtbox_padding()))
	if not at.is_finite():
		return Vector3.INF
	return AttackArea.lift(at, vehicle.global_position.y)


## Where this swing's area meets `other`'s, or a non-finite vector when they do
## not touch.
func area_contact(other: VehicleAttack) -> Vector3:
	if other == null or other.vehicle == null or vehicle == null:
		return Vector3.INF
	var at := AttackArea.contact(area_polygon(), other.area_polygon())
	if not at.is_finite():
		return Vector3.INF
	var height := (vehicle.global_position.y + other.vehicle.global_position.y) * 0.5
	return AttackArea.lift(at, height)


## A committed swing elsewhere whose area overlaps this one's is a draw. The
## areas meeting is the whole rule, Boomerang Fu's: neither body has to be in
## reach, which is what lets two swats thrown from 6 m apart meet in the middle.
## Committed rather than live on the other side -- see is_committed().
func _check_clash() -> void:
	if not _tuning().enable_swing_clash:
		return
	for node in vehicle.get_tree().get_nodes_in_group(ClashArbiter.VEHICLE_GROUP):
		var other := node as ArcadeVehicle
		if other == null or other == vehicle:
			continue
		var other_attack := VehicleAttack.find_for(other)
		if other_attack == null or not other_attack.is_committed():
			continue
		var other_combat := VehicleCombat.find_for(other)
		if other_combat == null or not other_combat.is_alive():
			continue
		var contact := area_contact(other_attack)
		if contact.is_finite():
			_resolve_swing_clash(other, other_combat, other_attack, contact)
			return


## Looks for a wall in reach and, the first time one is found this swing,
## bounces the swinger off it. Rays rather than the group walk the car scan
## uses, because walls are physics geometry rather than a group -- and static,
## so a prediction rewind still gets the same answer.
func _probe_wall(move: AttackMove) -> void:
	if _bounced_this_swing or not move.wall_bounce or not vehicle.is_inside_tree():
		return
	var hit := wall_in_reach(move)
	if hit.is_empty():
		return

	_bounced_this_swing = true
	var normal: Vector3 = hit["normal"]
	normal.y = 0.0
	normal = normal.normalized() if not normal.is_zero_approx() else -swing_direction
	var contact: Vector3 = hit["position"]

	# Ends the swing and charges the cooldown, like a clash. The shove that
	# follows would abort it anyway, but abort leaves the cooldown alone, and a
	# free re-swing would turn the bounce into a way to ping-pong off walls.
	_end_swing_early()
	swing_hit_wall.emit(contact, normal)

	# Same split as a landed hit: the host shoves, the owner gets it replayed.
	if not multiplayer.is_server():
		return
	var own_combat := VehicleCombat.find_for(vehicle)
	if own_combat == null:
		return
	var impact := ImpactEvent.new()
	impact.target = vehicle
	impact.tier = move.wall_bounce_tier as ImpactTier.Value
	impact.damage = 0.0
	# Wall -> car, the attacker -> target convention the stagger side reads.
	impact.normal = normal
	impact.position = contact
	impact.knockback_direction = normal
	impact.apply_knockback = true
	impact.apply_stagger = false
	own_combat.receive_impact(impact)


## The nearest wall the cone reaches, as an intersect_ray result, or {} when
## there is none. Cars are excluded -- they are the car scan's business -- and
## the rays run at the car's own height, so the floor is never in the way.
func wall_in_reach(move: AttackMove) -> Dictionary:
	var space := vehicle.get_world_3d().direct_space_state
	if space == null:
		return {}
	var exclude: Array[RID] = []
	for node in vehicle.get_tree().get_nodes_in_group(ClashArbiter.VEHICLE_GROUP):
		if node is CollisionObject3D:
			exclude.append((node as CollisionObject3D).get_rid())

	var origin := vehicle.global_position
	var half := deg_to_rad(clampf(move.half_angle_deg, 1.0, 180.0))
	var nearest := {}
	var nearest_distance := INF
	for i in _WALL_RAYS:
		var f := float(i) / float(_WALL_RAYS - 1)
		var ray := swing_direction.rotated(Vector3.UP, half * (2.0 * f - 1.0))
		var query := PhysicsRayQueryParameters3D.create(
			origin, origin + ray * maxf(0.0, move.reach), vehicle.collision_mask, exclude
		)
		var hit := space.intersect_ray(query)
		if hit.is_empty():
			continue
		var distance := origin.distance_to(hit["position"])
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = hit
	return nearest


func _land_hit(target: ArcadeVehicle, contact: Vector3, move: AttackMove) -> void:
	var target_combat := VehicleCombat.find_for(target)
	if target_combat == null or not target_combat.is_alive():
		return

	# Marked before the authority check so a client's own prediction does not
	# re-test the same car on every frame of the window.
	_already_hit.append(target)
	hits_this_swing += 1

	var impact := _build_impact(target, contact, move)
	swing_connected.emit(impact)
	_announce(impact)

	# Online, only the host deals damage and broadcasts the result; a client
	# scoring its own copy would take the health off twice and disagree with the
	# host. Offline the default peer counts as the server, so this never trips.
	# Mirrors ClashArbiter.report.
	if not multiplayer.is_server():
		return
	target_combat.receive_impact(impact)


## Re-emits impact_dealt on this car's ImpactAdjudicator, exactly what
## ClashArbiter._announce does for a contest, so everything already listening for
## a landed hit -- the debug readout, anything added later -- sees a swat too.
## Deliberately not the emphasis path: ImpactFx drives that from
## swing_connected, and its impact_dealt handler skips car targets.
func _announce(impact: ImpactEvent) -> void:
	for child in vehicle.get_children():
		if child is ImpactAdjudicator:
			(child as ImpactAdjudicator).impact_dealt.emit(impact)
			return


## The same type a collision produces, so the target's tuned reactions apply
## unchanged. effective_normal_speed and impact_score stay 0: a swing has no
## closing speed, and the move states its damage outright instead of deriving it
## from one.
func _build_impact(target: ArcadeVehicle, contact: Vector3, move: AttackMove) -> ImpactEvent:
	var direction := target.global_position - vehicle.global_position
	direction.y = 0.0
	direction = direction.normalized() if not direction.is_zero_approx() else swing_direction
	var impact := ImpactEvent.new()
	impact.attacker = vehicle
	impact.target = target
	impact.tier = move.reaction_tier
	impact.damage = maxf(0.0, move.damage)
	# Points attacker -> target, matching the collision convention the target's
	# stagger direction reads ("did it come from my right?").
	impact.normal = direction
	# Where the area actually met the body, for the sparks to land on.
	impact.position = contact
	impact.apply_knockback = move.apply_knockback
	impact.apply_stagger = move.apply_stagger
	return impact


# ---------------------------------------------------------------------------
# Swing against swing
# ---------------------------------------------------------------------------

## Neither swing lands. Both cars freeze -- ImpactFx requests the hit stop and
## the knockback starts underneath it, so the bounce happens as the freeze lifts
## -- and then each bounces away from the contact point, where the two areas
## met. A glancing draw therefore sends the cars off at the angle they met at,
## not just straight apart. Boomerang Fu resolves melee this way, and it is what
## keeps the swat from being a pure race.
##
## Both swings end here rather than waiting for the knockback to interrupt
## them, so the draw reads the same on a client, which predicts the swing but
## leaves the shove to the host.
func _resolve_swing_clash(
	other: ArcadeVehicle,
	other_combat: VehicleCombat,
	other_attack: VehicleAttack,
	contact: Vector3
) -> void:
	var tier := _tuning().clash_reaction_tier as ImpactTier.Value

	_end_swing_early()
	other_attack._end_swing_early()
	swing_clashed.emit(other, contact)
	other_attack.swing_clashed.emit(vehicle, contact)

	# Same split as a landed hit: only the host applies the shove and broadcasts
	# it, or a client would shove its own copy and then be corrected.
	if not multiplayer.is_server():
		return
	other_combat.receive_impact(_clash_impact(vehicle, other, contact, tier))
	var own_combat := VehicleCombat.find_for(vehicle)
	if own_combat != null:
		own_combat.receive_impact(_clash_impact(other, vehicle, contact, tier))


## Drops the swing and charges its cooldown, for a swing that met a clash or a
## wall. Without the cooldown two players leaning on the button would clash
## again on the very next frame, forever, and a wall would become a trampoline;
## abort_to_ready deliberately leaves cooldowns alone, so it is set here.
func _end_swing_early() -> void:
	var pending := maxf(0.0, current_move().cooldown_seconds)
	abort_to_ready()
	cooldown_remaining = maxf(cooldown_remaining, pending)


## Zero damage by design -- a draw trades ground, not health. Still routed
## through receive_impact so the tuned knockback speed, duration, carry and DI
## all apply. Aimed away from the contact point rather than away from the other
## car, falling back to the latter only if the contact sits on the car itself.
func _clash_impact(
	attacker: ArcadeVehicle, target: ArcadeVehicle, contact: Vector3, tier: ImpactTier.Value
) -> ImpactEvent:
	var away := target.global_position - contact
	away.y = 0.0
	if away.length() < 0.05:
		away = target.global_position - attacker.global_position
		away.y = 0.0
	away = away.normalized() if not away.is_zero_approx() else -target.planar_forward()

	var impact := ImpactEvent.new()
	impact.attacker = attacker
	impact.target = target
	impact.tier = tier
	impact.damage = 0.0
	impact.is_clash = true
	impact.normal = away
	impact.position = contact
	impact.knockback_direction = away
	impact.apply_knockback = true
	# A clash is a stand-off, not a punish: spinning both cars out would make it
	# read as a double loss rather than a reset.
	impact.apply_stagger = false
	return impact
