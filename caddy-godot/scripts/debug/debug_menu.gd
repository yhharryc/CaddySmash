extends CanvasLayer
## In-game tuning menu. Port of the Unreal debug panels, with live editing.
##
## Unreal's UCaddyVehicleDebugPanelProvider was read-only: it gathered rows of
## label/value for Core, Input, Tuning, Feel, Skill, Camera, Collision and
## DebugDraw. Same panels here, but the tuning ones are editable and can be
## written back to their .tres, which is what the read-only version could not do.
##
## Toggle with F1.
##
## In an exported build Save goes to a user overrides file, loaded again at
## startup (TuningOverrides). Online, the host's edits reach everyone and the
## menu is view-only on clients, apart from Camera (TuningSync).

const TELEMETRY_REFRESH := 0.1

@export var match_manager: MatchManager
## Used when there is no match, e.g. the single-car test track.
@export var vehicle: ArcadeVehicle
@export var camera_rig: VehicleCameraRig

var _tabs: TabContainer
var _telemetry_label: RichTextLabel
var _status_label: Label
var _session_label: Label
var _save_button: Button
var _revert_button: Button
var _reset_button: Button
var _confirm: ConfirmationDialog
var _reset_confirm: ConfirmationDialog

var _panels: Array[TuningPanel] = []
var _telemetry_vehicle: ArcadeVehicle
var _telemetry_attack: VehicleAttack
var _telemetry_combat: VehicleCombat
var _telemetry_momentum: VehicleMomentum
var _last_contest := "none"
var _telemetry_timer := 0.0


func _ready() -> void:
	layer = 10
	# Must keep responding while a hit stop has the rest of the tree near-frozen.
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_ui()
	visible = false
	# Deferred so the match has spawned its cars before we look for them.
	_bind_targets.call_deferred()
	ClashArbiter.contest_resolved.connect(_on_contest_resolved)
	TuningSync.value_changed.connect(_on_remote_value_changed)
	TuningSync.values_replaced.connect(_rebuild_tabs)
	TuningOverrides.overrides_changed.connect(_refresh_status)


## The host changed a value; show it in whichever tab edits that resource.
func _on_remote_value_changed(resource: Resource, property: String, value: Variant) -> void:
	for panel in _panels:
		if panel.resource == resource:
			panel.apply_remote(property, value)
	if _status_label != null:
		_status_label.text = "Host set %s → %s" % [property, str(value)]
		_status_label.add_theme_color_override("font_color", Color(0.55, 0.8, 1.0))


func _on_contest_resolved(
	first: ArcadeVehicle,
	second: ArcadeVehicle,
	winner: ArcadeVehicle,
	outcome: ClashArbiter.Outcome,
	closing_speed: float,
	_position: Vector3
) -> void:
	if outcome == ClashArbiter.Outcome.CLASH:
		_last_contest = "CLASH  %s vs %s  @ %.1f m/s" % [first.name, second.name, closing_speed]
		return
	var loser := second if winner == first else first
	_last_contest = (
		"%s beat %s  (%s vs %s)  @ %.1f m/s"
		% [
			winner.name,
			loser.name,
			MomentumTier.name_of(ClashArbiter.tier_of(winner)),
			MomentumTier.name_of(ClashArbiter.tier_of(loser)),
			closing_speed,
		]
	)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("caddy_debug_toggle"):
		visible = not visible
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not visible:
		return
	_telemetry_timer -= delta
	if _telemetry_timer <= 0.0:
		_telemetry_timer = TELEMETRY_REFRESH
		_update_telemetry()


# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	var root := PanelContainer.new()
	root.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	root.offset_left = 12.0
	root.offset_top = 12.0
	root.offset_right = 480.0
	root.offset_bottom = -12.0
	add_child(root)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	root.add_child(column)

	var header := Label.new()
	header.text = "DEBUG  ·  F1 to close"
	header.add_theme_font_size_override("font_size", 16)
	column.add_child(header)

	_status_label = Label.new()
	_status_label.add_theme_font_size_override("font_size", 12)
	column.add_child(_status_label)

	# Who owns tuning right now, and whether saved overrides are in play.
	_session_label = Label.new()
	_session_label.add_theme_font_size_override("font_size", 12)
	_session_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_session_label)

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 6)
	column.add_child(buttons)

	_save_button = Button.new()
	_save_button.text = "Save changes"
	_save_button.pressed.connect(_on_save_pressed)
	buttons.add_child(_save_button)

	_revert_button = Button.new()
	_revert_button.text = "Revert"
	_revert_button.pressed.connect(_on_revert_pressed)
	buttons.add_child(_revert_button)

	# Everything changed from the shipped values, ready to paste back into the
	# .tres files so a good session's numbers become the project's.
	var copy_button := Button.new()
	copy_button.text = "Copy changes"
	copy_button.pressed.connect(_on_copy_pressed)
	buttons.add_child(copy_button)

	_reset_button = Button.new()
	_reset_button.text = "Reset overrides"
	_reset_button.pressed.connect(func() -> void: _reset_confirm.popup_centered())
	_reset_button.visible = TuningOverrides.saves_to_user()
	buttons.add_child(_reset_button)

	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tabs.custom_minimum_size = Vector2(0, 520)
	column.add_child(_tabs)

	_confirm = ConfirmationDialog.new()
	_confirm.title = "Save tuning to disk?"
	_confirm.ok_button_text = "Save"
	_confirm.dialog_autowrap = false
	_confirm.confirmed.connect(_on_save_confirmed)
	add_child(_confirm)

	_reset_confirm = ConfirmationDialog.new()
	_reset_confirm.title = "Reset saved overrides?"
	_reset_confirm.ok_button_text = "Reset"
	_reset_confirm.dialog_text = (
		"Delete the saved overrides file and put tuning back to this build's shipped values?"
	)
	_reset_confirm.confirmed.connect(_on_reset_confirmed)
	add_child(_reset_confirm)

	_refresh_status()


## Finds the tuning resources on the local player's car and builds a tab each.
func _bind_targets() -> void:
	var car := _resolve_vehicle()
	if car == null:
		_status_label.text = "No vehicle found."
		return

	_telemetry_vehicle = car
	for child in car.get_children():
		if child is VehicleAttack:
			_telemetry_attack = child
		elif child is VehicleCombat:
			_telemetry_combat = child

	_add_telemetry_tab()

	# Same eight areas Unreal exposed, minus the ones with nothing to tune.
	_add_tuning_tab(car.tuning, "Handling")
	if _telemetry_attack != null:
		_add_tuning_tab(_telemetry_attack.tuning, "Attack")
	for child in car.get_children():
		if child is VehicleFeel:
			_add_tuning_tab(child.tuning, "Feel")
		elif child is ImpactAdjudicator:
			_add_tuning_tab(child.tuning, "Impact")
		elif child is ImpactFx:
			_add_tuning_tab(child.tuning, "Hit FX")
		elif child is DriftTrail:
			_add_tuning_tab(child.tuning, "Trail")
		elif child is VehicleMomentum:
			_telemetry_momentum = child
			_add_tuning_tab(child.tuning, "Momentum")
	if _telemetry_combat != null:
		_add_tuning_tab(_telemetry_combat.tuning, "Combat")
	var rig := _resolve_camera_rig()
	if rig != null:
		_add_tuning_tab(rig.tuning, "Camera")

	# Swapping a handling preset replaces the resource the Handling tab points at.
	# Without rebinding, that tab would go on editing a resource no car is using.
	for node in get_tree().get_nodes_in_group(TuningPresetSwitcher.GROUP):
		if node is TuningPresetSwitcher and not node.preset_changed.is_connected(_on_preset_changed):
			node.preset_changed.connect(_on_preset_changed)

	_refresh_status()


func _on_preset_changed(tuning: VehicleTuning, _index: int) -> void:
	_rebuild_tabs()
	if _status_label != null:
		_status_label.text = "Rebound to preset: %s" % tuning.preset_name
		_status_label.add_theme_color_override("font_color", Color(0.5, 0.9, 0.6))


## Discards every tab and rebuilds from the cars' current resources. Any unsaved
## edits go with them, which is why the status line says so.
func _rebuild_tabs() -> void:
	if _tabs == null:
		return
	var open_tab := _tabs.current_tab
	for child in _tabs.get_children():
		_tabs.remove_child(child)
		child.queue_free()
	_panels.clear()
	_telemetry_label = null
	_telemetry_momentum = null
	_bind_targets()
	# A host edit can rebuild the tabs mid-session; stay on the one being read.
	if open_tab >= 0 and open_tab < _tabs.get_tab_count():
		_tabs.current_tab = open_tab


func _add_tuning_tab(resource: Resource, title: String) -> void:
	if resource == null:
		return

	var scroll := ScrollContainer.new()
	scroll.name = title
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED

	var panel := TuningPanel.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(panel)
	_tabs.add_child(scroll)
	# setup() after the tree add so the built widgets are already parented.
	panel.setup(resource, title)
	panel.dirty_changed.connect(_on_panel_dirty_changed)
	_panels.append(panel)


func _add_telemetry_tab() -> void:
	var scroll := ScrollContainer.new()
	scroll.name = "Live"
	_telemetry_label = RichTextLabel.new()
	_telemetry_label.bbcode_enabled = true
	_telemetry_label.fit_content = true
	_telemetry_label.scroll_active = false
	_telemetry_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_telemetry_label)
	_tabs.add_child(scroll)


