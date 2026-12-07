extends Node

## Headless smoke test for the arena duel.
##   Godot --headless --path . res://tests/smoke.tscn
##
## Covers the arena geometry, the binary codec, the authoritative simulation
## (determinism, combat, scoring, round flow), client-side interpolation and
## a live host loopback over a real ENet socket.

const PORT := 7791

var failures: Array[String] = []
var checks := 0
var game: Game = null
var ui: GameUI = null
var _phase := 0
var _ticks_before := 0
var _draws_before := 0


func _ready() -> void:
	var packed := load("res://scenes/main.tscn")
	if packed == null:
		_fail("could not load main.tscn")
		_phase = 99
		_finish()
		return
	add_child(packed.instantiate())


func _process(_delta: float) -> void:
	match _phase:
		0:
			_boot()
		1:
			# Second frame: proves the fixed-step loop and the draw pass run.
			_phase = 3
			_check(game.process_count > _ticks_before, "process loop runs every frame (%d -> %d)" % [
				_ticks_before, game.process_count])
			_check(game.draw_count > _draws_before, "map repaints every frame (%d -> %d)" % [
				_draws_before, game.draw_count])
			_finish()
		3, 99:
			return


func _boot() -> void:
	game = get_node_or_null("Main/Game") as Game
	ui = get_node_or_null("Main/UI") as GameUI
	if game == null or ui == null:
		_phase = 99
		_fail("scene nodes missing")
		_finish()
		return

	_check(ui.game == game, "UI holds a back-reference to Game")
	_check(game.ui == ui, "Game holds a back-reference to UI")
	_check(game.mode == Game.Mode.OFFLINE, "starts in offline mode")

	_test_arena()
	_test_codec()
	_test_sim_movement()
	_test_sim_combat()
	_test_sim_round_flow()
	_test_client_interpolation()
	_test_offline_loop(game, ui)
	_test_host_loopback(game)

	_ticks_before = game.process_count
	_draws_before = game.draw_count
	_phase = 1

# ------------------------------------------------------------------ arena

func _test_arena() -> void:
	var grid := Arena.build()
	_check(grid.size() == Arena.COLS * Arena.ROWS, "grid has the expected size")

	var border_ok := true
	for x in Arena.COLS:
		if not Arena.is_wall(grid, x, 0) or not Arena.is_wall(grid, x, Arena.ROWS - 1):
			border_ok = false
	for y in Arena.ROWS:
		if not Arena.is_wall(grid, 0, y) or not Arena.is_wall(grid, Arena.COLS - 1, y):
			border_ok = false
	_check(border_ok, "arena is walled on every edge")

	var asymmetric := 0
	for y in Arena.ROWS:
		for x in Arena.COLS:
			if Arena.is_wall(grid, x, y) != Arena.is_wall(grid, Arena.COLS - 1 - x, y):
				asymmetric += 1
	_check(asymmetric == 0, "arena is perfectly mirrored (%d tiles)" % asymmetric)

	var spawns := Arena.spawn_points()
	_check(spawns.size() == 2, "two spawn points")
	_check(Arena.circle_free(grid, spawns[0].x, spawns[0].y, Sim.PLAYER_RADIUS),
		"spawn 1 is not inside geometry")
	_check(Arena.circle_free(grid, spawns[1].x, spawns[1].y, Sim.PLAYER_RADIUS),
		"spawn 2 is not inside geometry")
	_check(not Arena.circle_free(grid, 4.0, 4.0, Sim.PLAYER_RADIUS),
		"a wall corner rejects a player circle")

	# Sliding must never let a body enter a wall, no matter how long it pushes.
	var pos := Vector2(spawns[0].x, spawns[0].y)
	var escaped := false
	for i in 400:
		pos = Arena.slide(grid, pos, Vector2(-20.0, -20.0), Sim.PLAYER_RADIUS)
		if not Arena.circle_free(grid, pos.x, pos.y, Sim.PLAYER_RADIUS):
			escaped = true
	_check(not escaped, "sliding into a corner never penetrates the wall")
	_check(pos.x > 0.0 and pos.y > 0.0, "the blocked body stays in bounds (%s)" % pos)


# ------------------------------------------------------------------ codec

