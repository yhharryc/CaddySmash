extends Node
## Renders the swat slash so it can be judged by eye, which the headless suite
## cannot do: it proves the crescent matches the hitbox, not that it reads well.
##
##   godot --path caddy-godot tests/swing_arc_probe.tscn
##
## Needs a window (it renders), so not --headless. Loads the real arena so the
## floor, light and camera are the ones the game uses, swings with the first car
## at the second, and saves PNGs across the sweep to user://swing_arc_probe/.
## The slash is driven by hand -- elapsed set, then rendered -- so each frame
## lands on an exact point of the sweep regardless of frame timing.
##
## Also saves hitboxes.png: the F4 overlay with a second car parked inside a
## live cone, so the overlay's colours can be checked the same way; and
## draw.png: two swats meeting between cars 6.5 m apart -- the overlay's white
## overlap before it resolves, the freeze with the clank glint, then the bounce.

const SAMPLES := [0.02, 0.05, 0.09, 0.15, 0.2]


func _ready() -> void:
	var arena := (load("res://scenes/arena_match.tscn") as PackedScene).instantiate()
	add_child(arena)
	for i in 30:
		await get_tree().process_frame

	var cars: Array[ArcadeVehicle] = []
	for node in get_tree().get_nodes_in_group(ClashArbiter.VEHICLE_GROUP):
		if node is ArcadeVehicle:
			cars.append(node)
	print("probe: %d cars" % cars.size())
	if cars.is_empty():
		get_tree().quit(1)
		return

	# Freeze everything that would move the shot: the cars, and the match flow.
	for car in cars:
		car.process_mode = Node.PROCESS_MODE_DISABLED
	var attacker := cars[0]
	attacker.global_position = Vector3(0.0, attacker.global_position.y, 0.0)
	attacker.rotation.y = 0.0
	if cars.size() > 1:
		var target := cars[1]
		target.global_position = Vector3(0.0, target.global_position.y, -6.0)
		target.rotation.y = PI

	var attack := VehicleAttack.find_for(attacker)
	attack._begin_swing(VehicleAttack.Kind.LIGHT)

	var arc: SwingArc = null
	for child in get_tree().current_scene.get_children():
		if child is SwingArc:
			arc = child
	if arc == null:
		for child in arena.get_children():
			if child is SwingArc:
				arc = child
	print("probe: arc %s" % arc)
	if arc == null:
		get_tree().quit(1)
		return
	arc.process_mode = Node.PROCESS_MODE_DISABLED

	DirAccess.make_dir_recursive_absolute("user://swing_arc_probe")
	# Every frame is also cropped around the car into one strip, so the whole sweep
	# can be judged at a glance instead of hunting a small car in a wide shot.
	var strip: Image = null
	for index in SAMPLES.size():
		var t: float = SAMPLES[index]
		arc.elapsed = t
		arc._process(0.0)
		for i in 4:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var frame := get_viewport().get_texture().get_image()
		var path := "user://swing_arc_probe/t_%03d.png" % int(t * 1000.0)
		frame.save_png(path)
		print("probe: saved %s" % ProjectSettings.globalize_path(path))

		var camera := get_viewport().get_camera_3d()
		var centre := camera.unproject_position(attacker.global_position + Vector3(0.0, 0.0, -1.6))
		var scale := float(frame.get_width()) / float(get_viewport().get_visible_rect().size.x)
		var size := Vector2i(int(frame.get_height() * 0.36), int(frame.get_height() * 0.3))
		var corner := Vector2i(centre * scale) - size / 2
		if strip == null:
			strip = Image.create(size.x * SAMPLES.size(), size.y, false, frame.get_format())
		strip.blit_rect(frame, Rect2i(corner, size), Vector2i(size.x * index, 0))

	var strip_path := "user://swing_arc_probe/sweep.png"
	strip.save_png(strip_path)
	print("probe: saved %s" % ProjectSettings.globalize_path(strip_path))

	var target: ArcadeVehicle = await _capture_hitboxes(attacker, attack, arena)
	await _capture_draw(attacker, attack, target)
	get_tree().quit()


