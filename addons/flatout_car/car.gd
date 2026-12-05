# car.gd — аркадный контроллер машины в духе FlatOut 2.
# Вешается на RigidBody3D (car.tscn уже настроен).
# Схема управления: W/S — газ/тормоз, A/D — руль, Space — ручник (дрифт), Shift — нитро.
extends RigidBody3D

# ================= НАСТРОЙКИ ПОД КАПОТОМ =================
@export_group("Engine")
@export var engine_power := 52.0          # ускорение, "лошадиные силы"
@export var max_speed := 46.0             # макс. скорость вперёд, м/с (~165 км/ч)
@export var max_reverse_speed := 14.0     # макс. скорость назад
@export var brake_force := 34.0           # сила рабочего тормоза
@export var nitro_multiplier := 1.7       # множитель мощности при нитро
@export var grip_forward := 9.0           # сцепление вдоль оси колёс (разгон/торможение)

@export_group("Steering")
@export var steer_speed := 2.6            # рад/сек — скорость поворота руля
@export var max_steer_angle := deg_to_rad(38.0)
@export var steer_speed_curve := 0.055    # насколько руль "затупляется" на скорости
@export var wheelbase := 2.6              # база авто (для кинематического поворота)

@export_group("Drift / Slide")
@export var grip_lateral_normal := 14.0   # боковое сцепление на асфальте (цепляет)
@export var grip_lateral_handbrake := 2.6 # боковое сцепление с ручником (скользит!)
@export var handbrake_drag := 3.0         # замедление задних колёс на ручнике
@export var drift_assist := 1.35          # контрруление-помощник: дрифт сам "доворачивается"
@export var air_control := 0.35           # управляемость в воздухе

@export_group("Suspension / Feel")
@export var downforce := 12.0             # прижимная сила (держит машину на трассе)
@export var ground_check_distance := 1.1  # дистанция проверки земли вниз
@export var body_roll := 0.14             # визуальный крен кузова в поворотах
@export var body_pitch := 0.10            # визуальная клевка при разгоне/торможении

@export_group("Camera")
@export var use_scene_camera := false     # true = НЕ создавать свою камеру, использовать current-камеру сцены
@export var camera_shake_on_impact := true
@export var speed_fov_boost := 14.0       # FOV растёт со скоростью (эффект скорости)

# ================= ССЫЛКИ СЦЕНЫ =================
@onready var chassis: Node3D = $Chassis          # визуальный кузов (креним его)
@onready var collision: CollisionShape3D = $CollisionShape3D
@onready var wheels: Array[Node3D] = [
	$Wheels/FL, $Wheels/FR, $Wheels/RL, $Wheels/RR
]
@onready var camera_pivot: SpringArm3D = $CameraPivot
@onready var camera: Camera3D = $CameraPivot/Camera3D

# ================= СОСТОЯНИЕ =================
var _steer_angle := 0.0
var _throttle := 0.0        # -1..1
var _brake := 0.0           # 0..1
var _handbrake := false
var _nitro := false
var _on_ground := false
var _ground_normal := Vector3.UP
var _speed := 0.0
var _drift_amount := 0.0    # 0..1, для эффектов
var base_fov := 75.0
var _shake := 0.0
var _prev_velocity := Vector3.ZERO

signal landed(force: float)
signal state_updated(speed_kmh: float, drifting: bool, nitro: bool)

func _ready() -> void:
	center_of_mass_mode = CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, -0.25, 0)   # низкий ЦМ = меньше переворотов
	angular_damp = 0.8
	linear_damp = 0.15
	mass = 1200.0
	if camera:
		base_fov = camera.fov
	set_physics_process(true)

# ================= ВВОД =================
func _unhandled_input(event: InputEvent) -> void:
	# Используем стандартные действия проекта; если их нет — WASD/Space через fallback ниже.
	pass