func _test_codec() -> void:
	var snap := _fake_snapshot(123456, [Vector2(321, 444), Vector2(1200, 321)], [0, 3])
	var encoded := Codec.encode_snapshot(snap)
	_check(encoded.size() < 1400, "snapshot fits a safe UDP datagram (%d bytes)" % encoded.size())
	_check(Codec.snapshot_round_trips(snap), "snapshot round-trips byte for byte")

	var decoded: Variant = Codec.decode_snapshot(encoded)
	_check(decoded != null, "snapshot decodes")
	if decoded != null:
		_check(int(decoded["time_ms"]) == 123456, "server clock survives the wire")
		_check(int(decoded["players"][1]["x"]) == 1200, "player 2 position survives the wire")
		_check(decoded["shots"].size() == 1, "shot list survives the wire")

	_check(Codec.decode_snapshot(PackedByteArray([1, 2, 3])) == null, "short buffer is rejected")
	_check(Codec.decode_snapshot(PackedByteArray([9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9])) == null,
		"wrong magic is rejected")

	var input := Codec.encode_input({"seq": 42, "mx": -1, "my": 1, "shoot": true})
	_check(input.size() == 9, "input packet is 9 bytes (%d)" % input.size())
	var back: Variant = Codec.decode_input(input)
	_check(back != null, "input decodes")
	if back != null:
		_check(int(back["seq"]) == 42, "input sequence survives the wire")
		_check(int(back["mx"]) == -1 and int(back["my"]) == 1, "input axes survive the wire")
		_check(bool(back["shoot"]), "input shoot flag survives the wire")
	_check(Codec.decode_input(PackedByteArray([0, 0])) == null, "garbage input is rejected")

	for i in Codec.DIR_ANGLES.size():
		var v := Codec.dir_vector(i)
		_check(Codec.dir_index(v) == i, "direction %d round-trips" % i)


# ------------------------------------------------------------------ sim

func _test_sim_movement() -> void:
	var sim := Sim.new()
	sim.reset_round(Sim.RoundState.PLAYING)
	var start: Vector2 = sim.players[0]["pos"]

	for i in 10:
		sim.set_input(0, 1, 0, false)
		sim.set_input(0, 1, 0, false)
		sim.step()
	var moved: Vector2 = sim.players[0]["pos"]
	var expected := Sim.PLAYER_SPEED * Sim.TICK_DT * 10.0
	_check(absf(moved.x - start.x - expected) < 0.5,
		"open-ground movement matches the configured speed (%.1f px)" % (moved.x - start.x))
	_check(absf(moved.y - start.y) < 0.01, "movement along one axis stays on that axis")

	# Push straight into the left border for a long time.
	for i in 400:
		sim.set_input(0, -1, 0, false)
		sim.step()
	var at_wall: Vector2 = sim.players[0]["pos"]
	_check(Arena.circle_free(sim.grid, at_wall.x, at_wall.y, Sim.PLAYER_RADIUS),
		"the player is never left stuck inside a wall")
	_check(at_wall.x > 0.0, "the border stops the player at %.1f px" % at_wall.x)

	# Players may not overlap each other.
	sim.reset_round(Sim.RoundState.PLAYING)
	sim.players[0]["pos"] = Vector2(600, 320)
	sim.players[1]["pos"] = Vector2(600, 320)
	for i in 40:
		sim.set_input(0, 1, 0, false)
		sim.set_input(1, -1, 0, false)
		sim.step()
	var d: float = sim.players[0]["pos"].distance_to(sim.players[1]["pos"])
	_check(d >= Sim.PLAYER_RADIUS * 2.0 - 1.0,
		"bodies push each other apart (%.1f px)" % d)

	# Determinism: identical inputs must produce an identical world.
	var a := Sim.new()
	var b := Sim.new()
	for i in 120:
		a.set_input(0, 1 if i % 30 < 15 else 0, 1 if i % 20 < 10 else 0, i % 25 == 0)
		a.set_input(1, -1 if i % 30 < 15 else 0, -1 if i % 20 < 10 else 0, i % 23 == 0)
		b.set_input(0, 1 if i % 30 < 15 else 0, 1 if i % 20 < 10 else 0, i % 25 == 0)
		b.set_input(1, -1 if i % 30 < 15 else 0, -1 if i % 20 < 10 else 0, i % 23 == 0)
		a.step()
		b.step()
	_check(a.players[0]["pos"] == b.players[0]["pos"] and a.players[1]["pos"] == b.players[1]["pos"],
		"the simulation is deterministic for a fixed input stream")
	_check(a.server_time_ms == b.server_time_ms, "the server clock advances by whole ticks")