func _capture_hitboxes(
	attacker: ArcadeVehicle, attack: VehicleAttack, arena: Node
) -> ArcadeVehicle:
	for child in get_tree().current_scene.get_children():
		if child is SwingArc:
			child.queue_free()
	var target := (load("res://scenes/vehicle.tscn") as PackedScene).instantiate() as ArcadeVehicle
	arena.add_child(target)
	target.process_mode = Node.PROCESS_MODE_DISABLED
	target.global_position = attacker.global_position + Vector3(1.2, 0.0, -3.9)
	target.rotation.y = 0.6

	attack.abort_to_ready()
	attack.swing_direction = attacker.planar_forward()
	attack._set_state(VehicleAttack.State.ACTIVE)
	attack.process_mode = Node.PROCESS_MODE_DISABLED
	HitboxDebug.set_shown(true)
	for i in 4:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw

	var frame := get_viewport().get_texture().get_image()
	var camera := get_viewport().get_camera_3d()
	var centre := camera.unproject_position(attacker.global_position + Vector3(0.3, 0.0, -2.0))
	var scale := float(frame.get_width()) / float(get_viewport().get_visible_rect().size.x)
	var size := Vector2i(int(frame.get_height() * 0.5), int(frame.get_height() * 0.42))
	var crop := frame.get_region(Rect2i(Vector2i(centre * scale) - size / 2, size))
	var path := "user://swing_arc_probe/hitboxes.png"
	crop.save_png(path)
	print("probe: saved %s" % ProjectSettings.globalize_path(path))
	return target


func _capture_draw(attacker: ArcadeVehicle, attack: VehicleAttack, target: ArcadeVehicle) -> void:
	for child in get_tree().current_scene.get_children():
		if child is SwingArc:
			child.queue_free()
	var target_attack := VehicleAttack.find_for(target)
	attack.process_mode = Node.PROCESS_MODE_INHERIT
	for swing in [attack, target_attack]:
		swing.abort_to_ready()
		swing.cooldown_remaining = 0.0
	target.global_position = attacker.global_position + Vector3(0.0, 0.0, -6.5)
	target.rotation.y = PI

	# Both committed, nothing resolved yet: the overlay's white overlap.
	attack._begin_swing(VehicleAttack.Kind.LIGHT)
	target_attack._begin_swing(VehicleAttack.Kind.LIGHT)
	var panels: Array[Image] = []
	panels.append(await _grab(attacker, Vector3(0.0, 0.0, -3.25)))
	HitboxDebug.set_shown(false)

	# Let it run: the first live frame finds the overlap and the freeze starts.
	attacker.process_mode = Node.PROCESS_MODE_INHERIT
	target.process_mode = Node.PROCESS_MODE_INHERIT
	for i in 120:
		await get_tree().process_frame
		if HitStop.freeze_remaining > 0.0:
			break
	print("probe: draw freeze %.3f s" % HitStop.freeze_remaining)
	panels.append(await _grab(attacker, Vector3(0.0, 0.0, -3.25)))

	await get_tree().create_timer(0.4, true, false, true).timeout
	panels.append(await _grab(attacker, Vector3(0.0, 0.0, -3.25)))

	var size := panels[0].get_size()
	var strip := Image.create(size.x * panels.size() + 8 * (panels.size() - 1), size.y, false, panels[0].get_format())
	strip.fill(Color.WHITE)
	for i in panels.size():
		strip.blit_rect(panels[i], Rect2i(Vector2i.ZERO, size), Vector2i(i * (size.x + 8), 0))
	var path := "user://swing_arc_probe/draw.png"
	strip.save_png(path)
	print("probe: saved %s" % ProjectSettings.globalize_path(path))


## One rendered frame, cropped around a point `offset` from `anchor`'s start.
## The crop is fixed to where the shot began rather than following the car, so
## the panels line up and the bounce is visible as movement.
var _grab_centre := Vector3.INF


func _grab(anchor: ArcadeVehicle, offset: Vector3) -> Image:
	if not _grab_centre.is_finite():
		_grab_centre = anchor.global_position + offset
	await RenderingServer.frame_post_draw
	var frame := get_viewport().get_texture().get_image()
	var camera := get_viewport().get_camera_3d()
	var centre := camera.unproject_position(_grab_centre)
	var scale := float(frame.get_width()) / float(get_viewport().get_visible_rect().size.x)
	var size := Vector2i(int(frame.get_height() * 0.42), int(frame.get_height() * 0.62))
	return frame.get_region(Rect2i(Vector2i(centre * scale) - size / 2, size))
