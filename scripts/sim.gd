class_name Sim
extends RefCounted

## The authoritative duel simulation.
##
## One instance lives on the host (and, for the offline hot-seat mode, locally).
## It is deliberately free of any Node/scene dependency so tests can drive it
## directly with a fixed timestep and assert deterministic behaviour.

const TICK_HZ := 20
const TICK_DT := 1.0 / float(TICK_HZ)

const PLAYER_RADIUS := 11.0
const PLAYER_SPEED := 175.0
const PLAYER_MAX_HP := 100

const SHOT_SPEED := 420.0
const SHOT_RADIUS := 4.0
const SHOT_LIFETIME := 1.4
const SHOT_COOLDOWN_MS := 450

const ROUND_SECONDS := 90.0
const SCORE_TO_WIN := 5
const RESPAWN_DELAY_MS := 900

enum RoundState { WAITING, PLAYING, FINISHED }

var grid := PackedByteArray()
var spawns: Array[Vector2] = []

## players[i] = { pos: Vector2, dir: int, hp: int, cooldown_ms: int,
##                respawn_ms: int, alive: bool, move_x: int, move_y: int, shoot: bool }
var players: Array[Dictionary] = []
## shots[i] = { pos: Vector2, vel: Vector2, owner: int, life: float }
var shots: Array[Dictionary] = []

var scores := [0, 0]
var state: int = RoundState.WAITING
var round_left := ROUND_SECONDS
var server_time_ms := 0
var tick := 0

## Set when a round ends this tick (0 or 1 = winner, -1 = draw).
var last_winner := -1
## Human-readable event log, drained by the caller for the HUD.
var events: Array[String] = []


func _init() -> void:
	reset_round(RoundState.WAITING)


func reset_round(new_state: int = RoundState.PLAYING) -> void:
	grid = Arena.build()
	spawns = Arena.spawn_points()
	players.clear()
	shots.clear()
	scores = [0, 0]
	state = new_state
	round_left = ROUND_SECONDS
	server_time_ms = 0
	tick = 0
	last_winner = -1
	events.clear()
	for i in 2:
		players.append(_new_player(i))


func _new_player(index: int) -> Dictionary:
	return {
		"pos": Vector2(spawns[index]),
		"dir": 4 if index == 0 else 0,
		"hp": PLAYER_MAX_HP,
		"cooldown_ms": 0,
		"respawn_ms": 0,
		"alive": true,
		"move_x": 0,
		"move_y": 0,
		"shoot": false,
	}


## Applies one player's latest input. Safe to call for remote players too.
func set_input(index: int, mx: int, my: int, shoot: bool) -> void:
	if index < 0 or index >= players.size():
		return
	var p: Dictionary = players[index]
	p["move_x"] = clampi(mx, -1, 1)
	p["move_y"] = clampi(my, -1, 1)
	p["shoot"] = shoot


## Advances one fixed tick. Returns the winner of the round, or -1.
func step() -> int:
	server_time_ms += int(round(TICK_DT * 1000.0))
	tick += 1
	last_winner = -1

	if state == RoundState.PLAYING:
		round_left = maxf(0.0, round_left - TICK_DT)

	for i in players.size():
		_step_player(i)
	_step_shots()
	_expire_shots()

	if state == RoundState.PLAYING:
		_check_round_end()
	return last_winner


func _step_player(index: int) -> void:
	var p: Dictionary = players[index]
	p["cooldown_ms"] = maxi(0, int(p["cooldown_ms"]) - int(round(TICK_DT * 1000.0)))

	if not bool(p["alive"]):
		p["respawn_ms"] = maxi(0, int(p["respawn_ms"]) - int(round(TICK_DT * 1000.0)))
		if int(p["respawn_ms"]) == 0 and state == RoundState.PLAYING:
			_respawn(index)
		return

	var move := Vector2(float(p["move_x"]), float(p["move_y"]))
	if move.length_squared() > 0.0:
		move = move.normalized()
		p["dir"] = Codec.dir_index(move)

	var next: Vector2 = Arena.slide(grid, p["pos"], move * PLAYER_SPEED * TICK_DT, PLAYER_RADIUS)

	# Keep the two players from occupying the same point.
	var other: Dictionary = players[1 - index]
	if bool(other["alive"]):
		var offset: Vector2 = next - other["pos"]
		var min_dist := PLAYER_RADIUS * 2.0
		var d := offset.length()
		if d < min_dist and d > 0.001:
			next += offset.normalized() * (min_dist - d)
			if not Arena.circle_free(grid, next.x, next.y, PLAYER_RADIUS):
				next = Arena.slide(grid, p["pos"], move * PLAYER_SPEED * TICK_DT, PLAYER_RADIUS)
	p["pos"] = next

	if bool(p["shoot"]) and int(p["cooldown_ms"]) == 0 and state == RoundState.PLAYING:
		_fire(index)


