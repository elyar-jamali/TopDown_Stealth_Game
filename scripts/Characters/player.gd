extends CharacterBody3D

const HideoutOverlayScene = preload("res://scripts/UI/HideoutOverlay.gd")
# ==============================
# Character Visual
# ==============================
enum CharacterAppearance {
	MALE_SUIT,
	MALE_WORKER,
	FEMALE_CASUAL,
	FEMALE_ELEGANT
}
@export_group("Character Visual")
@export var character_appearance: CharacterAppearance = CharacterAppearance.MALE_SUIT

const CHARACTER_VISUALS: Array[PackedScene] = [
	preload("res://scenes/characters/male_visual.tscn"),
	preload("res://scenes/characters/female_visual.tscn")
]
const APPEARANCE_SCENES: Array[PackedScene] = [
	preload("res://data/characters/appearances/male_suit/male_suit_appearance.tscn"),
	preload("res://data/characters/appearances/male_worker/male_worker_appearance.tscn"),
	preload("res://data/characters/appearances/female_casual/female_casual_appearance.tscn"),
	preload("res://data/characters/appearances/female_elegant/female_elegant_appearance.tscn")
]
var animation_player: AnimationPlayer
# ==============================
# Movement Speeds
# ==============================
@export_group("Movement Speeds")
@export var walk_speed: float = 2.5
@export var run_speed: float = 5.5
@export var crouch_walk_speed: float = 1.5
var move_speed := 0.0
var stuck_time_limit := 0.10
var stuck_move_threshold := 0.01
#پارامترهای مربوط به گیر کردن و تغییر مسیر برای عبور از گیر
var detour_reach_distance := 0.12
@export_group("Gameplay Settings")
@export var max_health := 100
var current_health : int
@export_group("Map Settings")
@export var map_marker_color: GameColors.Preset = GameColors.Preset.GREEN
signal movement_state_changed(new_state)
signal health_changed(current_health, max_health)
@onready var agent: NavigationAgent3D = $NavigationAgent3D
@onready var path_drawer := PathDrawer.new()
@onready var animation_controller: CharacterAnimationController = $CharacterAnimationController
@onready var collision_shape: CollisionShape3D = $CollisionShape3D
@onready var map_marker_fill: Polygon2D = $MapMarker/Fill
#var pending_interaction = null
#const TargetFollowerScript = preload("res://scripts/AI/TargetFollower.gd")
#var target_follower := TargetFollowerScript.new()
@export_range(1.0, 100.0, 1.0) var interaction_chase_max_distance := 25.0
var last_click_time := 0.0
var double_click_threshold := 0.25
var final_target := Vector3.ZERO
var _navigation_door_waiting: Node3D = null

var active_hideout: Node3D = null
var hideout_transitioning: bool = false
var _hideout_exit_run_requested: bool = false
var _hideout_original_collision_layer: int = 0
var _hideout_original_collision_mask: int = 0
var detour_points: Array[Vector3] = []
var detour_index := 0
var is_using_detour := false
var stuck_time := 0.0
var previous_position := Vector3.ZERO
var is_using_short_escape := false
var short_escape_points: Array[Vector3] = []
var short_escape_index := 0
var short_escape_velocity := Vector3.ZERO
var short_escape_stuck_time := 0.0
var short_escape_attempts := 0

var hideout_overlay: HideoutOverlay

enum MovementState {
	IDLE,
	WALK,
	RUN,
	CROUCH_IDLE,
	CROUCH_WALK
}
var movement_state: MovementState = MovementState.IDLE
var desired_movement_state: MovementState = MovementState.IDLE
var return_state_after_run := MovementState.IDLE
const MOVEMENT_DATA = {
	MovementState.IDLE: {
		"action": CharacterAnimationController.Action.IDLE,
		"height": 1.75
	},
	MovementState.WALK: {
		"action": CharacterAnimationController.Action.WALK,
		"height": 1.75
	},
	MovementState.RUN: {
		"action": CharacterAnimationController.Action.RUN,
		"height": 1.75
	},
	MovementState.CROUCH_IDLE: {
		"action": CharacterAnimationController.Action.CROUCH_IDLE,
		"height": 0.95
	},
	MovementState.CROUCH_WALK: {
		"action": CharacterAnimationController.Action.CROUCH_WALK,
		"height": 0.95
	}
}

var is_punching: bool = false
var is_ragdoll_active: bool = false
# ==============================
# Pistol aiming
# ==============================
@export_group("Pistol Settings")
@export var pistol_range := 10.0
@export var pistol_sound_range := 15.0
@export_range(0, 999) var pistol_initial_ammo: int = 20

var pistol_total_ammo: int = 0
signal pistol_ammo_changed(total_ammo: int)

var last_pistol_shot_time := -1000.0
var pistol_aim_target := Vector3.ZERO

signal pistol_fired(hit_position: Vector3, collider: Object)
signal pistol_aim_changed(is_aiming: bool)
var is_pistol_aiming: bool = false
var pistol_pivot: Node3D

var pistol_muzzle: Marker3D
var weapon_preview: WeaponPreview

var pistol_recoil: PistolRecoil
# ==============================
# Sniper aiming
# ==============================
@export_group("Sniper")
@export var sniper_range: float = 80.0
@export var sniper_sound_range: float = 15.0
@export var sniper_impact_multiplier: float = 2.5

