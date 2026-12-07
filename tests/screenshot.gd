extends Node

## Captures a real screenshot of the running duel.
##   Godot --path . res://tests/screenshot.tscn
## Writes res://docs/screenshot.png and quits.

const OUT := "res://docs/screenshot.png"

var game: Game = null
var ui: GameUI = null
var _setup_done := false


func _ready() -> void:
	var packed := load("res://scenes/main.tscn")
	add_child(packed.instantiate())
	DirAccess.make_dir_recursive_absolute("res://docs")


func _process(_delta: float) -> void:
	game = get_node_or_null("Main/Game") as Game
	ui = get_node_or_null("Main/UI") as GameUI
	if game == null or ui == null:
		push_error("scene nodes missing")
		get_tree().quit(1)
		return

	if not _setup_done:
		_setup_done = true
		# Stage a firefight on the clear row so the capture shows projectiles,
		# health bars, scores and a live clock.
		game.go_offline()
		game.input_override = true
		game.forced_input = Vector2i.ZERO
		game.forced_shoot = true
		game.sim.players[0]["pos"] = Vector2(400, 208)
		game.sim.players[0]["dir"] = 0
		game.sim.players[1]["pos"] = Vector2(880, 208)
		game.sim.players[1]["dir"] = 4
		game.sim.scores = [3, 2]
		game.sim.round_left = 61.5
		game.sync_ui()
		game.queue_redraw()
		return

	# Wait for a known simulation tick so the capture is deterministic:
	# two volleys have landed (hp at half) and more shots are still in flight.
	if game.ticks_simulated < 42:
		return

	game.sync_ui()
	game.queue_redraw()

	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(OUT)
	if err != OK:
		push_error("could not save screenshot")
		get_tree().quit(1)
		return
	print("screenshot written: ", OUT, "  (", img.get_width(), "x", img.get_height(), ")")
	get_tree().quit(0)
