@tool
extends Node3D

enum DoorState {
	CLOSED,
	OPEN,
	LOCKED
}

enum DoorMaterial {
	WOOD_MODERN,
	WOOD_BARN,
	METAL_GREEN,
	METAL_BLACK
}

@export_group("Gameplay Properties")
@export var interactable: bool = true
@export var highlightable: bool = true
@export var targetable: bool = false
@export var outline_color: GameColors.Preset = GameColors.Preset.YELLOW
@export var door_material := DoorMaterial.WOOD_MODERN
@export var door_state := DoorState.CLOSED
@export var object_id: String = ""
# Minimum distance to interact
@export_range(0.0, 1.0, 0.1) var interaction_range: float = 0.3
# Door speed
@export var open_speed := 0.5

@export_group("Hideout")
@export var is_hideout: bool = false
# Empty means an independent single-door hideout.
@export var hideout_group_id: StringName = &""
@export_group("Map Settings")
@export var map_marker_color: GameColors.Preset = GameColors.Preset.YELLOW

var last_material = -1
var last_state = -1

var _hidden_actor: CharacterBody3D = null
var _hideout_busy: bool = false
var _hideout_entry_position: Vector3 = Vector3.ZERO

# Reference the StaticBody3D using its scene path
@onready var collision := $door/CollisionShape3D
@onready var mesh := $door/MeshInstance3D
@onready var door := $door
@onready var navigation_link: NavigationLink3D = $NavigationLink3D

@onready var frame_left: MeshInstance3D = $frame/LeftSide
@onready var frame_right: MeshInstance3D = $frame/RightSide
@onready var frame_top: MeshInstance3D = $frame/TopSide

@onready var map_marker_fill: Polygon2D = $MapMarker/Fill

@onready var interaction_front: Marker3D = $InteractionFront
@onready var interaction_back: Marker3D = $InteractionBack
@onready var door_threshold: Marker3D = $DoorThreshold

# زاویه بسته و باز
var closed_rotation := Vector3(0, 0, 0)
var open_rotation := Vector3(0, PI/2, 0)

var Icon_default = preload("res://data/Pic/info.png")

func get_hover_text():
	return "Door_Caption"

func get_hover_anchor_position() -> Vector3:
	var shape = collision.shape

	if shape is BoxShape3D:
		return collision.global_position + Vector3.UP * (shape.size.y * 0.5 + 0.75)

	return global_position + Vector3.UP * 2.0

func get_cursor():
	if door_state == DoorState.LOCKED:
		return CursorManager.CursorState.LOCKED
	return CursorManager.CursorState.INTERACT

func get_outline_color() -> Color:
	return GameColors.get_color(outline_color)
	
func set_outline(enable: bool) -> void:
	var color := GameColors.get_color(outline_color)
	if not highlightable:
		OutlineSystem.set_target(self, false, color)
		return
	OutlineSystem.set_target(self, enable, color)

func get_interaction_position() -> Vector3:
	var player := get_tree().get_first_node_in_group("player") as Node3D
	return get_interaction_position_for_actor(player)


func get_interaction_position_for_actor(actor: Node3D) -> Vector3:
	if actor == null:
		return global_position

	var threshold_position := door_threshold.global_position
	var door_normal := door_threshold.global_transform.basis.z.normalized()

	var actor_side := (
		actor.global_position - threshold_position
	).dot(door_normal)

	var front_side := (
		interaction_front.global_position - threshold_position
	).dot(door_normal)

	if actor_side * front_side >= 0.0:
		return interaction_front.global_position

	return interaction_back.global_position


func _ready():
	map_marker_fill.color = GameColors.get_color(map_marker_color)
	refresh_visual()
	if not Engine.is_editor_hint() and is_hideout:
		add_to_group("hideout_doors")

	# حالت اولیه در
	if door_state == DoorState.OPEN:
		door.rotation = open_rotation
	else:
		door.rotation = closed_rotation