var last_sniper_shot_time: float = -1000.0
var is_sniper_aiming: bool = false
var sniper_recoil: SniperRecoil
var sniper_pivot: Node3D
var sniper_muzzle: Marker3D
var sniper_aim_target := Vector3.ZERO
signal sniper_aim_changed(is_aiming: bool)
signal sniper_fired(hit_position: Vector3, collider: Object)

const BULLET_DUST_IMPACT = preload("res://scenes/effects/BulletDustImpact.tscn")
const BULLET_BLOOD_IMPACT = preload("res://scenes/effects/BulletBloodImpact.tscn")
##################################################################
func is_crouched() -> bool:
	return (
		movement_state == MovementState.CROUCH_IDLE
		or movement_state == MovementState.CROUCH_WALK
	)
func toggle_crouch():
	if is_sniper_aiming:
		# Sniper stance must stay crouched until aim mode is cancelled.
		return
	if is_pistol_aiming:
		if is_crouched():
			change_movement_state(MovementState.IDLE)
		else:
			change_movement_state(MovementState.CROUCH_IDLE)

		_play_pistol_aim_animation()
		return
			
	var moving := Vector2(velocity.x, velocity.z).length() > 0.1
	if is_crouched():
		return_state_after_run = MovementState.IDLE
		if moving:
			change_movement_state(MovementState.WALK)
		else:
			change_movement_state(MovementState.IDLE)
	else:
		if moving:
			change_movement_state(MovementState.CROUCH_WALK)
		else:
			change_movement_state(MovementState.CROUCH_IDLE)
func _ready():
	add_to_group("player")
	_apply_character_visual()
	if not InteractionSystem.action_changed.is_connected(_on_pistol_interaction_action_changed):
		InteractionSystem.action_changed.connect(_on_pistol_interaction_action_changed)
	map_marker_fill.color = GameColors.get_color(map_marker_color)
	floor_max_angle = deg_to_rad(45.0)
	floor_snap_length = 0.5
	max_slides = 6
	floor_block_on_wall = false
	agent.avoidance_enabled = true
	# Keep regular NavMesh (layer 1), include closed-door links (layer 2).
	agent.navigation_layers |= 2
	if not agent.link_reached.is_connected(_on_navigation_link_reached):
		agent.link_reached.connect(_on_navigation_link_reached)
	_setup_ragdoll_collision_exceptions()
	agent.radius = _get_collision_radius() + 0.05
	agent.height = 1.8
	agent.neighbor_distance = 4.0
	agent.max_neighbors = 8
	agent.time_horizon_agents = 1.0
	agent.avoidance_priority = 1.0
	if not agent.velocity_computed.is_connected(_on_safe_velocity_computed):
		agent.velocity_computed.connect(_on_safe_velocity_computed)
	add_child(path_drawer)
	path_drawer.setup(self)
	#پارامتر مقدار مجاز انحراف از مسیر
	agent.path_desired_distance = 0.75
	#پارامتر فاصله تا رسیدن به مقصد
	agent.target_desired_distance = 0.1
	previous_position = global_position
	final_target = global_position
	current_health = max_health
	health_changed.emit(current_health, max_health)
	movement_state_changed.emit(movement_state)

	# The shared controller owns animation playback and selection.
	animation_controller.play_action(CharacterAnimationController.Action.IDLE, 0.0)
	if animation_player != null:
		animation_player.animation_finished.connect(_on_player_animation_finished)
	
	weapon_preview = WeaponPreview.new()
	add_child(weapon_preview)
	pistol_total_ammo = pistol_initial_ammo
	pistol_ammo_changed.emit(pistol_total_ammo)
	
	#hideout overlay lines
	var overlay_layer := CanvasLayer.new()
	overlay_layer.name = "HideoutOverlayLayer"
	overlay_layer.layer = 20
	get_tree().current_scene.add_child.call_deferred(overlay_layer)

	hideout_overlay = HideoutOverlay.new()
	hideout_overlay.name = "HideoutOverlay"
	hideout_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE

	overlay_layer.add_child(hideout_overlay)

	hideout_overlay.set_anchors_and_offsets_preset(
		Control.PRESET_FULL_RECT
	)

	hideout_overlay.visible = false

