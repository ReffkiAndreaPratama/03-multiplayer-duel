extends Node

## The client half of the network integration test, launched as a second
## process by res://tests/net.tscn.
##
## Joins the host, waits until real snapshots have arrived, checks that the
## prediction/interpolation pipeline is live, drives the world with a synthetic
## input for a moment so the server has something to apply, then writes a marker
## file for the parent and exits.

const PORT := 7799
const MARKER := "user://net_client_ok.txt"
const DEADLINE_MS := 40000
const NUDGE_HOLD_MS := 1200

var failures: Array[String] = []
var checks := 0
var game: Game = null
var ui: GameUI = null
var _started_ms := 0
var _nudged := false
var _nudge_ms := 0


func _ready() -> void:
	var packed := load("res://scenes/main.tscn")
	if packed == null:
		_fail("could not load main.tscn")
		_finish()
		return
	add_child(packed.instantiate())


func _process(_delta: float) -> void:
	if game == null:
		_boot()
		return

	if not _nudged:
		if game.net_state == Game.NetState.FAILED:
			_fail("connection failed")
			_finish()
			return
		if game.snapshots_received < 15 or game._buffer.is_empty():
			_check_timeout()
			return
		_nudged = true
		_nudge_ms = Time.get_ticks_msec()
		_check(true, "received %d snapshots from the host" % game.snapshots_received)
		_check(game.display_scores().size() == 2, "decoded the score pair")
		_check(game.display_hp(0) > 0 and game.display_hp(1) > 0, "decoded both health bars")

		var rendered: Array = game.render_players()
		_check(rendered.size() == 2, "interpolation produced two players")
		var pos0: Vector2 = rendered[0]["pos"]
		_check(pos0.x >= 0.0 and pos0.x <= float(Arena.COLS * Arena.CELL),
			"the interpolated opponent is inside the arena (%.0f)" % pos0.x)

		# Drive the world with a synthetic input so the server has something
		# observable to apply (no keyboard in a headless client).
		game.input_override = true
		game.forced_input = Vector2i(-1, 0)
		game._read_keys()
		var before: Vector2 = game.render_players()[1]["pos"]
		for i in 6:
			game._step_client(0.05)
		var after: Vector2 = game.render_players()[1]["pos"]
		_check(after.x < before.x - 3.0,
			"local prediction moves with the synthetic input (%.1f -> %.1f)" % [before.x, after.x])
		return

	if Time.get_ticks_msec() - _nudge_ms < NUDGE_HOLD_MS:
		# Keep the same input flowing so the server definitely ticks on it.
		return

	if _nudged:
		game.forced_input = Vector2i.ZERO
		game.input_override = false
		_check(ui != null and ui.mode_label.text == "CLIENT", "HUD reports CLIENT mode")
		_finish()


func _boot() -> void:
	game = get_node_or_null("Main/Game") as Game
	ui = get_node_or_null("Main/UI") as GameUI
	if game == null:
		_fail("scene nodes missing")
		_finish()
		return
	_check(ui != null and ui.game == game, "client scene wired up")
	if not game.join_game("127.0.0.1", PORT):
		_fail("join failed: %s" % game.last_error)
		_finish()
		return
	_check(game.mode == Game.Mode.CLIENT, "client mode engaged")
	_check(game.net_state == Game.NetState.CONNECTING, "connection attempt started")
	_started_ms = Time.get_ticks_msec()


func _check_timeout() -> void:
	if Time.get_ticks_msec() - _started_ms > DEADLINE_MS:
		_fail("timed out waiting for snapshots (got %d)" % game.snapshots_received)
		_finish()


func _check(cond: bool, label: String) -> void:
	checks += 1
	if not cond:
		failures.append(label)
		print("FAIL  ", label)
	else:
		print("ok    ", label)


func _fail(label: String) -> void:
	failures.append(label)
	print("FAIL  ", label)


func _finish() -> void:
	var ok := failures.is_empty()
	print("")
	if ok:
		print("NET CLIENT OK  (%d checks)" % checks)
	else:
		print("NET CLIENT FAILED  (%d/%d checks failed)" % [failures.size(), checks])
		for f in failures:
			print("  - ", f)

	# Tell the parent we got this far, then exit with a matching code.
	var f := FileAccess.open(MARKER, FileAccess.WRITE)
	if f != null:
		f.store_string("OK" if ok else "FAILED")
		f.close()
	get_tree().quit(0 if ok else 1)