func interact():
	if is_hideout:
		if _hideout_busy or is_instance_valid(_hidden_actor):
			return
		if door_state == DoorState.LOCKED:
			DialogueSystem.show_dialogue(Icon_default, "door_locked", 1)
			return
		var actor := get_tree().get_first_node_in_group("player") as CharacterBody3D
		if is_instance_valid(actor) and actor.has_method("enter_hideout"):
			_enter_hideout(actor)
		return

	if door_state == DoorState.LOCKED:
		DialogueSystem.show_dialogue(
			Icon_default,
			"door_locked",
			1
		)
		return

	# تغییر وضعیت در
	if door_state == DoorState.OPEN:
		close_door()
	elif door_state == DoorState.CLOSED:
		open_door()


func _enter_hideout(actor: CharacterBody3D) -> void:
	_hideout_busy = true
	actor.set("hideout_transitioning", true)
	_hideout_entry_position = actor.global_position
	if door_state == DoorState.CLOSED:
		open_door()
		await get_tree().create_timer(maxf(open_speed, 0.0) + 0.05).timeout
	if not is_instance_valid(actor) or not is_inside_tree():
		_hideout_busy = false
		return
	_hidden_actor = actor
	actor.enter_hideout(self)
	close_door()

	actor.show_hideout_overlay(
		get_connected_hideout_doors()
	)

	set_hideout_highlight(true)

	actor.set("hideout_transitioning", false)
	_hideout_busy = false


func is_connected_hideout(other: Node3D) -> bool:
	if not is_hideout or not is_instance_valid(other):
		return false
	if not other.get("is_hideout"):
		return false
	if other == self:
		return true
	return hideout_group_id != &"" and other.get("hideout_group_id") == hideout_group_id

func get_connected_hideout_doors() -> Array[Node3D]:
	var connected_doors: Array[Node3D] = [self]

	if hideout_group_id == &"":
		return connected_doors

	for node in get_tree().get_nodes_in_group("hideout_doors"):
		if node is Node3D and node != self:
			if is_connected_hideout(node):
				connected_doors.append(node)

	return connected_doors

func get_portal_exit_position() -> Vector3:
	# Optional marker: place on walkable ground, safely outside the door.
	var marker := get_node_or_null("PortalExitPoint") as Marker3D
	if marker != null:
		return marker.global_position
	return interaction_front.global_position


func choose_hideout_exit(actor: CharacterBody3D, destination: Vector3) -> Node3D:
	# Compare navigable route length, not just straight-line distance.
	var candidates: Array[Node3D] = [self]
	if hideout_group_id != &"":
		for node in get_tree().get_nodes_in_group("hideout_doors"):
			if node is Node3D and node != self and is_connected_hideout(node):
				candidates.append(node)

	var nav_agent := actor.get_node_or_null("NavigationAgent3D") as NavigationAgent3D
	if nav_agent == null:
		return self
	var map_rid := nav_agent.get_navigation_map()
	if not map_rid.is_valid() or NavigationServer3D.map_get_iteration_id(map_rid) == 0:
		return self

	var best: Node3D = self
	var best_distance := INF
	var nav_destination := NavigationServer3D.map_get_closest_point(map_rid, destination)
	if nav_destination.distance_to(destination) > 1.5:
		return self
	for candidate in candidates:
		if candidate.door_state == DoorState.LOCKED:
			continue
		var start: Vector3 = _hideout_entry_position if candidate == self else candidate.get_portal_exit_position()
		var path := NavigationServer3D.map_get_path(
			map_rid, start, nav_destination, true, nav_agent.navigation_layers
		)
		if path.size() < 2 or path[path.size() - 1].distance_to(nav_destination) > 0.75:
			continue
		var total := 0.0
		for i in range(1, path.size()):
			total += path[i - 1].distance_to(path[i])
		if total < best_distance:
			best_distance = total
			best = candidate
	return best