func _physics_process(delta):
	if is_instance_valid(active_hideout) or hideout_transitioning:
		agent.velocity = Vector3.ZERO
		velocity = Vector3.ZERO
		return
	if is_ragdoll_active:
		return
	if is_pistol_aiming or is_sniper_aiming:
		_apply_gravity(delta)

		agent.velocity = Vector3.ZERO
		velocity.x = 0.0
		velocity.z = 0.0
		move_and_slide()

		var hovered_target: Node3D = null

		if is_instance_valid(HoverSystem.current_hover):
			if HoverSystem.current_hover is CharacterBody3D:
				hovered_target = HoverSystem.current_hover

		var active_muzzle: Marker3D = pistol_muzzle if is_pistol_aiming else sniper_muzzle
		var active_range: float = pistol_range if is_pistol_aiming else sniper_range
		var active_sound_range: float = pistol_sound_range if is_pistol_aiming else sniper_sound_range
		if not is_instance_valid(active_muzzle):
			weapon_preview.clear()
			return

		var target := weapon_preview.update_preview(
			get_viewport().get_camera_3d(),
			get_viewport().get_mouse_position(),
			self,
			active_muzzle,
			active_range,
			active_sound_range,
			hovered_target
		)
		if is_pistol_aiming:
			pistol_aim_target = target
		else:
			sniper_aim_target = target
		###### Aim Pitch
		if is_pistol_aiming and is_instance_valid(pistol_recoil) and is_instance_valid(pistol_muzzle):
			if target != Vector3.ZERO:
				var vertical_difference: float = target.y - pistol_muzzle.global_position.y
				var horizontal_difference: Vector2 = Vector2(
					target.x - pistol_muzzle.global_position.x,
					target.z - pistol_muzzle.global_position.z
				)

				var aim_pitch: float = atan2(
					vertical_difference,
					maxf(horizontal_difference.length(), 0.001)
				)

				pistol_recoil.set_aim_pitch(aim_pitch)
			else:
				pistol_recoil.set_aim_pitch(0.0)
		###### Aim Pitch 

		if target != Vector3.ZERO:
			var aim_direction := target - global_position
			aim_direction.y = 0.0

			if aim_direction.length_squared() > 0.0001:
				rotation.y = lerp_angle(
					rotation.y,
					atan2(aim_direction.x, aim_direction.z),
					12.0 * delta
				)

		previous_position = global_position
		return
	_apply_gravity(delta)
	if is_punching:
		agent.velocity = Vector3.ZERO
		velocity.x = 0.0
		velocity.z = 0.0
		previous_position = global_position
		return
	if InteractionSystem.update_pending(delta):
		previous_position = global_position
		return
	if is_instance_valid(_navigation_door_waiting):
		if not _navigation_door_waiting.is_ready_for_navigation():
			agent.velocity = Vector3.ZERO
			velocity.x = 0.0
			velocity.z = 0.0
			previous_position = global_position
			return
		_navigation_door_waiting = null
		stuck_time = 0.0
		agent.target_position = final_target
	if is_using_short_escape:
		_update_short_escape(delta)
		previous_position = global_position
		return
	if is_using_detour:
		if detour_points.size() > 0:
			if _horizontal_distance(
				global_position,
				detour_points[detour_index]
			) <= detour_reach_distance:
				detour_index += 1
				if detour_index >= detour_points.size():
					detour_points.clear()
					detour_index = 0
					is_using_detour = false
					stuck_time = 0.0
					agent.target_position = final_target
				else:
					agent.target_position = detour_points[detour_index]
	elif (
		not is_using_detour
		and _horizontal_distance(global_position, final_target)
			<= agent.target_desired_distance
	):
		if InteractionSystem.is_following():
			agent.velocity = Vector3.ZERO
			previous_position = global_position
			return
		_stop_movement()
		previous_position = global_position
		return
	elif agent.is_navigation_finished():
		if InteractionSystem.is_following():
			agent.velocity = Vector3.ZERO
			previous_position = global_position
			return
		_stop_movement()
		if desired_movement_state == MovementState.RUN:
			change_movement_state(return_state_after_run)
		else:
			change_movement_state(MovementState.IDLE)
		previous_position = global_position
		return
	var next_position := agent.get_next_path_position()
	# link_reached can fire inside get_next_path_position().
	if is_instance_valid(_navigation_door_waiting):
		agent.velocity = Vector3.ZERO
		velocity.x = 0.0
		velocity.z = 0.0
		previous_position = global_position
		return
	var direction := next_position - global_position
	direction.y = 0.0
	if direction.length_squared() > 0.0001:
		direction = direction.normalized()
		var target_angle := atan2(direction.x, direction.z)
		rotation.y = lerp_angle(rotation.y, target_angle, 5.0 * delta)
	else:
		direction = Vector3.ZERO
	agent.velocity = direction * move_speed
	_update_stuck_state(delta)
	path_drawer.update_path_display(self, agent)
	previous_position = global_position
func _on_navigation_link_reached(details: Dictionary) -> void:
	var link_node := details.get("owner") as NavigationLink3D
	if link_node == null:
		return
	var door_node := link_node.get_parent()
	if not door_node.has_method("needs_navigation_open"):
		return
	if door_node.needs_navigation_open():
		_navigation_door_waiting = door_node
		door_node.open_door()


func _get_movement_speed(state: MovementState) -> float:
	match state:
		MovementState.WALK:
			return walk_speed
		MovementState.RUN:
			return run_speed
		MovementState.CROUCH_WALK:
			return crouch_walk_speed
		_:
			return 0.0
func _get_collision_radius() -> float:
	if collision_shape.shape is CapsuleShape3D:
		var capsule := collision_shape.shape as CapsuleShape3D
		return capsule.radius
	return 0.3
func _apply_gravity(delta: float):
	if not is_on_floor():
		velocity.y -= 9.8 * delta
	elif velocity.y < 0.0:
		velocity.y = 0.0
func _on_safe_velocity_computed(new_safe_velocity: Vector3):
	if is_instance_valid(active_hideout) or hideout_transitioning:
		return
	if is_ragdoll_active:
		return
	if is_pistol_aiming or is_sniper_aiming:
		return
	if is_punching:
		return
	var applied_velocity: Vector3 = new_safe_velocity
	if is_using_short_escape:
		applied_velocity = short_escape_velocity
	velocity.x = applied_velocity.x
	velocity.z = applied_velocity.z
	move_and_slide()
	_update_movement_state()
	_update_animation_speed()
func _update_stuck_state(delta: float):
	var moved_distance := _horizontal_distance(global_position, previous_position)
	var active_target := final_target
	if is_using_detour and not detour_points.is_empty():
		active_target = detour_points[detour_index]
	var wants_to_move := _horizontal_distance(
		global_position,
		active_target
	) > agent.target_desired_distance
	if wants_to_move and moved_distance < stuck_move_threshold:
		stuck_time += delta
	else:
		stuck_time = 0.0
	if stuck_time >= stuck_time_limit:
		stuck_time = 0.0
		if not is_using_detour:
			_create_detour()