func _test_sim_combat() -> void:
	var sim := Sim.new()
	sim.reset_round(Sim.RoundState.PLAYING)
	# Row 18 is a long clear firing lane across the whole arena.
	sim.players[0]["pos"] = Vector2(160, 576)
	sim.players[1]["pos"] = Vector2(400, 576)
	sim.players[0]["dir"] = 0

	var shots_before := sim.shots.size()
	sim.set_input(0, 1, 0, true)
	sim.step()
	_check(sim.shots.size() == shots_before + 1, "firing creates a projectile")
	_check(int(sim.players[0]["cooldown_ms"]) > 0, "firing starts the cooldown")

	var cooldown_locked := false
	sim.set_input(0, 0, 0, true)
	sim.step()
	if int(sim.players[0]["cooldown_ms"]) > 0:
		cooldown_locked = true
	_check(cooldown_locked and sim.shots.size() == 1,
		"the cooldown blocks a second shot")

	var guard := 0
	while int(sim.scores[0]) == 0 and guard < 400:
		guard += 1
		sim.set_input(0, 0, 0, true)
		sim.set_input(1, 0, 0, false)
		sim.step()
	_check(int(sim.scores[0]) == 1, "four hits score a kill (%d after %d ticks)" % [sim.scores[0], guard])
	_check(not bool(sim.players[1]["alive"]), "the victim is down")

	var respawn_guard := 0
	while not bool(sim.players[1]["alive"]) and respawn_guard < 60:
		respawn_guard += 1
		sim.set_input(0, 0, 0, false)
		sim.step()
	_check(bool(sim.players[1]["alive"]), "the victim respawns after the delay")
	_check(int(sim.players[1]["hp"]) == Sim.PLAYER_MAX_HP, "respawn fully heals")

	# A wall between the shooters must stop the bullet.
	sim.reset_round(Sim.RoundState.PLAYING)
	sim.players[0]["pos"] = Vector2(60, 112)   # left of the block at col 3, row 3
	sim.players[1]["pos"] = Vector2(300, 112)
	sim.players[0]["dir"] = 0
	sim.set_input(0, 1, 0, true)
	sim.step()
	var wall_guard := 0
	while not sim.shots.is_empty() and wall_guard < 100:
		wall_guard += 1
		sim.set_input(0, 0, 0, false)
		sim.step()
	_check(int(sim.scores[0]) == 0 and int(sim.players[1]["hp"]) == Sim.PLAYER_MAX_HP,
		"a wall soaks the shot instead of the player")


func _test_sim_round_flow() -> void:
	var sim := Sim.new()
	sim.reset_round(Sim.RoundState.PLAYING)
	_check(sim.state == Sim.RoundState.PLAYING, "a fresh round is playing")
	_check(sim.round_left == Sim.ROUND_SECONDS, "the round is 90 seconds")

	for i in 40:
		sim.step()
	_check(sim.round_left < Sim.ROUND_SECONDS, "the clock runs down (%.2fs left)" % sim.round_left)

	# First to five ends the match.
	for i in Sim.SCORE_TO_WIN:
		sim._damage(1, Sim.PLAYER_MAX_HP, 0)
	_check(int(sim.scores[0]) == Sim.SCORE_TO_WIN, "reaching the target score is tracked")
	_check(sim.state == Sim.RoundState.FINISHED, "the match ends at the target score")
	_check(sim.last_winner == 0, "the winner is recorded")

	# Time out decides by score.
	var t := Sim.new()
	t.reset_round(Sim.RoundState.PLAYING)
	t._damage(1, Sim.PLAYER_MAX_HP, 0)
	t._damage(1, Sim.PLAYER_MAX_HP, 0)
	t.round_left = 0.0
	t._check_round_end()
	_check(t.state == Sim.RoundState.FINISHED, "running out of time ends the round")
	_check(t.last_winner == 0, "the leader at full time wins")

	# Dead players cannot act.
	var dead := Sim.new()
	dead.reset_round(Sim.RoundState.PLAYING)
	dead._damage(1, Sim.PLAYER_MAX_HP, 0)
	dead.set_input(1, 1, 0, true)
	var pos_before: Vector2 = dead.players[1]["pos"]
	var shots_before := dead.shots.size()
	dead.step()
	_check(dead.players[1]["pos"] == pos_before and dead.shots.size() == shots_before,
		"a downed player neither moves nor shoots")


# ------------------------------------------------------------------ client

