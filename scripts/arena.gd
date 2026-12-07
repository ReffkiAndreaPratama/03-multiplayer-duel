class_name Arena
extends RefCounted

## Static, symmetric arena layout. Both halves are mirrors of each other so
## neither side has a positional advantage.

const COLS := 40
const ROWS := 20
const CELL := 32

const WALL := 1
const FLOOR := 0

## Rectangles [x, y, w, h] declared for the left half; mirrored horizontally.
const BLOCKS := [
	[3, 3, 4, 2],
	[3, 15, 4, 2],
	[10, 7, 2, 6],
	[15, 2, 3, 2],
	[15, 16, 3, 2],
	[6, 9, 3, 2],
]


static func build() -> PackedByteArray:
	var grid := PackedByteArray()
	grid.resize(COLS * ROWS)
	grid.fill(FLOOR)

	# Border.
	for x in COLS:
		grid[x] = WALL
		grid[(ROWS - 1) * COLS + x] = WALL
	for y in ROWS:
		grid[y * COLS] = WALL
		grid[y * COLS + (COLS - 1)] = WALL

	for b in BLOCKS:
		_fill(grid, int(b[0]), int(b[1]), int(b[2]), int(b[3]))
		# Mirror across the vertical centre line: cols [x, x+w-1] become
		# [COLS-x-w, COLS-x-1].
		var mx := COLS - int(b[0]) - int(b[2])
		_fill(grid, mx, int(b[1]), int(b[2]), int(b[3]))

	return grid


static func _fill(grid: PackedByteArray, x0: int, y0: int, w: int, h: int) -> void:
	for y in range(y0, y0 + h):
		for x in range(x0, x0 + w):
			if x > 0 and y > 0 and x < COLS - 1 and y < ROWS - 1:
				grid[y * COLS + x] = WALL


static func is_wall(grid: PackedByteArray, x: int, y: int) -> bool:
	if x < 0 or y < 0 or x >= COLS or y >= ROWS:
		return true
	return grid[y * COLS + x] == WALL


static func is_wall_at_px(grid: PackedByteArray, px: float, py: float) -> bool:
	return is_wall(grid, int(floor(px / CELL)), int(floor(py / CELL)))


## True when a circle of the given radius can sit at this pixel position.
static func circle_free(grid: PackedByteArray, px: float, py: float, radius: float) -> bool:
	for dy in [-radius, 0.0, radius]:
		for dx in [-radius, 0.0, radius]:
			if is_wall_at_px(grid, px + dx, py + dy):
				return false
	return true


## Axis-separated sweep with per-axis clamping, so players slide along walls.
## When the full step is blocked the body stops at the closest reachable point
## instead of freezing in place.
static func slide(grid: PackedByteArray, pos: Vector2, delta: Vector2, radius: float) -> Vector2:
	var out := pos
	out.x = _sweep_axis(grid, out.x, out.y, delta.x, radius, true)
	out.y = _sweep_axis(grid, out.x, out.y, delta.y, radius, false)
	return out


## Moves along one axis by delta, retreating toward the start pixel by pixel
## when the destination is inside geometry.
static func _sweep_axis(grid: PackedByteArray, px: float, py: float, delta: float, radius: float, horizontal: bool) -> float:
	if delta == 0.0:
		return px if horizontal else py
	var target := px + delta
	if _free_at(grid, target, py, radius, horizontal):
		return target
	var back := -signf(delta)
	var steps := int(absf(delta))
	for i in range(steps + 1):
		var test := target + back * float(i)
		if _free_at(grid, test, py, radius, horizontal):
			return test
	return px


static func _free_at(grid: PackedByteArray, ax: float, other: float, radius: float, horizontal: bool) -> bool:
	if horizontal:
		return circle_free(grid, ax, other, radius)
	return circle_free(grid, other, ax, radius)


static func spawn_points() -> Array[Vector2]:
	return [
		Vector2(CELL * 1.5, CELL * (ROWS * 0.5)),
		Vector2(CELL * (COLS - 1.5), CELL * (ROWS * 0.5)),
	]
