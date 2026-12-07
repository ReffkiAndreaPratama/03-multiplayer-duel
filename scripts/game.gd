class_name Game
extends Node2D

## Game controller: three play modes around one authoritative simulation.
##
##  OFFLINE  local hot-seat, two keyboards on one machine
##  HOST     authoritative server, sim stepped at a fixed 20 Hz
##  CLIENT   sends input, renders buffered snapshots with interpolation and
##           predicts its own player for instant-feeling movement
##
## Networking is raw ENet datagrams (send_bytes) carrying Codec payloads, so the
## protocol is fully visible in this file and in scripts/codec.gd.

const VIEW_W := 1280
const VIEW_H := 720

const DEFAULT_PORT := 7777
const SNAPSHOT_HZ := 20
const SNAPSHOT_DT := 1.0 / float(SNAPSHOT_HZ)
const INTERP_DELAY := 0.10
const MAX_BUFFERED := 30

const COLOR_BG := Color("#0c1017")
const COLOR_FLOOR := Color("#141b25")
const COLOR_WALL := Color("#33415c")
const COLOR_WALL_TOP := Color("#4b5f85")
const COLOR_P0 := Color("#5ad1ff")
const COLOR_P1 := Color("#ff7a8a")
const COLOR_SHOT := Color("#ffd166")

enum Mode { OFFLINE, HOST, CLIENT }
enum NetState { IDLE, CONNECTING, CONNECTED, FAILED }

var mode: int = Mode.OFFLINE
var net_state: int = NetState.IDLE
var sim := Sim.new()

var self_index := 0
var port := DEFAULT_PORT
var last_error := ""

## Inputs kept between frames (keys are held, not clicked).
var _in0 := Vector2i.ZERO
var _in1 := Vector2i.ZERO
var _shoot0 := false
var _shoot1 := false

## When set, the local keyboard is ignored and these values are used instead.
## Used by the network test and by any future replay/bot tooling.
var input_override := false
var forced_input := Vector2i.ZERO
var forced_shoot := false

var _accum := 0.0
var _send_accum := 0.0
var _client_input_seq := 0
var _remote_input := {"mx": 0, "my": 0, "shoot": false}
var _buffer: Array[Dictionary] = []
var _predicted := Vector2.ZERO
var _predicted_ready := false
var _status := "Offline duel — beat the other side to 5 points."

var ui: GameUI = null
var draw_count := 0
var process_count := 0
var ticks_simulated := 0
var snapshots_sent := 0
var snapshots_received := 0
var inputs_received := 0


func _ready() -> void:
	sim.reset_round(Sim.RoundState.PLAYING)
	_predicted = sim.spawns[1]


func attach_ui(p_ui: GameUI) -> void:
	ui = p_ui
	sync_ui()


func sync_ui() -> void:
	if ui != null:
		ui.refresh(self)


# ------------------------------------------------------------------ lifecycle

func reset_match() -> void:
	sim.reset_round(Sim.RoundState.PLAYING)
	_buffer.clear()
	_predicted = sim.spawns[1]
	_predicted_ready = false
	_accum = 0.0
	sync_ui()


func go_offline() -> void:
	_teardown_peer()
	mode = Mode.OFFLINE
	net_state = NetState.IDLE
	_status = "Offline duel — beat the other side to 5 points."
	reset_match()


func host_game(new_port: int = DEFAULT_PORT) -> bool:
	_teardown_peer()
	port = new_port
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, 1)
	if err != OK:
		last_error = "Could not open port %d (code %d)." % [port, err]
		_status = last_error
		net_state = NetState.FAILED
		sync_ui()
		return false
	_bind_multiplayer()
	multiplayer.multiplayer_peer = peer
	mode = Mode.HOST
	net_state = NetState.CONNECTED
	_status = "Hosting on port %d — waiting for an opponent." % port
	reset_match()
	return true


func join_game(address: String, new_port: int = DEFAULT_PORT) -> bool:
	_teardown_peer()
	port = new_port
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(address, port)
	if err != OK:
		last_error = "Could not start the client (code %d)." % err
		_status = last_error
		net_state = NetState.FAILED
		sync_ui()
		return false
	_bind_multiplayer()
	multiplayer.multiplayer_peer = peer
	mode = Mode.CLIENT
	net_state = NetState.CONNECTING
	self_index = 1
	_buffer.clear()
	_predicted_ready = false
	_status = "Connecting to %s:%d..." % [address, port]
	sync_ui()
	return true