func _poll_input() -> void:
	_throttle = 0.0
	_brake = 0.0
	var steer_target := 0.0

	# Газ / тормоз
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		_throttle = 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		# Если едем вперёд — тормозим, иначе сдаём назад
		var fwd := global_transform.basis.z
		if linear_velocity.dot(fwd) > 0.5:
			_brake = 1.0
		else:
			_throttle = -1.0
	# Руль
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		steer_target = 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		steer_target = -1.0
	# Ручник / нитро
	_handbrake = Input.is_key_pressed(KEY_SPACE)
	_nitro = Input.is_key_pressed(KEY_SHIFT)

	# Плавный поворот руля + скоростная кривая
	var speed_factor := clampf(1.0 - _speed * steer_speed_curve, 0.35, 1.0)
	var max_a := max_steer_angle * speed_factor
	_steer_angle = move_toward(_steer_angle, steer_target * max_a, steer_speed * get_physics_process_delta_time())

# ================= ФИЗИКА (каждый физ. шаг) =================
func _physics_process(delta: float) -> void:
	_poll_input()
	_ground_check()
	_speed = linear_velocity.length()

	if not _on_ground:
		_apply_air_physics(delta)
		return

	var fwd := -global_transform.basis.z.normalized()
	fwd.y = 0.0
	fwd = fwd.normalized()
	var right := global_transform.basis.x.normalized()
	right.y = 0.0
	right = right.normalized()

	var v_flat := Vector3(linear_velocity.x, 0, linear_velocity.z)
	var vel_fwd := v_flat.dot(fwd)
	var vel_side := v_flat.dot(right)

	# ---------- ПРОДОЛЬНОЕ: тяга / тормоза ----------
	var power := engine_power
	if _nitro and _throttle > 0.0:
		power *= nitro_multiplier

	if _throttle > 0.0 and vel_fwd < max_speed:
		apply_central_force(fwd * power * _throttle * mass * 0.01)
	elif _throttle < 0.0 and vel_fwd > -max_reverse_speed:
		apply_central_force(fwd * power * 0.55 * _throttle * mass * 0.01)  # реверс слабее

	if _brake > 0.0:
		apply_central_force(-v_flat.normalized() * brake_force * _brake * mass * 0.01)

	if _handbrake:
		# Ручник блокирует заднюю ось — торможение задней части + доворот в занос
		var hb_imp := -v_flat * handbrake_drag * delta
		apply_impulse(hb_imp)
		var rear_local := Vector3(0, 0, -wheelbase * 0.5)
		apply_impulse(hb_imp * 0.6, rear_local)  # смещённый импульс = момент рыскания

	# Ограничение максимальной скорости
	if absf(vel_fwd) > max_speed and absf(vel_fwd) > 1.0:
		apply_central_force(-fwd * signf(vel_fwd) * (_speed - max_speed) * mass * 2.0)

	# ---------- БОКОВОЕ СЦЕПЛЕНИЕ (сердце дрифта) ----------
	var grip_side := grip_lateral_handbrake if _handbrake else grip_lateral_normal
	# На ручнике ещё и доворачиваем зад наружу поворота — красивый занос
	if _handbrake and absf(vel_fwd) > 4.0:
		var yaw_dir := signf(_steer_angle)
		apply_torque(Vector3(0, 1, 0) * yaw_dir * absf(_steer_angle) * 9.0 * mass * delta)

	# Гасим боковое скольжение пропорционально сцеплению
	var side_corr := -right * vel_side * grip_side
	# Drift assist: чем больше занос, тем сильнее машина "сама контрулит" в поворот
	_drift_amount = clampf(absf(vel_side) / max(_speed, 1.0) * 2.5, 0.0, 1.0)
	if _drift_amount > 0.15 and not _handbrake:
		side_corr *= 1.0 + drift_assist
	apply_central_force(side_corr * mass * 0.02)

	# ---------- КИНЕМАТИЧЕСКИЙ РУЛЬ (Bicycle model) ----------
	# Аркадный способ: не крутим моментом, а задаём угловую скорость как у машинки на гусеницах
	if absf(vel_fwd) > 0.3:
		var turn_rate := (vel_fwd / wheelbase) * tan(_steer_angle)
		var av := angular_velocity
		av.y = lerpf(av.y, turn_rate, 12.0 * delta)
		angular_velocity = av

	# Прижимная сила — stability on fast corners
	apply_central_force(Vector3.DOWN * downforce * (_speed / max_speed))

	# Сопротивление качению, когда без газа
	if absf(_throttle) < 0.01 and _brake < 0.01 and not _handbrake:
		apply_central_force(-v_flat.normalized() * 2.5 * mass * 0.01)

	_spin_wheels(vel_fwd, delta)
	_visual_body_motion(delta, vel_side)
	_update_camera(delta)

	emit_signal("state_updated", _speed * 3.6, _drift_amount > 0.4, _nitro)