func _fire(index: int) -> void:
	var p: Dictionary = players[index]
	var facing := Codec.dir_vector(int(p["dir"]))
	var muzzle: Vector2 = p["pos"] + facing * (PLAYER_RADIUS + SHOT_RADIUS + 2.0)
	shots.append({
		"pos": muzzle,
		"vel": facing * SHOT_SPEED,
		"owner": index,
		"life": SHOT_LIFETIME,
	})
	var np: Dictionary = players[index]
	np["cooldown_ms"] = SHOT_COOLDOWN_MS
	np["shoot"] = false


func _step_shots() -> void:
	for s in shots:
		var pos: Vector2 = s["pos"] + s["vel"] * TICK_DT
		if Arena.is_wall_at_px(grid, pos.x, pos.y):
			s["life"] = 0.0
			continue
		s["pos"] = pos
		var owner_index := int(s["owner"])
		for i in players.size():
			if i == owner_index or not bool(players[i]["alive"]):
				continue
			if pos.distance_to(players[i]["pos"]) <= PLAYER_RADIUS + SHOT_RADIUS:
				s["life"] = 0.0
				_damage(i, 25, owner_index)
				break


func _damage(victim: int, amount: int, attacker: int) -> void:
	var p: Dictionary = players[victim]
	p["hp"] = maxi(0, int(p["hp"]) - amount)
	if int(p["hp"]) != 0:
		return
	p["alive"] = false
	p["respawn_ms"] = RESPAWN_DELAY_MS
	scores[attacker] += 1
	events.append("Player %d scored!  %d - %d" % [attacker + 1, scores[0], scores[1]])
	if state == RoundState.PLAYING and scores[attacker] >= SCORE_TO_WIN:
		state = RoundState.FINISHED
		last_winner = attacker
		events.append("Player %d wins the match." % (attacker + 1))


func _respawn(index: int) -> void:
	var p: Dictionary = players[index]
	p["pos"] = Vector2(spawns[index])
	p["hp"] = PLAYER_MAX_HP
	p["alive"] = true
	p["dir"] = 4 if index == 0 else 0
	p["cooldown_ms"] = 300
	p["shoot"] = false


func _expire_shots() -> void:
	var alive: Array[Dictionary] = []
	for s in shots:
		s["life"] = float(s["life"]) - TICK_DT
		if float(s["life"]) > 0.0:
			alive.append(s)
	shots = alive


func _check_round_end() -> void:
	if round_left > 0.0:
		return
	state = RoundState.FINISHED
	if scores[0] > scores[1]:
		last_winner = 0
	elif scores[1] > scores[0]:
		last_winner = 1
	else:
		last_winner = -1
	events.append("Time up.")


## Snapshot payload exactly as the wire format expects it.
func snapshot() -> Dictionary:
	var player_payload: Array = []
	for p in players:
		var pos: Vector2 = p["pos"]
		player_payload.append({
			"x": clampi(int(round(pos.x)), 0, 65535),
			"y": clampi(int(round(pos.y)), 0, 65535),
			"dir": int(p["dir"]),
			"hp": int(p["hp"]) if bool(p["alive"]) else 0,
			"cooldown": clampi(int(p["cooldown_ms"]) / 10, 0, 255),
		})
	var shot_payload: Array = []
	for s in shots:
		var sp: Vector2 = s["pos"]
		shot_payload.append({
			"x": clampi(int(round(sp.x)), 0, 65535),
			"y": clampi(int(round(sp.y)), 0, 65535),
			"owner": int(s["owner"]),
		})
	return {
		"time_ms": server_time_ms,
		"scores": [scores[0], scores[1]],
		"round_ms": clampi(int(round(round_left * 1000.0)), 0, 65535),
		"state": state,
		"players": player_payload,
		"shots": shot_payload,
	}


## Builds a live player state from a decoded snapshot (client side).
func apply_snapshot(snap: Dictionary) -> void:
	var incoming: Array = snap.get("players", [])
	for i in mini(2, incoming.size()):
		var s: Dictionary = incoming[i]
		var p: Dictionary = players[i]
		var pos := Vector2(float(s["x"]), float(s["y"]))
		if bool(p["alive"]):
			p["pos"] = pos
		p["dir"] = int(s["dir"])
		p["hp"] = int(s["hp"])
		p["alive"] = int(s["hp"]) > 0
	scores = [int(snap["scores"][0]), int(snap["scores"][1])]
	round_left = float(snap["round_ms"]) / 1000.0
	state = int(snap["state"])

	shots.clear()
	for s in snap.get("shots", []):
		shots.append({
			"pos": Vector2(float(s["x"]), float(s["y"])),
			"vel": Vector2.ZERO,
			"owner": int(s["owner"]),
			"life": SHOT_LIFETIME,
		})
