extends Control
class_name HideoutOverlay

var tracked_doors: Array[Node3D] = []
var active_camera: Camera3D = null
var line_color: Color = Color(0.3, 1.0, 0.7, 0.9)
var line_width: float = 2.0
var center_radius: float = 6.0

func set_data(doors: Array[Node3D], camera: Camera3D) -> void:
	tracked_doors = doors
	active_camera = camera
	queue_redraw()

func clear_data() -> void:
	tracked_doors.clear()
	queue_redraw()

func _process(_delta: float) -> void:
	if visible:
		queue_redraw()

func _draw() -> void:
	if active_camera == null:
		return

	var visible_points: Array[Vector2] = []

	for door in tracked_doors:
		if not is_instance_valid(door):
			continue

		var marker := door.get_node_or_null("PortalExitPoint") as Node3D
		var world_pos := marker.global_position if marker != null else door.global_position

		if active_camera.is_position_behind(world_pos):
			continue

		var screen_pos := active_camera.unproject_position(world_pos)
		visible_points.append(screen_pos)

	if visible_points.is_empty():
		return

	if visible_points.size() == 1:
		draw_circle(visible_points[0], center_radius, line_color)
		return

	var hub := Vector2.ZERO
	for p in visible_points:
		hub += p
	hub /= visible_points.size()

	for p in visible_points:
		draw_line(p, hub, line_color, line_width, true)

	draw_circle(hub, center_radius, line_color)