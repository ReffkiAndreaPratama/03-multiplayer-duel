class_name GameUI
extends CanvasLayer

## HUD for the arena duel: scores, round timer, health, mode switcher, help.

const VIEW_W := 1280
const VIEW_H := 720
const MAP_H := 640

const DARK := Color("#10151d")
const TEXT := Color("#e6edf7")
const DIM := Color("#8fa3c0")
const P0 := Color("#5ad1ff")
const P1 := Color("#ff7a8a")

var game: Game = null

var root: Control = null
var score_label: Label = null
var timer_label: Label = null
var mode_label: Label = null
var status_label: Label = null
var hp0_bar: ColorRect = null
var hp1_bar: ColorRect = null
var hp0_label: Label = null
var hp1_label: Label = null
var help_label: Label = null
var ip_edit: LineEdit = null
var offline_button: Button = null
var host_button: Button = null
var join_button: Button = null
var rematch_button: Button = null


func _ready() -> void:
	layer = 10
	_build()
	game = get_node("../Game") as Game
	if game != null:
		game.attach_ui(self)


func _build() -> void:
	root = Control.new()
	root.position = Vector2.ZERO
	root.size = Vector2(VIEW_W, VIEW_H)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	_rect(Vector2(0, 0), Vector2(VIEW_W, MAP_H), Color(1, 1, 1, 0))
	_rect(Vector2(0, MAP_H), Vector2(VIEW_W, VIEW_H - MAP_H), DARK)
	_rect(Vector2(0, MAP_H), Vector2(VIEW_W, 2), Color("#3b465c"))

	score_label = _label(Vector2(0, 8), Vector2(VIEW_W, 44), 30, TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	timer_label = _label(Vector2(0, 52), Vector2(VIEW_W, 24), 15, DIM, HORIZONTAL_ALIGNMENT_CENTER)

	hp0_bar = _rect(Vector2(24, 84), Vector2(300, 12), Color("#20303f"))
	hp0_label = _label(Vector2(330, 78), Vector2(240, 24), 14, P0, HORIZONTAL_ALIGNMENT_LEFT)
	hp1_bar = _rect(Vector2(VIEW_W - 324, 84), Vector2(300, 12), Color("#3f2028"))
	hp1_label = _label(Vector2(VIEW_W - 570, 78), Vector2(240, 24), 14, P1, HORIZONTAL_ALIGNMENT_RIGHT)

	mode_label = _label(Vector2(24, MAP_H + 8), Vector2(200, 24), 14, DIM)
	status_label = _label(Vector2(24, MAP_H + 30), Vector2(700, 24), 14, TEXT)

	help_label = _label(Vector2(24, MAP_H + 56), Vector2(700, 48), 13, DIM)
	help_label.text = "P1: WASD move · Space shoot        P2: Arrows move · Enter shoot        Esc: offline · F5: rematch"

	offline_button = _button(Vector2(760, MAP_H + 12), Vector2(150, 36), "OFFLINE (F1)")
	offline_button.pressed.connect(func() -> void: game.go_offline())

	host_button = _button(Vector2(920, MAP_H + 12), Vector2(150, 36), "HOST (F2)")
	host_button.pressed.connect(func() -> void: game.host_game())

	ip_edit = LineEdit.new()
	ip_edit.position = Vector2(760, MAP_H + 56)
	ip_edit.size = Vector2(200, 36)
	ip_edit.text = "127.0.0.1"
	ip_edit.placeholder_text = "host address"
	ip_edit.focus_mode = Control.FOCUS_NONE
	root.add_child(ip_edit)

	join_button = _button(Vector2(970, MAP_H + 56), Vector2(100, 36), "JOIN")
	join_button.pressed.connect(func() -> void: game.join_game(ip_edit.text.strip_edges()))

	rematch_button = _button(Vector2(1084, MAP_H + 12), Vector2(172, 36), "REMATCH (F5)")
	rematch_button.pressed.connect(func() -> void: game.reset_match())


# ------------------------------------------------------------------ widgets

func _rect(pos: Vector2, size: Vector2, col: Color) -> ColorRect:
	var r := ColorRect.new()
	r.position = pos
	r.size = size
	r.color = col
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(r)
	return r


func _label(pos: Vector2, size: Vector2, font_size: int, col: Color, align: int = HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var l := Label.new()
	l.position = pos
	l.size = size
	l.horizontal_alignment = align
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(l)
	return l


func _button(pos: Vector2, size: Vector2, text: String) -> Button:
	var b := Button.new()
	b.position = pos
	b.size = size
	b.text = text
	b.focus_mode = Control.FOCUS_NONE

	var normal := StyleBoxFlat.new()
	normal.bg_color = Color("#1e2836")
	normal.border_color = Color("#3b465c")
	normal.set_border_width_all(1)
	normal.set_corner_radius_all(6)
	normal.content_margin_left = 8
	normal.content_margin_right = 8

	var hover := normal.duplicate()
	hover.bg_color = Color("#2a3648")
	var pressed := normal.duplicate()
	pressed.bg_color = Color("#35445a")

	b.add_theme_stylebox_override("normal", normal)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", pressed)
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	b.add_theme_color_override("font_color", TEXT)
	b.add_theme_color_override("font_hover_color", Color.WHITE)
	b.add_theme_color_override("font_pressed_color", Color.WHITE)
	b.add_theme_font_size_override("font_size", 14)
	root.add_child(b)
	return b


# ------------------------------------------------------------------ refresh

func refresh(g: Game) -> void:
	if not is_node_ready() or root == null:
		return

	var scores: Array = g.display_scores()
	score_label.text = "%d          %d" % [int(scores[0]), int(scores[1])]
	timer_label.text = "%.0fs  ·  first to %d" % [g.display_round_seconds(), Sim.SCORE_TO_WIN]

	mode_label.text = "%s" % g.mode_text()
	status_label.text = g.status_text()

	var hp0 := g.display_hp(0)
	var hp1 := g.display_hp(1)
	hp0_bar.size.x = 300.0 * clampf(float(hp0) / float(Sim.PLAYER_MAX_HP), 0.0, 1.0)
	hp1_bar.size.x = 300.0 * clampf(float(hp1) / float(Sim.PLAYER_MAX_HP), 0.0, 1.0)
	hp0_bar.position.x = 24.0
	hp1_bar.position.x = float(VIEW_W - 324) + (300.0 - hp1_bar.size.x)
	hp0_label.text = "P1  %d HP" % hp0
	hp1_label.text = "%d HP  P2" % hp1

	if g.display_state() == Sim.RoundState.FINISHED:
		var winner := "P1" if int(scores[0]) > int(scores[1]) else ("P2" if int(scores[1]) > int(scores[0]) else "nobody")
		status_label.text = "Match over — %s wins  %d : %d  (F5 for a rematch)" % [
			winner, int(scores[0]), int(scores[1])]