func exit_hideout(actor: CharacterBody3D, requested_door: Node3D = null) -> bool:
	if _hideout_busy or actor != _hidden_actor:
		return false
	var exit_door: Node3D = requested_door if is_connected_hideout(requested_door) else self
	if exit_door.door_state == DoorState.LOCKED or exit_door._hideout_busy:
		return false
	_hideout_busy = true
	exit_door._hideout_busy = true
	actor.set("hideout_transitioning", true)
	if exit_door.door_state == DoorState.CLOSED:
		exit_door.open_door()
		await get_tree().create_timer(maxf(exit_door.open_speed, 0.0) + 0.05).timeout
	if not is_instance_valid(actor) or not is_instance_valid(exit_door) or not is_inside_tree():
		_hideout_busy = false
		if is_instance_valid(exit_door):
			exit_door._hideout_busy = false
		return false
	actor.global_position = _hideout_entry_position if exit_door == self else exit_door.get_portal_exit_position()
	
	set_hideout_highlight(false)
	actor.hide_hideout_overlay()
	actor.leave_hideout()

	_hidden_actor = null
	actor.set("hideout_transitioning", false)
	exit_door.close_door()
	exit_door._hideout_busy = false
	_hideout_busy = false
	return true


func needs_navigation_open() -> bool:
	return door_state == DoorState.CLOSED


func is_ready_for_navigation() -> bool:
	return door_state == DoorState.OPEN and door.rotation.distance_to(open_rotation) < 0.05


func open_door():
	# چرخش نرم به حالت باز
	door_state = DoorState.OPEN
	rotate_to(open_rotation)


func close_door():
	# چرخش نرم به حالت بسته
	door_state = DoorState.CLOSED
	rotate_to(closed_rotation)


func rotate_to(target_rotation: Vector3):
	if Engine.is_editor_hint():
		door.rotation = target_rotation
		return

	# tween برای چرخش نرم
	var tween = get_tree().create_tween()

	tween.tween_property(
		door,
		"rotation",
		target_rotation,
		open_speed
	)
	tween.finished.connect(
		func():
			_update_navigation_link()
	)

func _update_navigation_link():
	# Layer 1: all agents, for physically open doors.
	# Layer 2: player only, for closed but openable doors.
	# A locked door provides no navigation connection.
	navigation_link.enabled = door_state != DoorState.LOCKED
	navigation_link.navigation_layers = 1 if door_state == DoorState.OPEN else 2


func apply_material():
	if not is_instance_valid(mesh):
		return

	var door_mat: Material
	var frame_mat: Material

	match door_material:
		DoorMaterial.WOOD_MODERN:
			door_mat = preload(
				"res://data/materials/doors/wood_modern.tres"
			)

			frame_mat = preload(
				"res://data/materials/doors/wood_modern_frame.tres"
			)

		DoorMaterial.WOOD_BARN:
			door_mat = preload(
				"res://data/materials/doors/wood_barn.tres"
			)

			frame_mat = preload(
				"res://data/materials/doors/wood_barn_frame.tres"
			)

		DoorMaterial.METAL_GREEN:
			door_mat = preload(
				"res://data/materials/doors/metal_green.tres"
			)

			frame_mat = preload(
				"res://data/materials/doors/metal_green_frame.tres"
			)

		DoorMaterial.METAL_BLACK:
			door_mat = preload(
				"res://data/materials/doors/metal_black.tres"
			)

			frame_mat = preload(
				"res://data/materials/doors/metal_black_frame.tres"
			)

	mesh.material_override = door_mat
	frame_left.material_override = frame_mat
	frame_right.material_override = frame_mat
	frame_top.material_override = frame_mat


func _process(_delta):
	if not Engine.is_editor_hint():
		return

	if last_state != door_state or last_material != door_material:
		refresh_visual()
		last_state = door_state
		last_material = door_material


func apply_door_state():
	if Engine.is_editor_hint():
		if door_state == DoorState.OPEN:
			door.rotation = open_rotation
		else:
			door.rotation = closed_rotation


func refresh_visual():
	apply_material()
	apply_door_state()
	_update_navigation_link()


func set_hideout_highlight(enable: bool) -> void:
	for linked_door in get_connected_hideout_doors():
		if not is_instance_valid(linked_door):
			continue

		var color := GameColors.get_color(linked_door.outline_color)

		OutlineSystem.set_passive(
			linked_door,
			&"hideout",
			enable,
			color
		)