extends MeshInstance3D
## Autoload. F4 draws every car's attack area and hurtbox, for checking what can
## hit what without guessing from the slash.
##
## Every shape comes from AttackArea, the same geometry the hit scan and the draw
## check test, so what is drawn is exactly what is tested:
##   - the attack area: bumper out to the reach, across the cone. Aimed along the
##     captured swing direction while a swing runs and along the nose while idle,
##     so the idle outline previews where a swing would land. Dim while ready,
##     amber in the wind-up, red while live, grey in recovery.
##   - the hurtbox: the car's real collision box, rotated with it. Turns red while
##     it sits inside someone's live area, so a miss can be told apart from a hit
##     that should have landed.
##   - where two committed areas overlap, the overlap itself in white: that is a
##     draw, and the white is where both cars bounce from.
##
## Lines are thin flat quads rather than PRIMITIVE_LINES, which draw one pixel
## wide and vanish at the arena camera's 14 m. Drawn without depth test so
## nothing on the floor can hide them.
##
## No class_name - Godot rejects a global class that shadows an autoload name.

const LINE_WIDTH := 0.07

var shown := false

var ready_color := Color(1.0, 1.0, 1.0, 0.35)
var startup_color := Color(1.0, 0.78, 0.2, 0.85)
var live_color := Color(1.0, 0.22, 0.18, 0.95)
var recovery_color := Color(0.6, 0.62, 0.75, 0.5)
var hurtbox_color := Color(0.35, 0.9, 1.0, 0.7)
var draw_color := Color(1.0, 1.0, 1.0, 1.0)

var _immediate := ImmediateMesh.new()


func _ready() -> void:
	mesh = _immediate
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.vertex_color_use_as_albedo = true
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.no_depth_test = true
	material.render_priority = 10
	material_override = material
	visible = false


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("caddy_debug_hitboxes"):
		set_shown(not shown)


func set_shown(on: bool) -> void:
	shown = on
	visible = on
	_immediate.clear_surfaces()


func _process(_delta: float) -> void:
	if shown:
		_rebuild()


func _rebuild() -> void:
	_immediate.clear_surfaces()
	var lines: Array = []
	for car in _cars():
		lines.append_array(segments_for(car))
	lines.append_array(draw_segments())
	if lines.is_empty():
		return

	_immediate.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for line in lines:
		_quad(line[0], line[1], line[2])
	_immediate.surface_end()


func _cars() -> Array[ArcadeVehicle]:
	var cars: Array[ArcadeVehicle] = []
	for node in get_tree().get_nodes_in_group(ClashArbiter.VEHICLE_GROUP):
		var car := node as ArcadeVehicle
		if car != null and car.is_inside_tree() and not car.is_queued_for_deletion():
			cars.append(car)
	return cars


## Every line drawn for one car, as [from, to, color] in world space. Public so
## the harness can check the outline against the hitbox without reading a mesh
## back from the renderer.
func segments_for(car: ArcadeVehicle) -> Array:
	var lines: Array = []
	var attack := VehicleAttack.find_for(car)
	if attack == null:
		return lines
	var height := car.global_position.y
	_outline(lines, preview_area(car), height, phase_color(attack.state))
	_outline(
		lines,
		AttackArea.hurtbox(car, attack.hurtbox_padding()),
		height,
		hurtbox_color_for(car)
	)
	return lines


## The car's attack area as drawn: the live one while a swing runs, otherwise
## the one a swing would get if it started now.
func preview_area(car: ArcadeVehicle) -> PackedVector2Array:
	var attack := VehicleAttack.find_for(car)
	if attack == null:
		return PackedVector2Array()
	if attack.is_active():
		return attack.area_polygon()
	var move := attack.current_move()
	return AttackArea.sector(
		car.global_position,
		car.planar_forward(),
		move.inner_reach,
		move.reach,
		deg_to_rad(clampf(move.half_angle_deg, 1.0, 180.0))
	)


## Where two committed swings overlap, outlined in white: each such overlap is a
## draw, and the cars bounce away from its centre.
func draw_segments() -> Array:
	var lines: Array = []
	var cars := _cars()
	for i in cars.size():
		var a := VehicleAttack.find_for(cars[i])
		if a == null or not a.is_committed():
			continue
		for j in range(i + 1, cars.size()):
			var b := VehicleAttack.find_for(cars[j])
			if b == null or not b.is_committed():
				continue
			var height := (cars[i].global_position.y + cars[j].global_position.y) * 0.5
			for piece in Geometry2D.intersect_polygons(a.area_polygon(), b.area_polygon()):
				_outline(lines, piece, height, draw_color)
	return lines


func phase_color(state: VehicleAttack.State) -> Color:
	match state:
		VehicleAttack.State.STARTUP:
			return startup_color
		VehicleAttack.State.ACTIVE:
			return live_color
		VehicleAttack.State.RECOVERY:
			return recovery_color
		_:
			return ready_color


## Red while `car` sits inside another car's live area, through the same
## contact_point the hit scan calls.
func hurtbox_color_for(car: ArcadeVehicle) -> Color:
	for other in _cars():
		if other == car:
			continue
		var attack := VehicleAttack.find_for(other)
		if attack != null and attack.is_striking() and attack.contact_point(car).is_finite():
			return live_color
	return hurtbox_color


func _outline(lines: Array, polygon: PackedVector2Array, height: float, color: Color) -> void:
	for i in polygon.size():
		lines.append([
			AttackArea.lift(polygon[i], height),
			AttackArea.lift(polygon[(i + 1) % polygon.size()], height),
			color,
		])


func _quad(from: Vector3, to: Vector3, color: Color) -> void:
	var along := to - from
	along.y = 0.0
	if along.is_zero_approx():
		return
	var side := along.cross(Vector3.UP).normalized() * LINE_WIDTH * 0.5
	for vertex in [from - side, from + side, to + side, from - side, to + side, to - side]:
		_immediate.surface_set_color(color)
		_immediate.surface_add_vertex(vertex)