func _bind_multiplayer() -> void:
	var api := _scene()
	if api == null:
		last_error = "No SceneMultiplayer API available."
		return
	if not multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.connect(_on_peer_connected)
	if not multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	if not api.peer_packet.is_connected(_on_peer_packet):
		api.peer_packet.connect(_on_peer_packet)
	if not multiplayer.connected_to_server.is_connected(_on_connected):
		multiplayer.connected_to_server.connect(_on_connected)
	if not multiplayer.connection_failed.is_connected(_on_connection_failed):
		multiplayer.connection_failed.connect(_on_connection_failed)
	if not multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.connect(_on_server_disconnected)


## The scene-tree multiplayer interface; it is what actually moves our bytes.
func _scene() -> SceneMultiplayer:
	if multiplayer == null:
		return null
	return multiplayer as SceneMultiplayer


func _teardown_peer() -> void:
	if multiplayer == null:
		return
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null


func _exit_tree() -> void:
	_teardown_peer()


# ------------------------------------------------------------------ net events

func _on_peer_connected(id: int) -> void:
	if mode == Mode.HOST:
		_status = "Opponent joined (peer %d)." % id
		if sim.state == Sim.RoundState.WAITING:
			sim.reset_round(Sim.RoundState.PLAYING)
		sync_ui()


func _on_peer_disconnected(id: int) -> void:
	if mode == Mode.HOST:
		_status = "Opponent (peer %d) left." % id
		sync_ui()


func _on_connected() -> void:
	net_state = NetState.CONNECTED
	_status = "Connected. Round starts on the next snapshot."
	sync_ui()


func _on_connection_failed() -> void:
	net_state = NetState.FAILED
	_status = "Connection failed."
	_teardown_peer()
	sync_ui()


func _on_server_disconnected() -> void:
	net_state = NetState.FAILED
	_status = "Server closed the match."
	_teardown_peer()
	sync_ui()


func _on_peer_packet(peer_id: int, packet: PackedByteArray) -> void:
	if packet.is_empty():
		return
	if packet[0] == Codec.INPUT_MAGIC:
		var inp = Codec.decode_input(packet)
		if inp == null:
			return
		inputs_received += 1
		if mode == Mode.HOST:
			_remote_input = inp
		return
	if packet[0] == Codec.SNAP_MAGIC:
		var snap = Codec.decode_snapshot(packet)
		if snap == null:
			return
		snapshots_received += 1
		_push_snapshot(snap)
		if net_state == NetState.CONNECTING:
			net_state = NetState.CONNECTED
			_status = "Connected to host."
		sync_ui()


func _push_snapshot(snap: Dictionary) -> void:
	_buffer.append({"recv": float(Time.get_ticks_msec()) / 1000.0, "snap": snap})
	while _buffer.size() > MAX_BUFFERED:
		_buffer.pop_front()


# ------------------------------------------------------------------ input

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and not key.echo:
			if key.keycode == KEY_ESCAPE:
				go_offline()
				return
			if key.keycode == KEY_F1:
				go_offline()
				return
			if key.keycode == KEY_F2:
				host_game()
				return
			if key.keycode == KEY_F5:
				reset_match()
				return


func _read_keys() -> void:
	if input_override:
		_in0 = forced_input
		_in1 = forced_input
		_shoot0 = forced_shoot
		_shoot1 = forced_shoot
		return
	_in0 = Vector2i(
		1 if Input.is_physical_key_pressed(KEY_D) else (-1 if Input.is_physical_key_pressed(KEY_A) else 0),
		-1 if Input.is_physical_key_pressed(KEY_W) else (1 if Input.is_physical_key_pressed(KEY_S) else 0)
	)
	_in1 = Vector2i(
		1 if Input.is_physical_key_pressed(KEY_RIGHT) else (-1 if Input.is_physical_key_pressed(KEY_LEFT) else 0),
		-1 if Input.is_physical_key_pressed(KEY_UP) else (1 if Input.is_physical_key_pressed(KEY_DOWN) else 0)
	)
	# Shoot keys are edge-triggered in _unhandled_input but also polled so
	# holding the key keeps firing on the authoritative side.
	# Shooting is polled rather than edge-triggered so holding the key keeps
	# firing; the authoritative side clears the flag after consuming one tick.
	_shoot0 = Input.is_physical_key_pressed(KEY_SPACE)
	_shoot1 = Input.is_physical_key_pressed(KEY_ENTER) or Input.is_physical_key_pressed(KEY_KP_ENTER)


# ------------------------------------------------------------------ loop

func _process(delta: float) -> void:
	process_count += 1
	_read_keys()
	match mode:
		Mode.OFFLINE, Mode.HOST:
			_step_authoritative(delta)
		Mode.CLIENT:
			_step_client(delta)
	queue_redraw()
	sync_ui()


