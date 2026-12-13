class_name SwingArc
extends MeshInstance3D
## The swat itself, drawn: a crescent that sweeps across the attack cone the way
## Boomerang Fu draws a melee slash.
##
## The outer rim is the move's reach and the span is its half-angle, measured off
## the facing captured when the swing started -- the same numbers the hit scan
## reads, so what the slash covers is exactly what it can hit. The crescent tapers
## to points at both ends and is drawn as a thin blade along the rim -- the path
## of the swat's tip -- bright on the outer edge and soft toward the inside,
## rather than a filled wedge, which reads as a fan instead of a strike.
##
## Follows the car's position but never its rotation, matching the hitbox: the
## cone is centred on the live car and aimed along the captured direction.
## Rebuilt every frame as an ImmediateMesh, like the drift trail, and paced on
## scaled time, so hit stop freezes the slash in the air with everything else.

const SEGMENTS := 24
## Thickness profile across the span. Under 1 fattens the middle, so the crescent
## reads as a blade rather than a lens.
const TAPER_EXPONENT := 0.7

var vehicle: ArcadeVehicle
## Planar, normalised. Captured once and never re-read from the car.
var direction := Vector3.FORWARD
var reach := 3.6
## Blade depth at the middle of the crescent, measured in from the rim.
var thickness := 0.85
## Opacity at the inner edge relative to the rim, which gives the blade its edge.
var inner_alpha := 0.3
var half_angle_rad := deg_to_rad(55.0)
var sweep_seconds := 0.15
var linger_seconds := 0.1
## +1 sweeps one way across the cone, -1 the other.
var sweep_sign := 1.0
var height := 0.0
var trail := 0.5
var trail_alpha := 0.45
var lead_color := Color.WHITE
var tail_color := Color.WHITE

var elapsed := 0.0
## Set by interrupt(): the progress the blade stopped at. Negative while it
## still sweeps.
var held_progress := -1.0

var _immediate := ImmediateMesh.new()


## Draws one slash for `move`, swung along `swing_direction` from `car`.
static func spawn(
	parent: Node,
	car: ArcadeVehicle,
	swing_direction: Vector3,
	move: AttackMove,
	sweep: float,
	side: float,
	player_color: Color,
	tuning: ImpactFxTuning
) -> SwingArc:
	var arc := SwingArc.new()
	arc.vehicle = car
	var planar := Vector3(swing_direction.x, 0.0, swing_direction.z)
	arc.direction = planar.normalized() if not planar.is_zero_approx() else Vector3.FORWARD
	arc.reach = maxf(0.01, move.reach)
	# Never deeper than the rim, or a short-reach move draws an inside-out crescent.
	arc.thickness = clampf(tuning.swing_arc_thickness, 0.01, arc.reach * 0.95)
	arc.inner_alpha = clampf(tuning.swing_arc_inner_alpha, 0.0, 1.0)
	arc.half_angle_rad = deg_to_rad(clampf(move.half_angle_deg, 1.0, 180.0))
	arc.sweep_seconds = maxf(0.01, sweep)
	arc.linger_seconds = maxf(0.0, tuning.swing_arc_linger)
	arc.sweep_sign = -1.0 if side < 0.0 else 1.0
	arc.height = tuning.swing_arc_height
	arc.trail = clampf(tuning.swing_arc_trail, 0.05, 1.0)
	arc.trail_alpha = clampf(tuning.swing_arc_trail_alpha, 0.0, 1.0)
	arc.lead_color = tuning.swing_arc_color
	var tail := tuning.swing_arc_color.lerp(
		player_color, clampf(tuning.swing_arc_player_tint, 0.0, 1.0)
	)
	tail.a = tuning.swing_arc_color.a
	arc.tail_color = tail
	parent.add_child(arc)
	return arc