func _create_detour():
	#Detour requested
	var navigation_map := agent.get_navigation_map()
	if not navigation_map.is_valid():
		return
	var next_position := agent.get_next_path_position()
	var path_direction := next_position - global_position
	path_direction.y = 0.0
	if path_direction.length_squared() <= 0.0001:
		return
	path_direction = path_direction.normalized()
	var blocking_line := _get_blocking_collision_line()
	var planned_path: Array[Vector3] = DetourPlanner.find_path(
		self,
		collision_shape,
		agent,
		final_target,
		path_direction,
		blocking_line
	)
	if planned_path.is_empty():
		if short_escape_attempts >= 2:
			#SHORT ESCAPE: RETRY LIMIT REACHED
			_stop_movement()
			return
		var escape_path: Array[Vector3] = DetourPlanner.find_short_escape(
			self,
			collision_shape,
			agent,
			path_direction
		)
		if escape_path.is_empty():
			#SHORT ESCAPE: SEARCH FAILED
			_stop_movement()
			return
		short_escape_attempts += 1
		short_escape_points = escape_path
		short_escape_index = 0
		short_escape_stuck_time = 0.0
		short_escape_velocity = Vector3.ZERO
		is_using_short_escape = true
		agent.velocity = Vector3.ZERO
		#SHORT ESCAPE: STARTED
		return
	#DETOUR FOUND, planned_path
	detour_points = planned_path
	detour_index = 0
	is_using_detour = true
	agent.target_position = detour_points[0]
func _get_blocking_collision_line() -> PackedVector3Array:
	return DetourPlanner.get_blocking_collision_line(self, collision_shape)

func _set_movement_target(target: Vector3, preserve_recovery: bool = false, is_npc_target: bool = false) -> void:
	if not preserve_recovery:
		_navigation_door_waiting = null
	var navigation_map := agent.get_navigation_map()
	if not navigation_map.is_valid():
		return
	if NavigationServer3D.map_get_iteration_id(navigation_map) == 0:
		return
	target = NavigationServer3D.map_get_closest_point(navigation_map, target)
	if not is_npc_target:
		target = DetourPlanner.find_safe_target(self, collision_shape, agent, target)
	final_target = target
	if preserve_recovery:
		if not is_using_detour and not is_using_short_escape:
			agent.target_position = final_target
		return
	is_using_detour = false
	detour_points.clear()
	detour_index = 0
	_clear_short_escape()
	short_escape_attempts = 0
	stuck_time = 0.0
	agent.target_position = final_target
func _stop_movement():
	_navigation_door_waiting = null
	agent.velocity = Vector3.ZERO
	agent.target_position = global_position
	final_target = global_position
	is_using_detour = false
	detour_points.clear()
	detour_index = 0
	stuck_time = 0.0
	_clear_short_escape()
	short_escape_attempts = 0
	velocity.x = 0.0
	velocity.z = 0.0
	path_drawer.clear()

func enter_hideout(hideout: Node3D) -> void:
	InteractionSystem.cancel_pending()
	_stop_movement()
	active_hideout = hideout
	_hideout_original_collision_layer = collision_layer
	_hideout_original_collision_mask = collision_mask
	collision_layer = 0
	collision_mask = 0
	collision_shape.set_deferred("disabled", true)
	agent.avoidance_enabled = false
	$Visual.visible = false
	# Pause skeletal animation while the player is hidden.
	if is_instance_valid(animation_controller.animation_player):
		animation_controller.animation_player.pause()
	path_drawer.clear()


func leave_hideout() -> void:
	# Resume from a stable locomotion pose, not the paused action frame.
	if not is_ragdoll_active:
		if is_sniper_aiming:
			animation_controller.play_action(
				CharacterAnimationController.Action.CROUCH_RIFLE, 0.0
			)
		elif is_pistol_aiming:
			_play_pistol_aim_animation()
		else:
			var idle_action := (
				CharacterAnimationController.Action.CROUCH_IDLE
				if is_crouched()
				else CharacterAnimationController.Action.IDLE
			)
			animation_controller.play_action(idle_action, 0.0)
	$Visual.visible = true
	collision_layer = _hideout_original_collision_layer
	collision_mask = _hideout_original_collision_mask
	collision_shape.set_deferred("disabled", false)
	agent.avoidance_enabled = true
	active_hideout = null
	_stop_movement()


func _unhandled_input(event):
	if hideout_transitioning:
		# The second click of a double-click can arrive while the door animates.
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed and event.double_click:
				_hideout_exit_run_requested = true
				get_viewport().set_input_as_handled()
		return
	if is_instance_valid(active_hideout):
		if event.is_action_pressed("move_interact"):
			_handle_left_click()
			get_viewport().set_input_as_handled()
		return
	if is_ragdoll_active:
		return
	if is_punching:
		return
	if is_sniper_aiming:
		if event.is_action_pressed("cancel_action"):
			set_sniper_aim(false)
			get_viewport().set_input_as_handled()
			return
		if event.is_action_pressed("move_interact"):
			_fire_sniper()
			get_viewport().set_input_as_handled()
			return
		if event.is_action_pressed("crouch"):
			get_viewport().set_input_as_handled()
			return
	if is_pistol_aiming:
		if event.is_action_pressed("cancel_action"):
			set_pistol_aim(false)
			get_viewport().set_input_as_handled()
			return

		if event.is_action_pressed("move_interact"):
			_fire_pistol()
			get_viewport().set_input_as_handled()
			return

		if event.is_action_pressed("crouch"):
			toggle_crouch()
			get_viewport().set_input_as_handled()
			return

	if event.is_action_pressed("knockout"):
		InteractionSystem.select_action(
			InteractionSystem.Action.KNOCKOUT
		)
		return

	if event.is_action_pressed("garrote"):
		InteractionSystem.select_action(
			InteractionSystem.Action.GARROTE
		)
		return

	if event.is_action_pressed("crouch"):
		toggle_crouch()
		return

	if event.is_action_pressed("move_interact"):
		_handle_left_click()
		return

	if event.is_action_pressed("cancel_action"):
		if InteractionSystem.has_active_command(self):
			InteractionSystem.cancel_pending()
			_stop_movement()
		else:
			InteractionSystem.clear_selected_action()

		return