func _step_authoritative(delta: float) -> void:
	_accum = minf(_accum + delta, SNAPSHOT_DT * 6.0)
	var guard := 0
	while _accum >= SNAPSHOT_DT and guard < 8:
		guard += 1
		_accum -= SNAPSHOT_DT
		if mode == Mode.OFFLINE:
			sim.set_input(0, _in0.x, _in0.y, _shoot0)
			sim.set_input(1, _in1.x, _in1.y, _shoot1)
		else:
			sim.set_input(0, _in0.x, _in0.y, _shoot0)
			sim.set_input(1, int(_remote_input["mx"]), int(_remote_input["my"]), bool(_remote_input["shoot"]))
		_shoot0 = false
		_shoot1 = false
		sim.step()
		ticks_simulated += 1
		if mode == Mode.HOST:
			_broadcast_snapshot()

		if mode == Mode.HOST and sim.state == Sim.RoundState.FINISHED:
			# Host owns the restart timer so both ends agree.
			_send_accum += SNAPSHOT_DT
			if _send_accum > 3.0:
				_send_accum = 0.0
				sim.reset_round(Sim.RoundState.PLAYING)


func _broadcast_snapshot() -> void:
	if multiplayer == null:
		return
	if not multiplayer.is_server():
		return
	var sender := _scene()
	if sender == null:
		return
	var payload := Codec.encode_snapshot(sim.snapshot())
	var err: int = sender.send_bytes(
		payload, 0, MultiplayerPeer.TRANSFER_MODE_UNRELIABLE, 0)
	if err == OK:
		snapshots_sent += 1


func _step_client(delta: float) -> void:
	# Local prediction for our own player: identical physics, our own input.
	var p: Dictionary = sim.players[1]
	if not _predicted_ready:
		_predicted = p["pos"]
		_predicted_ready = true
	var move := Vector2(float(_in1.x), float(_in1.y))
	if move.length_squared() > 0.0:
		move = move.normalized()
	_predicted = Arena.slide(sim.grid, _predicted, move * Sim.PLAYER_SPEED * delta, Sim.PLAYER_RADIUS)

	_send_accum += delta
	while _send_accum >= SNAPSHOT_DT:
		_send_accum -= SNAPSHOT_DT
		_send_input()

	# Reconcile against the authoritative state once snapshots land.
	if not _buffer.is_empty():
		var latest: Dictionary = _buffer[_buffer.size() - 1]["snap"]
		sim.apply_snapshot(latest)
		var server_pos: Vector2 = sim.players[1]["pos"]
		var error := _predicted.distance_to(server_pos)
		if error > 96.0:
			_predicted = server_pos
		else:
			_predicted = _predicted.lerp(server_pos, 0.35)
		if sim.state == Sim.RoundState.FINISHED:
			_status = "Match over — press F5 for a rematch."
	sync_ui()


func _send_input() -> void:
	var sender := _scene()
	if sender == null:
		return
	_client_input_seq += 1
	var payload := Codec.encode_input({
		"seq": _client_input_seq,
		"mx": _in1.x,
		"my": _in1.y,
		"shoot": _shoot1,
	})
	_shoot1 = false
	sender.send_bytes(payload, 1, MultiplayerPeer.TRANSFER_MODE_UNRELIABLE, 0)


# ------------------------------------------------------------------ rendering state

## Positions as they should be drawn this frame (interpolated on the client).
func render_players() -> Array:
	if mode != Mode.CLIENT:
		var out: Array = []
		for p in sim.players:
			out.append({"pos": p["pos"], "dir": int(p["dir"]), "hp": int(p["hp"]), "alive": bool(p["alive"])})
		return out
	return _interpolated_players()


func _interpolated_players() -> Array:
	var out: Array = [{}, {}]
	if _buffer.is_empty():
		return out
	var now := float(Time.get_ticks_msec()) / 1000.0
	var render_time := now - INTERP_DELAY
	var a: Dictionary = _buffer[0]
	var b: Dictionary = _buffer[_buffer.size() - 1]
	for i in _buffer.size() - 1:
		var entry: Dictionary = _buffer[i]
		if float(entry["recv"]) <= render_time:
			a = entry
			b = _buffer[i + 1]
	var span := maxf(0.0001, float(b["recv"]) - float(a["recv"]))
	var t := clampf((render_time - float(a["recv"])) / span, 0.0, 1.0)

	for i in 2:
		var sa: Dictionary = a["snap"]["players"][i]
		var sb: Dictionary = b["snap"]["players"][i]
		var pos := Vector2(float(sa["x"]), float(sa["y"])).lerp(
			Vector2(float(sb["x"]), float(sb["y"])), t)
		out[i] = {
			"pos": pos,
			"dir": int(sb["dir"]),
			"hp": int(sb["hp"]),
			"alive": int(sb["hp"]) > 0,
		}

	# Our own player is drawn from the local prediction, not the buffer.
	out[1] = {
		"pos": _predicted,
		"dir": Codec.dir_index(Vector2(float(_in1.x), float(_in1.y))) if Vector2(_in1.x, _in1.y).length_squared() > 0 else out[1]["dir"],
		"hp": out[1]["hp"],
		"alive": out[1]["alive"],
	}
	return out