func _ready() -> void:
	top_level = true
	mesh = _immediate
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.vertex_color_use_as_albedo = true
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	# Off for the same reason as the drift trail: overlapping triangles of one
	# translucent sheet must not occlude each other.
	material.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	material_override = material

	# World-aligned for its whole life: only the position ever follows the car.
	global_transform = Transform3D(Basis.IDENTITY, _anchor())
	_rebuild()


func _process(delta: float) -> void:
	elapsed += maxf(0.0, delta)
	if elapsed >= sweep_seconds + linger_seconds:
		queue_free()
		return
	global_transform = Transform3D(Basis.IDENTITY, _anchor())
	_rebuild()


func _anchor() -> Vector3:
	var origin := vehicle.global_position if is_instance_valid(vehicle) else global_position
	return origin + Vector3(0.0, height, 0.0)


## 0..1 position of the leading edge across the span. Cubic ease-out: the blade
## leaves fast and settles, which is what makes it read as a strike.
func sweep_progress() -> float:
	if held_progress >= 0.0:
		return held_progress
	var t := clampf(elapsed / sweep_seconds, 0.0, 1.0)
	return 1.0 - pow(1.0 - t, 3.0)


## A draw stopped this slash against another: the blade holds where it met
## the other one and fades from there, instead of finishing its sweep through
## it. The draw's hit stop holds it in place first, since this runs on game
## time.
func interrupt() -> void:
	if held_progress >= 0.0:
		return
	held_progress = sweep_progress()
	elapsed = maxf(elapsed, sweep_seconds)


## Overall opacity: full through the sweep, then out over the linger.
func fade() -> float:
	if elapsed <= sweep_seconds or linger_seconds <= 0.0001:
		return 1.0 if elapsed <= sweep_seconds else 0.0
	return clampf(1.0 - (elapsed - sweep_seconds) / linger_seconds, 0.0, 1.0)


## Inner and outer edge at `f` (0..1 across the span), relative to the anchor.
## Public so the harness can check the drawn shape against the hitbox without
## reading the mesh back from the renderer.
func edge_points(f: float) -> PackedVector3Array:
	var t := clampf(f, 0.0, 1.0)
	var angle := sweep_sign * half_angle_rad * (2.0 * t - 1.0)
	var ray := direction.rotated(Vector3.UP, angle)
	var depth := thickness * pow(sin(PI * t), TAPER_EXPONENT)
	return PackedVector3Array([ray * (reach - depth), ray * reach])


## Brightest at the leading edge, falling to trail_alpha over `trail` of the
## span behind it, and from white toward the player's colour along the way.
func _color_at(f: float, progress: float, inner: bool) -> Color:
	var behind := clampf((progress - f) / trail, 0.0, 1.0)
	var result := lead_color.lerp(tail_color, behind)
	result.a *= lerpf(1.0, trail_alpha, behind) * fade()
	if inner:
		result.a *= inner_alpha
	return result


func _rebuild() -> void:
	_immediate.clear_surfaces()
	var progress := sweep_progress()
	if progress <= 0.0001 or fade() <= 0.0001:
		return

	# The revealed span is subdivided rather than the whole one, so the crescent
	# keeps full resolution from the first frame.
	_immediate.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in SEGMENTS:
		var f_a := progress * float(i) / float(SEGMENTS)
		var f_b := progress * float(i + 1) / float(SEGMENTS)
		var a := edge_points(f_a)
		var b := edge_points(f_b)
		var inner_a := _color_at(f_a, progress, true)
		var outer_a := _color_at(f_a, progress, false)
		var inner_b := _color_at(f_b, progress, true)
		var outer_b := _color_at(f_b, progress, false)

		_vertex(a[0], inner_a)
		_vertex(a[1], outer_a)
		_vertex(b[1], outer_b)

		_vertex(a[0], inner_a)
		_vertex(b[1], outer_b)
		_vertex(b[0], inner_b)
	_immediate.surface_end()


func _vertex(position: Vector3, vertex_color: Color) -> void:
	_immediate.surface_set_color(vertex_color)
	_immediate.surface_add_vertex(position)
