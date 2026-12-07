extends Node2D
class_name CrowScarf
## Hörmann's scarlet flight-scarf (BRAND 2.3), as a trail rather than a redraw.
##
## The brand asks for a scarf "trailing 20-28px behind him" in every frame, for
## two reasons that matter in play: it is the one colour that survives on all
## five world palettes, and it gives a nine-frame walk secondary motion the art
## does not have. Drawing it into his frames is an artist's job across three
## sheets. This is the other way to get the same two things: a short chain of
## points pinned at his neck and left to physics, drawn as pixels.
##
## HIS SPRITES ARE NOT TOUCHED, and neither is his collider. This is a child
## node that reads where the sprite is and draws beside it.
##
## WHERE HIS NECK IS comes from the art, per frame, as `neck` on each crow sheet
## in sprite_registry.json -- his head is 9px further forward and 4px lower in
## the flying pose than standing, and one fixed point would leave the scarf tied
## to thin air for the whole of every jump. test_crow_scarf.gd fails if a neck
## point is ever off the drawing, which is what will happen the day he is redrawn.
##
## HOW IT MOVES. The chain lives in WORLD space, so it lags him for free: run and
## it streams out behind, stop and it swings forward and settles, turn and it
## comes round. Three small forces on top, all in fx_tuning.json `scarf`:
## gravity; the air he is moving through (his own velocity, reversed, and less of
## it going up than coming down); and a
## light breeze from in front of him, so that standing still it lies back along
## him instead of hanging down his chest as a stripe. Stepped on the physics
## tick, which is fixed, so it is the same scarf at any frame rate.
##
## Not here yet, from the same table in 2.3: going limp when hurt, the streak
## sparks, and taking an ability's colour. Each needs a signal from code this
## does not own.

## The sheets the player plays, by registry key. Each names its own `anim`.
const SPRITE_KEYS: PackedStringArray = ["crow_idle", "crow_walk", "crow_jump"]

var _sprite: AnimatedSprite2D
var _body: CharacterBody2D
var _necks := {}                      # anim StringName -> PackedVector2Array, frame px
var _any_neck := PackedVector2Array()  # for an animation no sheet declares
var _frame_centre := Vector2.ZERO

var _points := PackedVector2Array()   # world space; [0] is pinned to the neck
var _previous := PackedVector2Array()
var _link := 0.0
## False until the first tick. The player adds this node before it has built its
## own sprite, so where the neck is cannot be known in _ready.
var _laid_out := false
var _time := 0.0

var _gravity := 0.0
var _breeze := 0.0
var _wind := Vector2.ZERO             # x: running; y: falling
var _wind_rise := 0.0
var _damping := 1.0
var _passes := 1
var _fold := 0.0
var _flutter := 0.0
var _flutter_rate := 0.0
var _flutter_speed := 1.0
var _sway := 0.0
var _sway_rate := 0.0
var _snap := 0.0
var _width := 1.0
var _tail_width := 1.0
var _knot := 1.0
var _fill := Color.WHITE
var _outline := Color.BLACK

func _ready() -> void:
	name = "Scarf"
	_body = get_parent() as CharacterBody2D
	_sprite = get_parent().get_node_or_null("Sprite") as AnimatedSprite2D
	if _body == null or _sprite == null or not _read_necks():
		set_physics_process(false)
		return
	var links := maxi(1, int(Config.fx("scarf/segments", 1)))
	_link = float(Config.fx("scarf/length_px", 0.0)) / links
	_gravity = float(Config.fx("scarf/gravity", 0.0))
	_breeze = float(Config.fx("scarf/breeze", 0.0))
	_wind = Vector2(float(Config.fx("scarf/wind_x", 0.0)), float(Config.fx("scarf/wind_fall", 0.0)))
	_wind_rise = float(Config.fx("scarf/wind_rise", 0.0))
	_damping = float(Config.fx("scarf/damping", 1.0))
	_passes = maxi(1, int(Config.fx("scarf/stiffness_passes", 1)))
	_fold = _link * float(Config.fx("scarf/min_fold", 0.0))
	_snap = float(Config.fx("scarf/snap_px", 0.0))
	_width = float(Config.fx("scarf/width_px", 1.0))
	_tail_width = float(Config.fx("scarf/tail_width_px", 1.0))
	_knot = float(Config.fx("scarf/knot_px", 1.0))
	# A child who asked for less motion keeps the scarf -- it is part of him --
	# but it only ever answers to how he moves. Nothing in it moves by itself.
	if not UiFx.reduced_motion():
		_flutter = float(Config.fx("scarf/flutter", 0.0))
		_flutter_rate = TAU * float(Config.fx("scarf/flutter_hz", 0.0))
		_sway = float(Config.fx("scarf/sway", 0.0))
		_sway_rate = TAU / maxf(float(Config.fx("scarf/sway_period_s", 1.0)), 0.001)
	_flutter_speed = maxf(float(Config.fx("scarf/flutter_full_speed", 1.0)), 1.0)
	_fill = ThemeManager.get_color_value("hero")
	_outline = ThemeManager.get_color_value("ink_world")
	_points.resize(links + 1)
	_previous.resize(links + 1)