func _handle_left_click():
	var leaving_hideout := is_instance_valid(active_hideout)
	var result: Dictionary = {}
	var hideout_initial_double := false
	if leaving_hideout:
		# Capture click timing BEFORE awaiting the door animation.
		var exit_click_time := Time.get_ticks_msec() / 1000.0
		hideout_initial_double = exit_click_time - last_click_time < double_click_threshold
		last_click_time = exit_click_time
		_hideout_exit_run_requested = false
		var camera := get_viewport().get_camera_3d()
		if camera == null:
			return
		result = InteractionSystem.raycast(
			camera, get_viewport().get_mouse_position(), 1000, [get_rid()]
		)
		if result.is_empty():
			return
		var clicked_object := _find_gameplay_object(result.collider)
		var old_hideout := active_hideout
		var requested_door: Node3D = null
		if clicked_object is Node3D and old_hideout.is_connected_hideout(clicked_object):
			requested_door = clicked_object
		else:
			requested_door = old_hideout.choose_hideout_exit(self, result.position)
		var exit_succeeded: bool = await old_hideout.exit_hideout(self, requested_door)
		if not exit_succeeded:
			_hideout_exit_run_requested = false
			return
		if clicked_object == requested_door:
			_hideout_exit_run_requested = false
			return
		# Aiming and movement are mutually exclusive. Exit, but don't queue a move.
		if is_pistol_aiming or is_sniper_aiming:
			_hideout_exit_run_requested = false
			return
	var now := Time.get_ticks_msec() / 1000.0
	var is_double_click := now - last_click_time < double_click_threshold
	if leaving_hideout:
		is_double_click = hideout_initial_double or _hideout_exit_run_requested
		_hideout_exit_run_requested = false
	last_click_time = now
	if not leaving_hideout:
		result = InteractionSystem.raycast(
			get_viewport().get_camera_3d(),
			get_viewport().get_mouse_position(),
			1000,
			[get_rid()]
		)
	if result.is_empty():
		return
	InteractionSystem.cancel_pending()
	var was_crouched := (
		movement_state == MovementState.CROUCH_IDLE
		or movement_state == MovementState.CROUCH_WALK
	)
	if is_double_click:
		if was_crouched:
			return_state_after_run = MovementState.CROUCH_IDLE
		else:
			return_state_after_run = MovementState.IDLE
		desired_movement_state = MovementState.RUN
	else:
		if return_state_after_run == MovementState.CROUCH_IDLE:
			desired_movement_state = MovementState.CROUCH_WALK
		else:
			desired_movement_state = MovementState.WALK
	if was_crouched and not is_double_click:
		change_movement_state(MovementState.CROUCH_WALK)
	else:
		change_movement_state(desired_movement_state)
	_set_movement_target(result.position)
	var collider: Node = result.collider
	var target := _find_gameplay_object(collider)
	if target != null:
		InteractionSystem.begin_pending(self, target)

func _process(_delta):
	var hovered_control := get_viewport().gui_get_hovered_control()
	if hovered_control != null:
		HoverSystem.clear_hover()
		return
	var result := InteractionSystem.raycast(
		get_viewport().get_camera_3d(),
		get_viewport().get_mouse_position(),
		1000
	)
	if result.is_empty():
		HoverSystem.clear_hover()
		return
	var collider: Node = result.collider
	var target := _find_gameplay_object(collider)
	if target != null:
		HoverSystem.set_hover_target(target)
	else:
		HoverSystem.clear_hover()
func _find_gameplay_object(node: Node) -> Node:
	var current := node
	while current != null:
		if "interactable" in current:
			return current
		current = current.get_parent()
	return null
func _horizontal_distance(point_a: Vector3, point_b: Vector3) -> float:
	return Vector2(
		point_a.x,
		point_a.z
	).distance_to(
		Vector2(
			point_b.x,
			point_b.z
		)
	)
func _update_movement_state():
	var speed = Vector2(
		velocity.x,
		velocity.z
	).length()
	var crouched := (
		movement_state == MovementState.CROUCH_IDLE
		or movement_state == MovementState.CROUCH_WALK
	)
	if crouched:
		if speed > 0.1:
			change_movement_state(MovementState.CROUCH_WALK)
		else:
			change_movement_state(MovementState.CROUCH_IDLE)
	else:
		if speed > 0.1:
			change_movement_state(desired_movement_state)
		else:
			if agent.is_navigation_finished():
				change_movement_state(return_state_after_run)
func _set_player_height(height: float):
	var capsule := collision_shape.shape as CapsuleShape3D
	if capsule == null:
		return
	capsule.height = height
	collision_shape.position.y = height * 0.5