func _resolve_vehicle() -> ArcadeVehicle:
	if vehicle != null:
		return vehicle
	if match_manager != null:
		# Online, show this machine's own car rather than player 1's.
		var my_peer := multiplayer.get_unique_id()
		for slot in match_manager.slots:
			if slot.peer_id == my_peer and match_manager.vehicles.has(slot.index):
				return match_manager.vehicles[slot.index]
		for slot in match_manager.slots:
			if match_manager.vehicles.has(slot.index):
				return match_manager.vehicles[slot.index]
	return null


func _resolve_camera_rig() -> VehicleCameraRig:
	if camera_rig != null:
		return camera_rig
	if match_manager != null and match_manager.camera_rig != null:
		return match_manager.camera_rig
	var rigs := get_tree().get_nodes_in_group(VehicleCameraRig.CAMERA_RIG_GROUP)
	return rigs[0] if not rigs.is_empty() else null


# ---------------------------------------------------------------------------
# Save / revert
# ---------------------------------------------------------------------------

func _total_dirty() -> int:
	var total := 0
	for panel in _panels:
		total += panel.dirty_count()
	return total


func _on_panel_dirty_changed(_panel: TuningPanel, _count: int) -> void:
	_refresh_status()


func _refresh_status() -> void:
	var dirty := _total_dirty()
	if _status_label != null:
		_status_label.text = (
			"%d unsaved change%s" % [dirty, "" if dirty == 1 else "s"] if dirty > 0
			else "No unsaved changes"
		)
		_status_label.add_theme_color_override(
			"font_color", TuningPanel.DIRTY_COLOR if dirty > 0 else TuningPanel.CLEAN_COLOR
		)
	if _save_button != null:
		_save_button.disabled = dirty == 0
	if _revert_button != null:
		_revert_button.disabled = dirty == 0
	if _reset_button != null:
		_reset_button.disabled = TuningOverrides.saved_count() == 0
	_refresh_session_label()

	# Mark the tab itself so a change is findable without opening every tab.
	for i in _panels.size():
		var panel := _panels[i]
		var tab_index := _tabs.get_children().find(panel.get_parent())
		if tab_index >= 0:
			_tabs.set_tab_title(
				tab_index, "%s *" % panel.title if panel.dirty_count() > 0 else panel.title
			)


func _on_save_pressed() -> void:
	if _total_dirty() == 0:
		return

	var lines := PackedStringArray()
	for panel in _panels:
		if panel.dirty_count() > 0:
			lines.append("%s  (%d)" % [panel.title, panel.dirty_count()])
			lines.append(panel.describe_changes())
	var question := (
		"Save these values to your overrides file? This build loads it at startup."
		if TuningOverrides.saves_to_user()
		else "Overwrite the tuning files on disk with these values?"
	)
	_confirm.dialog_text = "%s\n\n%s" % [question, "\n".join(lines)]
	_confirm.popup_centered()


func _on_save_confirmed() -> void:
	var saved := 0
	var failed := PackedStringArray()
	for panel in _panels:
		if panel.dirty_count() == 0:
			continue
		if panel.save() == OK:
			saved += 1
		else:
			failed.append(panel.title)

	_refresh_status()
	if failed.is_empty():
		_status_label.text = "Saved %d file%s" % [saved, "" if saved == 1 else "s"]
		_status_label.add_theme_color_override("font_color", Color(0.5, 0.9, 0.6))
	else:
		_status_label.text = "Failed to save: %s" % ", ".join(failed)
		_status_label.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4))


func _on_revert_pressed() -> void:
	for panel in _panels:
		panel.revert()
	_refresh_status()


func _on_copy_pressed() -> void:
	DisplayServer.clipboard_set(TuningOverrides.describe_changes())
	_status_label.text = "Copied every change from the shipped values to the clipboard"
	_status_label.add_theme_color_override("font_color", Color(0.5, 0.9, 0.6))


## Deletes the overrides file and goes back to shipped values. A client in a
## session keeps the host's gameplay values and only resets its own camera.
func _on_reset_confirmed() -> void:
	TuningOverrides.clear_saved()
	TuningOverrides.restore_shipped(not TuningSync.is_client())
	TuningSync.broadcast_snapshot()
	_rebuild_tabs()
	_status_label.text = "Overrides cleared; back to shipped values"
	_status_label.add_theme_color_override("font_color", Color(0.5, 0.9, 0.6))


