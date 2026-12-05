extends Node3D

# Простой HUD: скорость + статусы. Машина — узел "Car" (инстанс car.tscn).
@onready var car: RigidBody3D = $Car
var _label: Label

func _ready() -> void:
	_label = Label.new()
	_label.position = Vector2(24, 20)
	_label.add_theme_font_size_override("font_size", 34)
	_label.add_theme_color_override("font_color", Color.WHITE)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 6)
	var layer := CanvasLayer.new()
	add_child(layer)
	layer.add_child(_label)
	if car and car.has_signal("landed"):
		car.landed.connect(_on_landed)

func _process(_dt: float) -> void:
	if not is_instance_valid(car):
		return
	var spd := car.linear_velocity.length() * 3.6
	var txt := "%.0f км/ч" % spd
	if car.get("_handbrake"):
		txt += "   [РУЧНИК]"
	if car.get("_nitro"):
		txt += "   [НИТРО]"
	if car.get("_drift_amount") > 0.4:
		txt += "   ДРИФТ!"
	_label.text = txt

func _on_landed(force: float) -> void:
	if force > 0.5:
		print("Жёсткое приземление! сила=%.2f" % force)
