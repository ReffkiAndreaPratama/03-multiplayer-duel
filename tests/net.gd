extends Node

## Two-process network integration test.
##   Godot --headless --path . res://tests/net.tscn
##
## This process hosts a real ENet server, then launches a second Godot process
## running res://tests/net_client.tscn. It passes only when bytes have travelled
## in BOTH directions: the child must receive snapshots (server -> client) and
## this process must receive input packets (client -> server). The child also
## drops a marker file in user:// so we know it exited happily.

const PORT := 7799
const MARKER := "user://net_client_ok.txt"
const DEADLINE_MS := 45000

var failures: Array[String] = []
var checks := 0
var game: Game = null
var ui: GameUI = null
var _phase := 0
var _started_ms := 0
var _spawned := false


func _ready() -> void:
	var packed := load("res://scenes/main.tscn")
	if packed == null:
		_fail("could not load main.tscn")
		_finish()
		return
	add_child(packed.instantiate())


func _process(_delta: float) -> void:
	match _phase:
		0:
			_boot()
		1:
			_watch()
		99:
			return


func _boot() -> void:
	game = get_node_or_null("Main/Game") as Game
	ui = get_node_or_null("Main/UI") as GameUI
	if game == null or ui == null:
		_fail("scene nodes missing")
		_finish()
		return

	var marker_path := ProjectSettings.globalize_path(MARKER)
	if FileAccess.file_exists(MARKER):
		DirAccess.remove_absolute(marker_path)

	if not game.host_game(PORT):
		_fail("could not host on port %d: %s" % [PORT, game.last_error])
		_finish()
		return
	_check(true, "host is listening on port %d" % PORT)

	var args := [
		"--path", ProjectSettings.globalize_path("res://"),
		"--quit-after", "20000",
		"res://tests/net_client.tscn",
	]
	var pid := OS.create_process(OS.get_executable_path(), args)
	if pid <= 0:
		_fail("could not launch the client process")
		_finish()
		return
	_spawned = true
	_check(true, "client process launched (pid %d)" % pid)
	_started_ms = Time.get_ticks_msec()
	_phase = 1


func _watch() -> void:
	var elapsed := Time.get_ticks_msec() - _started_ms
	var child_done := FileAccess.file_exists(MARKER)
	var client_ok := child_done and _marker_content() == "OK"
	var moved: bool = game.sim.players[1]["pos"] != game.sim.spawns[1]

	if client_ok and game.inputs_received >= 5 and game.snapshots_sent >= 20 and moved:
		_check(true, "client -> server: %d input packets received" % game.inputs_received)
		_check(true, "server -> client: %d snapshots sent" % game.snapshots_sent)
		_check(moved, "the remote player actually moved under the client's input (%s)" % str(game.sim.players[1]["pos"]))
		_finish()
		return

	if elapsed > DEADLINE_MS:
		_check(false, "network test timed out after %d ms (inputs=%d snapshots=%d moved=%s marker=%s)" % [
			elapsed, game.inputs_received, game.snapshots_sent, str(moved), _marker_content()])
		if not _spawned:
			_fail("client process was never launched")
		_finish()
		return


func _marker_content() -> String:
	if not FileAccess.file_exists(MARKER):
		return ""
	var f := FileAccess.open(MARKER, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text().strip_edges()
	f.close()
	return text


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
	_phase = 99
	if game != null:
		game.go_offline()
	print("")
	if failures.is_empty():
		print("NET TEST PASSED  (%d checks)" % checks)
	else:
		print("NET TEST FAILED  (%d/%d checks failed)" % [failures.size(), checks])
		for f in failures:
			print("  - ", f)
	get_tree().quit(0 if failures.is_empty() else 1)
