class_name Codec
extends RefCounted

## Compact binary wire format for the duel.
##
## Snapshot  (server -> clients, 20 Hz):
##   'S' u8 | version u8 | server_time u32 | scores u8 x2
##   | round_time u16 (ms) | state u8
##   | 2x player { x u16, y u16, dir u8, hp u8, cooldown u8 }
##   | shot_count u8 | Nx { x u16, y u16, owner u8 }
##
## Input     (client -> server):
##   'I' u8 | version u8 | seq u32 | move_x i8 | move_y i8 | shoot u8
##
## Using packed fixed-width fields keeps every datagram well under the 1400 byte
## safe-UDP threshold while staying trivially verifiable on both ends.

const SNAP_MAGIC := 83        # 'S'
const INPUT_MAGIC := 73       # 'I'
const VERSION := 1

const DIR_ANGLES := [
	0.0, PI / 4.0, PI / 2.0, 3.0 * PI / 4.0,
	PI, -3.0 * PI / 4.0, -PI / 2.0, -PI / 4.0,
]


## Direction index -> unit vector (8-way, index 0 = east, counter-clockwise).
static func dir_vector(index: int) -> Vector2:
	var angle: float = DIR_ANGLES[posmod(index, DIR_ANGLES.size())]
	return Vector2(cos(angle), sin(angle))


## Unit vector -> nearest of the 8 direction indices.
static func dir_index(v: Vector2) -> int:
	if v.length_squared() < 0.0001:
		return 0
	var angle := atan2(v.y, v.x)
	var best := 0
	var best_diff := INF
	for i in DIR_ANGLES.size():
		var d := absf(angle_difference(angle, DIR_ANGLES[i]))
		if d < best_diff:
			best_diff = d
			best = i
	return best


## Serializes a full authoritative snapshot.
static func encode_snapshot(snap: Dictionary) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.put_u8(SNAP_MAGIC)
	buf.put_u8(VERSION)
	buf.put_u32(snap.get("time_ms", 0))
	var scores: Array = snap.get("scores", [0, 0])
	buf.put_u8(int(scores[0]) & 0xFF)
	buf.put_u8(int(scores[1]) & 0xFF)
	buf.put_u16(clampi(int(snap.get("round_ms", 0)), 0, 65535))
	buf.put_u8(int(snap.get("state", 0)) & 0xFF)

	var players: Array = snap.get("players", [[], []])
	for i in 2:
		var p: Dictionary = players[i] if i < players.size() else {}
		buf.put_u16(clampi(int(p.get("x", 0)), 0, 65535))
		buf.put_u16(clampi(int(p.get("y", 0)), 0, 65535))
		buf.put_u8(int(p.get("dir", 0)) & 0xFF)
		buf.put_u8(clampi(int(p.get("hp", 0)), 0, 255))
		buf.put_u8(clampi(int(p.get("cooldown", 0)), 0, 255))

	var shots: Array = snap.get("shots", [])
	buf.put_u8(mini(shots.size(), 255))
	for i in mini(shots.size(), 255):
		var s: Dictionary = shots[i]
		buf.put_u16(clampi(int(s.get("x", 0)), 0, 65535))
		buf.put_u16(clampi(int(s.get("y", 0)), 0, 65535))
		buf.put_u8(int(s.get("owner", 0)) & 0xFF)
	return buf.data_array


## Returns null when the buffer is not a snapshot we understand.
static func decode_snapshot(data: PackedByteArray) -> Variant:
	if data.size() < 4 + 2 + 1 + 10 + 1:
		return null
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.data_array = data
	if buf.get_u8() != SNAP_MAGIC:
		return null
	var version := buf.get_u8()
	if version != VERSION:
		return null

	var snap := {}
	snap["time_ms"] = buf.get_u32()
	snap["scores"] = [buf.get_u8(), buf.get_u8()]
	snap["round_ms"] = buf.get_u16()
	snap["state"] = buf.get_u8()

	var players: Array = []
	for i in 2:
		players.append({
			"x": buf.get_u16(),
			"y": buf.get_u16(),
			"dir": buf.get_u8(),
			"hp": buf.get_u8(),
			"cooldown": buf.get_u8(),
		})
	snap["players"] = players

	var count := buf.get_u8()
	var shots: Array = []
	for i in count:
		shots.append({
			"x": buf.get_u16(),
			"y": buf.get_u16(),
			"owner": buf.get_u8(),
		})
	snap["shots"] = shots
	return snap


static func encode_input(inp: Dictionary) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.put_u8(INPUT_MAGIC)
	buf.put_u8(VERSION)
	buf.put_u32(int(inp.get("seq", 0)))
	buf.put_8(clampi(int(inp.get("mx", 0)), -1, 1))
	buf.put_8(clampi(int(inp.get("my", 0)), -1, 1))
	buf.put_u8(1 if bool(inp.get("shoot", false)) else 0)
	return buf.data_array


static func decode_input(data: PackedByteArray) -> Variant:
	if data.size() < 1 + 1 + 4 + 1 + 1 + 1:
		return null
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.data_array = data
	if buf.get_u8() != INPUT_MAGIC:
		return null
	if buf.get_u8() != VERSION:
		return null
	return {
		"seq": buf.get_u32(),
		"mx": clampi(int(buf.get_8()), -1, 1),
		"my": clampi(int(buf.get_8()), -1, 1),
		"shoot": buf.get_u8() == 1,
	}


## Round-trip helper used by the test suite.
static func snapshot_round_trips(snap: Dictionary) -> bool:
	var decoded: Variant = decode_snapshot(encode_snapshot(snap))
	if decoded == null:
		return false
	if decoded["time_ms"] != snap["time_ms"]:
		return false
	if int(decoded["scores"][0]) != int(snap["scores"][0]):
		return false
	if int(decoded["scores"][1]) != int(snap["scores"][1]):
		return false
	if decoded["state"] != snap["state"]:
		return false
	if decoded["shots"].size() != snap["shots"].size():
		return false
	for i in 2:
		var a: Dictionary = snap["players"][i]
		var b: Dictionary = decoded["players"][i]
		if a["x"] != b["x"] or a["y"] != b["y"] or a["dir"] != b["dir"] or a["hp"] != b["hp"]:
			return false
	return true