func change_movement_state(new_state: MovementState):
	if movement_state == new_state:
		return
	movement_state = new_state
	var data = MOVEMENT_DATA[movement_state]
	move_speed = _get_movement_speed(movement_state)
	if not is_pistol_aiming and not is_sniper_aiming:
		animation_controller.play_action(data["action"])
	_set_player_height(data.height)
	agent.height = data.height
	movement_state_changed.emit(movement_state)
func take_damage(amount: int):
	current_health = max(current_health - amount, 0)
	health_changed.emit(current_health, max_health)
func heal(amount: int):
	current_health = min(current_health + amount, max_health)
	health_changed.emit(current_health, max_health)
func _update_animation_speed() -> void:
	if is_pistol_aiming or is_sniper_aiming:
		return
	var action: CharacterAnimationController.Action = MOVEMENT_DATA[movement_state]["action"]
	if movement_state == MovementState.IDLE or movement_state == MovementState.CROUCH_IDLE:
		animation_controller.play_action(action)
		return
	var real_velocity := get_real_velocity()
	var actual_speed := Vector2(real_velocity.x, real_velocity.z).length()
	if actual_speed <= 0.05:
		return
	animation_controller.play_action(action, -1.0, actual_speed)
func _update_short_escape(delta: float) -> void:
	var moved_distance := _horizontal_distance(
		global_position,
		previous_position
	)
	if moved_distance < 0.005:
		short_escape_stuck_time += delta
	else:
		short_escape_stuck_time = 0.0
	if short_escape_stuck_time >= 0.25:
		#SHORT ESCAPE: MOVEMENT BLOCKED
		_finish_short_escape()
		return
	while short_escape_index < short_escape_points.size():
		var target: Vector3 = short_escape_points[short_escape_index]
		if _horizontal_distance(global_position, target) > 0.04:
			break
		short_escape_index += 1
	if short_escape_index >= short_escape_points.size():
		#SHORT ESCAPE: COMPLETED
		_finish_short_escape()
		return
	var direction: Vector3 = (
		short_escape_points[short_escape_index] - global_position
	)
	direction.y = 0.0
	var remaining_distance: float = direction.length()
	direction = direction.normalized()
	var target_angle := atan2(direction.x, direction.z)
	rotation.y = lerp_angle(rotation.y, target_angle, 5.0 * delta)
	var allowed_speed: float = minf(
		move_speed,
		remaining_distance / maxf(delta, 0.0001)
	)
	short_escape_velocity = direction * allowed_speed
	agent.velocity = short_escape_velocity
func _finish_short_escape() -> void:
	_clear_short_escape()
	stuck_time = 0.0
	agent.velocity = Vector3.ZERO
	agent.target_position = final_target
func _clear_short_escape() -> void:
	is_using_short_escape = false
	short_escape_points.clear()
	short_escape_index = 0
	short_escape_velocity = Vector3.ZERO
	short_escape_stuck_time = 0.0

func play_knockout_punch(target: Node3D) -> void:
	if is_punching:
		return

	if not animation_controller.has_action(CharacterAnimationController.Action.PUNCH):
		push_warning("Punch animation not found.")
		return

	_stop_movement()

	# بازیکن رو به گارد قرار می‌گیرد.
	var direction := target.global_position - global_position
	direction.y = 0.0

	if direction.length_squared() > 0.0001:
		rotation.y = atan2(direction.x, direction.z)

	is_punching = true

	animation_controller.play_action(CharacterAnimationController.Action.PUNCH, 0.0)

func _on_player_animation_finished(animation_name: StringName) -> void:
	var punch_animation := animation_controller.get_animation(CharacterAnimationController.Action.PUNCH)
	var garrote_animation := animation_controller.get_animation(CharacterAnimationController.Action.GARROTE)
	if animation_name != punch_animation and animation_name != garrote_animation:
		return

	if not is_punching:
		return

	is_punching = false

	var idle_action := CharacterAnimationController.Action.IDLE

	if is_crouched():
		idle_action = CharacterAnimationController.Action.CROUCH_IDLE

	animation_controller.play_action(idle_action)

func play_garrote(target: Node3D) -> void:
	if is_punching:
		return

	if not animation_controller.has_action(CharacterAnimationController.Action.GARROTE):
		push_warning("Garrote animation not found.")
		return

	_stop_movement()

	# فاصله مناسب بازیکن از گارد
	const GARROTE_DISTANCE := 0.70

	var direction_to_guard := target.global_position - global_position
	direction_to_guard.y = 0.0

	if direction_to_guard.length_squared() > 0.0001:
		direction_to_guard = direction_to_guard.normalized()

		# تنظیم فاصله بازیکن از گارد
		var desired_position := target.global_position - direction_to_guard * GARROTE_DISTANCE
		desired_position.y = global_position.y

		global_position = desired_position

		# چرخاندن بازیکن به سمت گارد
		var facing_direction := target.global_position - global_position
		facing_direction.y = 0.0

		if facing_direction.length_squared() > 0.0001:
			rotation.y = atan2(facing_direction.x, facing_direction.z)

	# قفل کردن حرکت بازیکن هنگام اجرای انیمیشن
	is_punching = true

	animation_controller.play_action(CharacterAnimationController.Action.GARROTE, 0.0)

