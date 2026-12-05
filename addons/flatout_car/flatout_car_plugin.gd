@tool
extends EditorPlugin

const CAR_SCENE := preload("res://addons/flatout_car/car.tscn")
const DEMO_SCENE := "res://demo/demo_level.tscn"

func _enter_tree() -> void:
	add_custom_type(
		"FlatoutCar",
		"RigidBody3D",
		preload("res://addons/flatout_car/car.gd"),
		null
	)
	print("FlatoutCar addon enabled. Drop car.tscn into your scene, or add a demo level.")

func _exit_tree() -> void:
	remove_custom_type("FlatoutCar")