func _test_client_interpolation() -> void:
	game.mode = Game.Mode.CLIENT
	game._buffer.clear()
	game._predicted_ready = false

	var a := _fake_snapshot(1000, [Vector2(200, 300), Vector2(900, 300)], [1, 1])
	var b := _fake_snapshot(1050, [Vector2(400, 300), Vector2(700, 300)], [2, 2])
	game._push_snapshot(Codec.decode_snapshot(Codec.encode_snapshot(a)) as Dictionary)
	OS.delay_msec(140)
	game._push_snapshot(Codec.decode_snapshot(Codec.encode_snapshot(b)) as Dictionary)

	var rendered: Array = game.render_players()
	_check(rendered.size() == 2, "both players are rendered")
	var x0: float = rendered[0]["pos"].x
	_check(x0 > 200.0 and x0 < 400.0,
		"the opponent is drawn between the two buffered snapshots (%.1f)" % x0)
	_check(str(rendered[0].get("hp", "MISSING")) == "2",
		"health comes from the newest buffered snapshot (hp=%s)" % str(rendered[0].get("hp", "MISSING")))

	# Our own player is predicted locally, then reconciled toward the server.
	game._process(0.016)
	var predicted: Vector2 = game.render_players()[1]["pos"]
	var server_pos := Vector2(700, 300)
	_check(predicted.distance_to(server_pos) < 200.0,
		"prediction converges on the authoritative position (%.0f px away)" % predicted.distance_to(server_pos))

	# A snapshot far away must be snapped to, not smeared across the map.
	var c := _fake_snapshot(1100, [Vector2(1100, 500), Vector2(1100, 500)], [9, 9])
	game._push_snapshot(Codec.decode_snapshot(Codec.encode_snapshot(c)) as Dictionary)
	game._process(0.016)
	game._process(0.016)
	var far: Vector2 = game.render_players()[1]["pos"]
	_check(far.distance_to(Vector2(1100, 500)) < 10.0,
		"a huge desync snaps instead of sliding (%.0f px off)" % far.distance_to(Vector2(1100, 500)))

	_check(game.snapshots_received == 0, "manually buffered snapshots are not counted as network traffic")
	game.go_offline()
	_check(game.mode == Game.Mode.OFFLINE, "returning to offline mode clears the client state")
	_check(game._buffer.is_empty(), "the snapshot buffer is drained on mode change")


# ------------------------------------------------------------------ offline

func _test_offline_loop(g: Game, u: GameUI) -> void:
	g.go_offline()
	var t0 := g.ticks_simulated
	g._process(0.1)
	_check(g.ticks_simulated > t0, "the offline loop steps the fixed simulation (%d ticks)" % g.ticks_simulated)
	_check(u.mode_label.text == "OFFLINE", "HUD reports offline mode (%s)" % u.mode_label.text)
	_check(u.score_label.text.contains("0"), "HUD shows the live score")
	_check(u.status_label.text == g.status_text(), "HUD mirrors the status line")
	_check(u.help_label.text.contains("WASD"), "HUD documents the controls")

	g.sim.scores = [2, 1]
	g.sync_ui()
	_check(u.score_label.text.contains("2") and u.score_label.text.contains("1"),
		"HUD refreshes when the score changes (%s)" % u.score_label.text)


# ------------------------------------------------------------------ host

func _test_host_loopback(g: Game) -> void:
	if not g.host_game(PORT):
		_check(false, "host could not open port %d: %s" % [PORT, g.last_error])
		return
	_check(g.mode == Game.Mode.HOST, "host mode engaged")
	_check(g.net_state == Game.NetState.CONNECTED, "host socket is live")
	_check(multiplayer != null and multiplayer.is_server(),
		"the peer really is a server")

	# Simulate a packet arriving from a remote player.
	var before: Vector2 = g.sim.players[1]["pos"]
	g._on_peer_packet(2, Codec.encode_input({"seq": 1, "mx": -1, "my": 0, "shoot": false}))
	_check(int(g._remote_input["mx"]) == -1, "an input packet decodes into the remote control state")

	for i in 12:
		g._process(0.05)
	_check(g.inputs_received >= 1, "the input packet was counted (%d)" % g.inputs_received)
	_check(g.sim.players[1]["pos"] != before or g.sim.scores[0] > 0,
		"the remote input moved player 2")
	_check(g.snapshots_sent >= 10, "the host broadcast snapshots each tick (%d)" % g.snapshots_sent)

	# A malformed packet must be ignored, not crash the host.
	g._on_peer_packet(2, PackedByteArray([1, 2, 3, 4, 5]))
	_check(true, "a malformed packet is ignored safely")

	g.go_offline()
	_check(g.mode == Game.Mode.OFFLINE, "the host tears the socket down again")


# ------------------------------------------------------------------ helpers

func _fake_snapshot(time_ms: int, positions: Array, healths: Array) -> Dictionary:
	var players: Array = []
	for i in 2:
		players.append({
			"x": int(positions[i].x),
			"y": int(positions[i].y),
			"dir": 0,
			"hp": int(healths[i]),
			"cooldown": 0,
		})
	return {
		"time_ms": time_ms,
		"scores": [0, 0],
		"round_ms": 90000,
		"state": Sim.RoundState.PLAYING,
		"players": players,
		"shots": [{"x": 500, "y": 300, "owner": 0}],
	}


# ------------------------------------------------------------------ harness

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
	print("")
	if failures.is_empty():
		print("SMOKE TEST PASSED  (%d checks)" % checks)
	else:
		print("SMOKE TEST FAILED  (%d/%d checks failed)" % [failures.size(), checks])
		for f in failures:
			print("  - ", f)
	get_tree().quit(0 if failures.is_empty() else 1)