func render_shots() -> Array:
	if mode != Mode.CLIENT or _buffer.is_empty():
		return sim.shots.map(func(s): return {"pos": s["pos"], "owner": int(s["owner"])})
	return _buffer[_buffer.size() - 1]["snap"].get("shots", [])


func display_scores() -> Array:
	if mode == Mode.CLIENT and not _buffer.is_empty():
		return _buffer[_buffer.size() - 1]["snap"]["scores"]
	return sim.scores


func display_round_seconds() -> float:
	if mode == Mode.CLIENT and not _buffer.is_empty():
		return float(_buffer[_buffer.size() - 1]["snap"]["round_ms"]) / 1000.0
	return sim.round_left


func display_state() -> int:
	if mode == Mode.CLIENT and not _buffer.is_empty():
		return int(_buffer[_buffer.size() - 1]["snap"]["state"])
	return sim.state


func display_hp(index: int) -> int:
	if mode == Mode.CLIENT and not _buffer.is_empty():
		return int(_buffer[_buffer.size() - 1]["snap"]["players"][index]["hp"])
	return int(sim.players[index]["hp"])


func status_text() -> String:
	return _status


func mode_text() -> String:
	match mode:
		Mode.OFFLINE:
			return "OFFLINE"
		Mode.HOST:
			return "HOST"
		Mode.CLIENT:
			return "CLIENT"
	return "?"


# ------------------------------------------------------------------ drawing

func _draw() -> void:
	draw_count += 1
	draw_rect(Rect2(0, 0, VIEW_W, VIEW_H), COLOR_BG)

	var floor_rect := Rect2(0, 0, Arena.COLS * Arena.CELL, Arena.ROWS * Arena.CELL)
	draw_rect(floor_rect, COLOR_FLOOR)

	for y in Arena.ROWS:
		for x in Arena.COLS:
			if not Arena.is_wall(sim.grid, x, y):
				continue
			var r := Rect2(x * Arena.CELL, y * Arena.CELL, Arena.CELL, Arena.CELL)
			draw_rect(r, COLOR_WALL)
			draw_rect(Rect2(r.position, Vector2(Arena.CELL, 3)), COLOR_WALL_TOP)

	# Spawn markers so the symmetry is obvious.
	for i in sim.spawns.size():
		draw_arc(sim.spawns[i], 18.0, 0, TAU, 32,
			COLOR_P0 if i == 0 else COLOR_P1, 1.5, true)

	var players := render_players()
	for i in players.size():
		var p: Dictionary = players[i]
		if not bool(p.get("alive", false)):
			continue
		var pos: Vector2 = p["pos"]
		var col := COLOR_P0 if i == 0 else COLOR_P1
		draw_circle(pos, float(Sim.PLAYER_RADIUS), col.darkened(0.35))
		draw_circle(pos, float(Sim.PLAYER_RADIUS) - 3.0, col)
		var facing := Codec.dir_vector(int(p["dir"]))
		draw_circle(pos + facing * float(Sim.PLAYER_RADIUS), 4.0, Color.WHITE)
		# health bar
		var w := 32.0
		var hp_ratio := clampf(float(int(p["hp"])) / float(Sim.PLAYER_MAX_HP), 0.0, 1.0)
		draw_rect(Rect2(pos - Vector2(w * 0.5, 20.0), Vector2(w, 4.0)), Color("#2b1116"))
		draw_rect(Rect2(pos - Vector2(w * 0.5, 20.0), Vector2(w * hp_ratio, 4.0)),
			Color("#46d17a") if hp_ratio > 0.35 else Color("#ff4d4d"))

	for s in render_shots():
		var pos2: Vector2 = s["pos"]
		var owner := int(s.get("owner", 0))
		draw_circle(pos2, float(Sim.SHOT_RADIUS), COLOR_P0 if owner == 0 else COLOR_P1)
		draw_circle(pos2, 2.0, COLOR_SHOT)