func _refresh_session_label() -> void:
	if _session_label == null:
		return
	var parts := PackedStringArray()
	if TuningSync.is_client():
		parts.append("View only: the host controls tuning. The Camera tab is still yours.")
	elif NetworkManager.is_host():
		parts.append("Hosting: your edits are sent to every player.")
	var saved := TuningOverrides.saved_count()
	if saved > 0:
		parts.append("%d saved override%s active." % [saved, "" if saved == 1 else "s"])
	_session_label.text = "  ".join(parts)
	_session_label.add_theme_color_override("font_color", Color(0.55, 0.8, 1.0))
	_session_label.visible = not parts.is_empty()


# ---------------------------------------------------------------------------
# Telemetry (the read-only half of the Unreal panels)
# ---------------------------------------------------------------------------

func _update_telemetry() -> void:
	if _telemetry_label == null or _telemetry_vehicle == null:
		return

	var car := _telemetry_vehicle
	var lines := PackedStringArray()

	lines.append("[b]Core[/b]")
	lines.append(_row("speed", "%.2f m/s  (%.0f km/h)" % [car.get_planar_speed(), car.get_planar_speed() * 3.6]))
	lines.append(_row("forward", "%.2f" % car.get_forward_speed()))
	lines.append(_row("lateral", "%.2f   <- drift" % car.get_lateral_speed()))
	lines.append(_row("yaw", "%.1f deg" % rad_to_deg(car.rotation.y)))
	lines.append(_row("drifting", "yes" if car.is_drifting else "no"))
	lines.append(_row("reverse steer", "on" if car.reverse_steering_active else "off"))
	lines.append(_row("locked / external", "%s / %s" % [car.control_locked, car.external_velocity_control]))

	lines.append("")
	lines.append("[b]Input[/b]")
	lines.append(_row("throttle", "%.2f" % car.throttle_input))
	lines.append(_row("brake", "%.2f" % car.brake_reverse_input))
	lines.append(_row("grip", "%.2f" % car.grip_input))
	lines.append(_row("intent", "%.1f deg" % rad_to_deg(UeMath.heading_to_yaw(car.move_intent)) if car.has_move_intent else "none"))

	if _telemetry_attack != null:
		var move := _telemetry_attack.current_move()
		lines.append("")
		lines.append("[b]Attack[/b]")
		lines.append(_row("state", ["ready", "startup", "active", "recovery"][_telemetry_attack.state]))
		lines.append(_row("move", "%s  (%s)" % [
			move.display_name,
			"heavy" if _telemetry_attack.current_kind == VehicleAttack.Kind.HEAVY else "light",
		]))
		lines.append(_row("cone", "%.1f m  %.0f deg" % [move.reach, move.half_angle_deg]))
		lines.append(_row("damage", "%.1f" % move.damage))
		lines.append(_row("hits this swing", "%d" % _telemetry_attack.hits_this_swing))
		lines.append(_row("hold", "%.2f" % _telemetry_attack.hold_alpha()))
		lines.append(_row("cooldown", "%.2f s" % _telemetry_attack.cooldown_remaining))

	if _telemetry_momentum != null:
		lines.append("")
		lines.append("[b]Momentum[/b]")
		lines.append(_row("tier", "%s  (charge %.2f)" % [
			MomentumTier.name_of(_telemetry_momentum.tier), _telemetry_momentum.charge
		]))
		lines.append(_row("slip", "%.2f m/s" % _telemetry_momentum.slip()))
		lines.append(_row("last contest", _last_contest))

	if _telemetry_combat != null:
		lines.append("")
		lines.append("[b]Combat[/b]")
		lines.append(_row("health", "%.0f / %.0f" % [_telemetry_combat.health, _telemetry_combat.tuning.max_health]))
		lines.append(_row("knockback", "%.2f s" % _telemetry_combat.knockback_remaining))
		lines.append(_row("stagger", "%.2f s" % _telemetry_combat.stagger_remaining))

	var hit := car.last_collision
	if hit != null:
		lines.append("")
		lines.append("[b]Collision[/b]")
		lines.append(_row("age", "%.2f s" % car.get_time_since_last_collision()))
		lines.append(_row("last", hit.describe()))

	lines.append("")
	lines.append("[b]Time[/b]")
	lines.append(_row("time scale", "%.2f" % Engine.time_scale))
	lines.append(_row("hit stop", "freeze %.3f  slow %.3f" % [HitStop.freeze_remaining, HitStop.slow_remaining]))

	var rig := _resolve_camera_rig()
	if rig != null:
		lines.append("")
		lines.append("[b]Camera[/b]")
		lines.append(_row("arm / pitch / fov", "%.1f  %.1f  %.1f" % [rig.current_arm_length, rig.current_pitch_deg, rig.current_fov]))
		lines.append(_row("trauma", "%.2f" % rig.trauma))

	_telemetry_label.text = "\n".join(lines)


func _row(label: String, value: String) -> String:
	return "[color=#7f8794]%s[/color]  %s" % [label.rpad(18), value]