func activate_ragdoll(
		hit_direction: Vector3 = Vector3.ZERO,
		impulse_strength: float = 0.0
) -> void:
	var driver := find_child("PhysicalBoneSimulator3D", true, false) as PhysicalBoneSimulator3D
	if driver == null or not driver.has_method("start_ragdoll"):
		push_warning("Player RagdollDriver not found.")
		return

	is_ragdoll_active = true
	_stop_movement()
	velocity = Vector3.ZERO
	agent.avoidance_enabled = false
	collision_shape.set_deferred("disabled", true)

	if animation_controller.animation_player:
		animation_controller.animation_player.stop()

	driver.start_ragdoll(hit_direction, impulse_strength)

func _setup_ragdoll_collision_exceptions() -> void:
	var driver := find_child("PhysicalBoneSimulator3D", true, false) as PhysicalBoneSimulator3D
	if driver == null:
		return

	for bone in driver.find_children("*", "PhysicalBone3D", true, false):
		var physical_bone := bone as PhysicalBone3D
		if physical_bone == null:
			continue

		add_collision_exception_with(physical_bone)
		physical_bone.add_collision_exception_with(self)

func toggle_pistol_aim() -> void:
	if is_ragdoll_active or is_punching:
		return

	if is_pistol_aiming:
		return

	set_pistol_aim(true)


func set_pistol_aim(enabled: bool) -> void:
	if enabled and is_sniper_aiming:
		set_sniper_aim(false)
	if is_pistol_aiming == enabled:
		return

	if enabled:
		if pistol_pivot == null:
			push_warning("Pistol WeaponPivot not found.")
			return

		_stop_movement()
		InteractionSystem.clear_selected_action()

		is_pistol_aiming = true
		pistol_pivot.visible = true

		CursorManager.set_action_state(CursorManager.CursorState.AIM)

		_play_pistol_aim_animation()
	else:
		is_pistol_aiming = false

		if is_instance_valid(pistol_recoil):
			pistol_recoil.set_aim_pitch(0.0)

		CursorManager.clear_action_state()
		weapon_preview.clear()

		if pistol_pivot != null:
			pistol_pivot.visible = false

		var movement_action: CharacterAnimationController.Action = MOVEMENT_DATA[movement_state]["action"]
		animation_controller.play_action(movement_action)

	pistol_aim_changed.emit(is_pistol_aiming)


func _on_pistol_interaction_action_changed(action: InteractionSystem.Action) -> void:
	if is_pistol_aiming and action != InteractionSystem.Action.NORMAL:
		set_pistol_aim(false)
	if is_sniper_aiming and action != InteractionSystem.Action.NORMAL:
		set_sniper_aim(false)

func toggle_sniper_aim() -> void:
	if is_ragdoll_active or is_punching:
		return
	set_sniper_aim(not is_sniper_aiming)

func set_sniper_aim(enabled: bool) -> void:
	if is_sniper_aiming == enabled:
		return
	if enabled:
		if is_pistol_aiming:
			set_pistol_aim(false)
		if not is_instance_valid(sniper_pivot) or not is_instance_valid(sniper_muzzle):
			push_warning("SniperAttachment / SniperMuzzle not found.")
			return
		if not animation_controller.has_action(CharacterAnimationController.Action.CROUCH_RIFLE):
			push_warning("CROUCH_RIFLE action/animation not found in CharacterAnimationController.")
			return
		_stop_movement()
		InteractionSystem.clear_selected_action()
		if not is_crouched():
			change_movement_state(MovementState.CROUCH_IDLE)
		is_sniper_aiming = true
		sniper_pivot.visible = true
		CursorManager.set_action_state(CursorManager.CursorState.AIM)
		animation_controller.play_action(CharacterAnimationController.Action.CROUCH_RIFLE)
	else:
		is_sniper_aiming = false
		if is_instance_valid(sniper_pivot):
			sniper_pivot.visible = false
		weapon_preview.clear()
		CursorManager.clear_action_state()
		var movement_action: CharacterAnimationController.Action = MOVEMENT_DATA[movement_state]["action"]
		animation_controller.play_action(movement_action)
	sniper_aim_changed.emit(is_sniper_aiming)

func _apply_character_visual() -> void:
	var appearance_id := int(character_appearance)

	if appearance_id < 0 or appearance_id >= APPEARANCE_SCENES.size():
		push_error("Invalid Player Character Appearance.")
		return

	var is_female := appearance_id >= CharacterAppearance.FEMALE_CASUAL
	var gender_index := 1 if is_female else 0

	var collision := $CollisionShape3D
	var capsule := collision.shape.duplicate() as CapsuleShape3D
	capsule.height = 1.60 if is_female else 1.75
	collision.shape = capsule
	collision.position.y = capsule.height / 2.0

	var old_visual := get_node_or_null("Visual") as Node3D

	if old_visual == null:
		push_error("Player Visual node not found.")
		return

	var new_visual := CHARACTER_VISUALS[gender_index].instantiate() as Node3D

	if new_visual == null:
		push_error("Could not instantiate Player Visual.")
		return

	var skeleton := new_visual.find_child(
		"Skeleton3D", true, false
	) as Skeleton3D

	if skeleton == null:
		push_error("Player Skeleton3D not found.")
		new_visual.free()
		return

	var new_appearance := APPEARANCE_SCENES[appearance_id].instantiate()

	if new_appearance == null:
		push_error("Could not instantiate Player Appearance.")
		new_visual.free()
		return

	var old_appearance := skeleton.get_node_or_null("Appearance")

	if old_appearance != null:
		skeleton.remove_child(old_appearance)
		old_appearance.free()

	new_appearance.name = "Appearance"
	skeleton.add_child(new_appearance)

	var saved_transform := old_visual.transform

	remove_child(old_visual)
	old_visual.queue_free()

	new_visual.name = "Visual"
	add_child(new_visual)
	new_visual.transform = saved_transform

	pistol_recoil = new_visual.find_child("PistolRecoil", true, false) as PistolRecoil
	sniper_recoil = new_visual.find_child("SniperRecoil", true, false) as SniperRecoil

	animation_controller.refresh_animation_player()
	animation_player = animation_controller.animation_player

	animation_controller.configure_gender(
		CharacterAnimationController.Set.FEMALE
		if is_female
		else CharacterAnimationController.Set.MALE
	)

	if animation_player == null:
		push_error("Player AnimationPlayer not found.")
	
	pistol_pivot = new_visual.find_child(
		"WeaponPivot", true, false
	) as Node3D

	pistol_muzzle = new_visual.find_child(
		"Muzzle", true, false
	) as Marker3D

	if pistol_pivot != null:
		pistol_pivot.visible = false

	var sniper_attachment := new_visual.find_child("SniperAttachment", true, false) as BoneAttachment3D

	if sniper_attachment != null:
		sniper_attachment.visible = true

		sniper_pivot = sniper_attachment.find_child("WeaponPivot", true, false) as Node3D
	else:
		sniper_pivot = null

	sniper_muzzle = new_visual.find_child("SniperMuzzle", true, false) as Marker3D

	if sniper_pivot != null:
		sniper_pivot.visible = false