func _read_necks() -> bool:
	for key in SPRITE_KEYS:
		var entry := SpriteSheet.entry(key)
		var raw: Variant = entry.get("neck", null)
		if not (raw is Array) or (raw as Array).is_empty():
			continue
		var points := PackedVector2Array()
		for point in raw:
			points.append(Vector2(float(point[0]), float(point[1])))
		_necks[StringName(String(entry.get("anim", "")))] = points
		if _any_neck.is_empty():
			_any_neck = points
		_frame_centre = Vector2(float(entry.get("frameWidth", 0)), float(entry.get("frameHeight", 0))) * 0.5
	return not _necks.is_empty()

## Where the scarf is tied, in the player's own space, for the frame showing now.
##
## The same arithmetic the sprite does to draw itself: a point in the frame,
## measured from the frame's centre, mirrored if he faces left, moved by the
## sprite's offset, then squashed and stretched with him.
func neck_local() -> Vector2:
	var points: PackedVector2Array = _necks.get(_sprite.animation, _any_neck)
	var from_centre := points[mini(_sprite.frame, points.size() - 1)] - _frame_centre
	if _sprite.flip_h:
		from_centre.x = -from_centre.x
	return _sprite.position + (_sprite.offset + from_centre) * _sprite.scale

## +1 facing right, -1 facing left.
func _facing() -> float:
	return -1.0 if _sprite.flip_h else 1.0

## Lay the whole scarf out at rest, with no motion in it. For the first frame,
## and for any frame he arrives somewhere rather than travelling there.
func _hang() -> void:
	var at := _body.global_position + neck_local()
	var along := Vector2(-_facing() * _breeze, _gravity)
	along = along.normalized() if along.length() > 0.0 else Vector2.DOWN
	for i in _points.size():
		_points[i] = at + along * _link * i
		_previous[i] = _points[i]

func _physics_process(delta: float) -> void:
	_time += delta
	var at := _body.global_position + neck_local()
	# A respawn or a door moves him a screen in one tick. Following that with
	# physics would whip a red line across the level.
	if not _laid_out or (_snap > 0.0 and at.distance_to(_points[0]) > _snap):
		_hang()
		_laid_out = true
	_points[0] = at
	_previous[0] = at

	var velocity := _body.velocity
	var facing := _facing()
	# Falling lifts it more than rising drags it down: a scarf pushed down as
	# he takes off lies across his chest for the whole climb.
	var wind_y := _wind.y if velocity.y > 0.0 else _wind_rise
	var push := Vector2(-velocity.x * _wind.x - facing * _breeze, -velocity.y * wind_y + _gravity)
	var speed := minf(velocity.length() / _flutter_speed, 1.0)
	var step := delta * delta
	var last := float(_points.size() - 1)
	for i in range(1, _points.size()):
		var here := _points[i]
		var force := push
		# Moving, a ripple runs down it; still, it sways. Both grow toward the
		# tip, because the neck end is tied to something.
		var reach_share := float(i) / last
		force.y += sin(_time * _flutter_rate - i) * _flutter * speed * reach_share
		force.x += sin(_time * _sway_rate - i) * _sway * (1.0 - speed) * reach_share
		var next := here + (here - _previous[i]) * _damping + force * step
		# IT NEVER COMES ROUND IN FRONT OF HIM. Left to swing, it crosses his
		# chest every time he stops, and a red band across a crow's chest is a
		# sash, not a scarf. So no link may pass the knot: it can stream back,
		# lift, droop and hang, and that is all.
		if (next.x - at.x) * facing > 0.0:
			next.x = at.x
		_points[i] = next
		_previous[i] = here
	# Pull every link back to length, neck outward, a few times over.
	for _pass in _passes:
		for i in range(1, _points.size()):
			var from := _points[i - 1]
			var reach := _points[i] - from
			var length := reach.length()
			if length > 0.0:
				_points[i] = from + reach * (_link / length)
			# Cloth does not fold flat on itself. A link may bend against the
			# one before it, but only so far.
			if i >= 2:
				var across := _points[i] - _points[i - 2]
				var gap := across.length()
				if gap < _fold and gap > 0.0:
					_points[i] = _points[i - 2] + across * (_fold / gap)
	queue_redraw()

func _draw() -> void:
	if not _laid_out:
		return
	var origin := global_position
	# Outline first, whole, then the scarf over it: drawn link by link the
	# outline of each would cut across the one before.
	_draw_run(origin, 1.0, _outline)
	_draw_run(origin, 0.0, _fill)

## Walk the chain a pixel at a time, laying a square at each step. `grow` is how
## far the square reaches past the scarf on every side -- 1 for its outline.
func _draw_run(origin: Vector2, grow: float, color: Color) -> void:
	var last := _points.size() - 1
	for i in last:
		var from := _points[i] - origin
		var to := _points[i + 1] - origin
		var steps := maxi(1, int(ceil(from.distance_to(to))))
		# Thick at the neck, thin at the tip.
		var width := roundf(lerpf(_width, _tail_width, float(i) / float(last)))
		for s in steps:
			var p := from.lerp(to, float(s) / float(steps))
			draw_rect(Rect2(roundf(p.x - width * 0.5) - grow, roundf(p.y - width * 0.5) - grow,
				width + grow * 2.0, width + grow * 2.0), color)
	# The knot, where it is tied.
	var neck := _points[0] - origin
	draw_rect(Rect2(roundf(neck.x - _knot * 0.5) - grow, roundf(neck.y - _knot * 0.5) - grow,
		_knot + grow * 2.0, _knot + grow * 2.0), color)