# ================= ВОЗДУХ =================
func _apply_air_physics(delta: float) -> void:
	# Слабое управление в прыжке — как в FlatOut
	var av := angular_velocity
	var yaw_in := -_steer_angle * air_control * 3.0
	av.y = lerpf(av.y, yaw_in * minf(_speed, 20.0) * 0.05, 4.0 * delta)
	angular_velocity = av
	_spin_wheels(linear_velocity.dot(-global_transform.basis.z), delta)
	_update_camera(delta)

# ================= ЗЕМЛЯ =================
func _ground_check() -> void:
	var space := get_world_3d().direct_space_state
	var from := global_transform.origin
	var to := from + Vector3.DOWN * ground_check_distance
	var q := PhysicsRayQueryParameters3D.create(from, to, collision_mask, [get_rid()])
	q.collide_with_areas = false
	var hit := space.intersect_ray(q)
	var was := _on_ground
	_on_ground = not hit.is_empty()
	if _on_ground:
		_ground_normal = hit["normal"]
		# Тряска камеры от жёсткого приземления (было в воздухе -> стали на земле)
		if not was and camera_shake_on_impact:
			_shake = clampf(absf(linear_velocity.y) * 0.06, 0.0, 1.0)
			emit_signal("landed", _shake)

# ================= КОЛЁСА (визуал) =================
func _spin_wheels(forward_vel: float, delta: float) -> void:
	if wheels.size() < 4:
		return
	var radius := 0.36
	var spin := forward_vel / radius * delta
	for i in 4:
		var w := wheels[i]
		if w == null:
			continue
		w.rotate_x(-spin)  # локальная X колеса = ось вращения (mesh повёрнут на X)
		if i < 2:          # передние колёса поворачиваются рулём (вокруг Y)
			w.rotation.y = _steer_angle

func _visual_body_motion(delta: float, vel_side: float) -> void:
	if chassis == null:
		return
	# Крен кузова против центробежной силы + клевка от продольного ускорения
	var roll_target := clampf(vel_side * 0.012, -body_roll, body_roll)
	var accel := (linear_velocity - _prev_velocity) / maxf(delta, 0.0001)
	var pitch_target := clampf(accel.dot(-global_transform.basis.z) * 0.004, -body_pitch, body_pitch)
	_prev_velocity = linear_velocity
	chassis.rotation.z = lerpf(chassis.rotation.z, roll_target, 8.0 * delta)
	chassis.rotation.x = lerpf(chassis.rotation.x, pitch_target, 8.0 * delta)

# ================= КАМЕРА =================
func _update_camera(delta: float) -> void:
	if camera_pivot == null or camera == null:
		return
	# Лёгкое запаздывание камеры за машиной — ощущение массы
	var target_rot := transform.basis.get_euler().y
	camera_pivot.rotation.y = lerp_angle(camera_pivot.rotation.y, target_rot, 5.0 * delta)
	# Speed-based FOV
	var t := clampf(_speed / max_speed, 0.0, 1.0)
	camera.fov = lerpf(base_fov, base_fov + speed_fov_boost, t * t)
	# Тряска
	_shake = maxf(_shake - delta * 3.0, 0.0)
	if _shake > 0.001:
		camera_pivot.transform.origin += Vector3(
			randf_range(-1, 1), randf_range(-1, 1), 0) * _shake * 0.15
		camera.rotation.z = randf_range(-1, 1) * _shake * 0.03
	else:
		camera.rotation.z = lerpf(camera.rotation.z, 0.0, 10.0 * delta)