func _fire_pistol() -> void:
	if not is_pistol_aiming or pistol_muzzle == null:
		return

	var now := Time.get_ticks_msec() / 1000.0

	if not is_instance_valid(pistol_recoil):
		push_error("PistolRecoil is missing. Cannot fire.")
		return

	if now - last_pistol_shot_time < pistol_recoil.total_duration:
		return
	
	if pistol_total_ammo <= 0:
		return

	if pistol_aim_target == Vector3.ZERO:
		return

	var origin := pistol_muzzle.global_position
	var direction := pistol_aim_target - origin

	if direction.length_squared() < 0.0001:
		return

	direction = direction.normalized()

	pistol_total_ammo -= 1
	last_pistol_shot_time = now

	pistol_ammo_changed.emit(pistol_total_ammo)

	if is_instance_valid(pistol_recoil):
		pistol_recoil.fire()

	var result := _fire_weapon_bullet(origin, direction, pistol_range, 1.0)
	pistol_fired.emit(result["position"], result["collider"])

func _fire_sniper() -> void:
	if not _can_fire_sniper() or not is_instance_valid(sniper_muzzle):
		return
	if sniper_aim_target == Vector3.ZERO:
		return
	var origin := sniper_muzzle.global_position
	var direction := sniper_aim_target - origin
	if direction.length_squared() < 0.0001:
		return
	direction = direction.normalized()

	last_sniper_shot_time = Time.get_ticks_msec() / 1000.0
	sniper_recoil.fire()

	var result := _fire_weapon_bullet(origin, direction, sniper_range, sniper_impact_multiplier)
	sniper_fired.emit(result["position"], result["collider"])

func _fire_weapon_bullet(origin: Vector3, direction: Vector3,
		bullet_range: float, impact_multiplier: float) -> Dictionary:
	var end_point := origin + direction * bullet_range
	var query := PhysicsRayQueryParameters3D.create(
		origin, end_point, 0xFFFFFFFF & ~(1 << 7)
	)
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return {"position": end_point, "collider": null}

	var hit_position: Vector3 = hit.position
	var collider: Object = hit.collider
	# Existing bullet VFX deliberately remain disabled.
	if collider is CharacterBody3D and collider.has_method("kill_from_bullet"):
		collider.call("kill_from_bullet", direction, impact_multiplier)
	return {"position": hit_position, "collider": collider}

func _play_pistol_aim_animation() -> void:
	var pistol_action: CharacterAnimationController.Action = (
		CharacterAnimationController.Action.CROUCH_PISTOL
		if is_crouched()
		else CharacterAnimationController.Action.PISTOL
	)

	animation_controller.play_action(pistol_action)

func _spawn_bullet_impact(hit_position: Vector3,
	hit_normal: Vector3, is_blood: bool) -> void:
	var impact_scene: PackedScene = BULLET_BLOOD_IMPACT if is_blood else BULLET_DUST_IMPACT
	var impact_effect := impact_scene.instantiate() as BulletImpact

	if impact_effect == null:
		return

	get_tree().current_scene.add_child(impact_effect)

	impact_effect.global_position = hit_position + hit_normal * 0.02
	impact_effect.global_basis = Basis(
		Quaternion(Vector3.UP, hit_normal.normalized())
	)

	impact_effect.play_impact()

func _can_fire_sniper() -> bool:
	if not is_sniper_aiming:
		return false

	if not is_crouched():
		return false

	if is_ragdoll_active or is_punching:
		return false

	if sniper_recoil == null:
		return false

	var now := Time.get_ticks_msec() / 1000.0

	if now - last_sniper_shot_time < sniper_recoil.total_duration:
		return false

	return true
#=============================
# Hideout Lines functions
#=============================
func show_hideout_overlay(doors: Array[Node3D]) -> void:
	if hideout_overlay == null:
		return

	var camera := get_viewport().get_camera_3d()
	hideout_overlay.visible = true
	hideout_overlay.set_data(doors, camera)

func hide_hideout_overlay() -> void:
	if hideout_overlay == null:
		return

	hideout_overlay.visible = false
	hideout_overlay.clear_data()