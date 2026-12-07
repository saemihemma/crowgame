extends Node
class_name WorldAmbience
## The air of a world: pollen and leaves, cave motes, confetti, embers, snow.
##
## brand/LEVEL_ART_BIBLE.md gives every world a "Particles" line and BRAND_SYSTEM
## 9.5 says nothing on screen is ever perfectly still. Until this node the space
## between the parallax and the platforms was the one thing in every level that
## never moved.
##
## WHY IT IS NOT GPUParticles2D. On the web export every new particle material
## links a WebGL program the first time it is drawn, and that link stalls the
## frame -- a child sees the level hitch as they walk in. So this simulates a
## small, HARD-CAPPED set of motes itself and draws each one as a handful of
## pixel-snapped rectangles. No materials, no textures, no shaders, and every
## mote lives in a packed array sized once at _ready: nothing is allocated per
## frame.
##
## WHERE IT DRAWS. On its own CanvasLayer above the parallax and BELOW the world,
## so a mote can never cover the crow, a coin, an owl or a hazard -- they are
## all in front of it by construction, not by tuning. A second, much sparser pass
## of one- and two-pixel specks sits just in front of the world for depth.
## Motes live in SCREEN space and wrap around the view; each has a `depth` that
## slides it against the camera the way a ParallaxLayer's motion_scale does, so
## the air has parallax without owning any world coordinates.
##
## IT BELONGS TO THE LEVEL. Game adds it under the level's own World node, so it
## leaves with the level; nothing here outlives a door.
##
## WHAT A WORLD GETS is data: fx_tuning.json `ambience/worlds/<theme id>` is a
## list of mote types, each naming a drawing primitive, palette ROLES for its
## colours, and ranges for everything else. Adding a world, or retuning one, is
## an edit to that file.

## The drawing primitives a mote type can name in `shape`.
enum Shape { DOT, TUMBLE, GLINT, PUFF, BALLOON, STREAK }
const SHAPES := {
	"dot": Shape.DOT,
	"tumble": Shape.TUMBLE,
	"glint": Shape.GLINT,
	"puff": Shape.PUFF,
	"balloon": Shape.BALLOON,
	"streak": Shape.STREAK,
}
const BACK := 0
const FRONT := 1

# The primitives' own geometry. These are the drawing, the way a sprite's pixels
# are the drawing, so they sit beside it; how many, how fast, how big and what
# colour are all in fx_tuning.json.
## Poses a tumbling sliver turns through in one sway.
const TUMBLE_POSES := 4
## A glint is a cross only for the bright half of the time it is lit.
const GLINT_CROSS_ABOVE := 0.5
## Where in its band a formation stands: the middle, all of it, so the wave is
## the only thing that moves its line.
const FORMATION_V := 0.5
## A streak's three steps, foot to head.
const STREAK_STEPS := 3.0
const STREAK_MID_ALPHA := 0.6
const STREAK_TAIL_ALPHA := 0.3
const BALLOON_SHINE_ALPHA := 0.5
## How much of each corner a puff and a balloon lose, so neither is a square.
const CORNER := 2.0

## One CanvasLayer's worth of motes. Its _draw is the whole renderer.
class MotePass extends Node2D:
	var ambience: WorldAmbience
	var which := 0
	func _draw() -> void:
		ambience.draw_pass(self, which)

var _count := 0
var _still := false
var _margin := 0.0
var _time_scale := 1.0

# One entry per mote. Parallel packed arrays rather than an array of objects:
# the frame loop touches every mote twice, and this way it touches no heap.
var _u := PackedFloat32Array()        # 0..1 across the wrapping field
var _v := PackedFloat32Array()        # 0..1 down the type's band
var _vx := PackedFloat32Array()       # px/s
var _vy := PackedFloat32Array()       # px/s
var _phase := PackedFloat32Array()    # 0..1, drives sway, tumble and twinkle
var _rate := PackedFloat32Array()     # phase turns per second
var _sway := PackedFloat32Array()     # px
var _depth := PackedFloat32Array()    # 0 = pinned to the screen, 1 = moves with the world
var _size := PackedFloat32Array()     # px
var _width := PackedFloat32Array()    # px, for the shapes that are not square
var _color := PackedColorArray()
var _kind := PackedInt32Array()       # index into the per-type arrays below

# One entry per mote type.
var _t_shape := PackedInt32Array()
var _t_pass := PackedInt32Array()
var _t_band_top := PackedFloat32Array()
var _t_band_bottom := PackedFloat32Array()
var _t_sway_y := PackedByteArray()
var _t_fade_up := PackedByteArray()
var _t_duty := PackedFloat32Array()
var _ink := Color.BLACK
var _shine := Color.WHITE

var _passes: Array[MotePass] = []
var _cam := Vector2.ZERO
var _view := Vector2.ZERO
var _drawn_cam := Vector2.INF
var _drawn_view := Vector2.INF

func _ready() -> void:
	name = "WorldAmbience"
	_build(ThemeManager.get_theme_id())
	if _count == 0:
		set_process(false)
		return
	_add_pass(BACK, int(Config.fx("ambience/back_layer", 0)))
	if _has_front():
		_add_pass(FRONT, int(Config.fx("ambience/front_layer", 0)))
	# Still means still: a reduced-motion field is laid out once and only ever
	# slides with the camera, which is the child moving and not the air.
	if _still:
		_time_scale = 0.0

## How many motes are alive. The cap in fx_tuning is a promise about cost, so a
## test reads this rather than trusting the arithmetic.
func mote_count() -> int:
	return _count

func _has_front() -> bool:
	for k in _kind:
		if _t_pass[k] == FRONT:
			return true
	return false

func _add_pass(which: int, layer_index: int) -> void:
	var layer := CanvasLayer.new()
	layer.layer = layer_index
	var mote_pass := MotePass.new()
	mote_pass.ambience = self
	mote_pass.which = which
	layer.add_child(mote_pass)
	add_child(layer)
	_passes.append(mote_pass)

# ─── Building the field ───────────────────────────────────

func _build(world: String) -> void:
	var types: Variant = Config.fx("ambience/worlds/%s" % world, [])
	if not (types is Array):
		return
	_still = UiFx.reduced_motion()
	_margin = float(Config.fx("ambience/margin_px", 0.0))
	_ink = ThemeManager.get_color_value("ink")
	_shine = ThemeManager.get_color_value("paper")
	var cap := int(Config.fx("ambience/max_motes", 0))
	var keep := float(Config.fx("ambience/reduced_motion_keep", 1.0)) if _still else 1.0

	# Seeded from the world, so a level looks the same on every visit and a
	# before/after pair of captures differs by the change rather than by luck.
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(world) + int(Config.fx("ambience/seed", 0))

	for raw in types:
		if not (raw is Dictionary):
			continue
		var spec: Dictionary = raw
		var shape_name := String(spec.get("shape", "dot"))
		if not SHAPES.has(shape_name):
			push_warning("[WorldAmbience] unknown shape '%s' in %s" % [shape_name, world])
			continue
		var kind := _t_shape.size()
		_t_shape.append(int(SHAPES[shape_name]))
		_t_pass.append(FRONT if String(spec.get("layer", "back")) == "front" else BACK)
		var band := _range(spec, "band", 0.0, 1.0)
		_t_band_top.append(band.x)
		_t_band_bottom.append(band.y)
		_t_sway_y.append(1 if String(spec.get("sway_axis", "x")) == "y" else 0)
		_t_fade_up.append(1 if bool(spec.get("fade_up", false)) else 0)
		_t_duty.append(float(spec.get("duty", 1.0)))

		# `waves` turns a type from a scatter into a formation: its motes are
		# spaced evenly across the field and their sway is phased by where they
		# stand, so a row of streaks rises and falls as one ribbon.
		var waves := float(spec.get("waves", 0.0))
		var want := int(ceil(float(spec.get("count", 0)) * keep))
		var roles: Array = spec.get("colors", [])
		var alpha := float(spec.get("alpha", 1.0))
		for _i in want:
			if _count >= cap:
				return
			var role := String(roles[rng.randi() % roles.size()]) if not roles.is_empty() else "paper"
			var period := _pick(rng, spec, "period_s", 1.0, 1.0)
			var u := rng.randf() if waves <= 0.0 else (float(_i) + rng.randf()) / float(want)
			_u.append(u)
			_v.append(rng.randf() if waves <= 0.0 else FORMATION_V)
			_vx.append(_pick(rng, spec, "vx", 0.0, 0.0))
			_vy.append(_pick(rng, spec, "vy", 0.0, 0.0))
			_phase.append(rng.randf() if waves <= 0.0 else fposmod(u * waves, 1.0))
			_rate.append(1.0 / maxf(period, 0.001))
			_sway.append(_pick(rng, spec, "sway_px", 0.0, 0.0))
			_depth.append(_pick(rng, spec, "depth", 0.0, 0.0))
			_size.append(roundf(_pick(rng, spec, "size", 1.0, 1.0)))
			_width.append(roundf(_pick(rng, spec, "width", 1.0, 1.0)))
			_color.append(Color(ThemeManager.get_color_value(role), alpha))
			_kind.append(kind)
			_count += 1

## A `[low, high]` pair from a type's spec; a bare number is both ends.
func _range(spec: Dictionary, key: String, low: float, high: float) -> Vector2:
	var value: Variant = spec.get(key, null)
	if value is Array and (value as Array).size() >= 2:
		return Vector2(float(value[0]), float(value[1]))
	if value is float or value is int:
		return Vector2(float(value), float(value))
	return Vector2(low, high)

func _pick(rng: RandomNumberGenerator, spec: Dictionary, key: String, low: float, high: float) -> float:
	var r := _range(spec, key, low, high)
	return rng.randf_range(r.x, r.y)

# ─── Every frame ──────────────────────────────────────────

func _process(delta: float) -> void:
	var viewport := get_viewport()
	_view = viewport.get_visible_rect().size
	var camera := viewport.get_camera_2d()
	if camera != null:
		_cam = camera.get_screen_center_position()
	var dt := delta * _time_scale
	if dt > 0.0:
		var field_w := _view.x + _margin * 2.0
		for i in _count:
			var k := _kind[i]
			var band_h := (_t_band_bottom[k] - _t_band_top[k]) * _view.y + _margin * 2.0
			_u[i] = fposmod(_u[i] + _vx[i] * dt / field_w, 1.0)
			_v[i] = fposmod(_v[i] + _vy[i] * dt / band_h, 1.0)
			_phase[i] = fposmod(_phase[i] + _rate[i] * dt, 1.0)
	# A still field only changes when the view does, so it is only redrawn then.
	if dt <= 0.0 and _cam == _drawn_cam and _view == _drawn_view:
		return
	_drawn_cam = _cam
	_drawn_view = _view
	for mote_pass in _passes:
		mote_pass.queue_redraw()

## Draw one pass. Called from that pass's _draw, so `canvas` is the node whose
## canvas item the rectangles land on.
func draw_pass(canvas: CanvasItem, which: int) -> void:
	var field_w := _view.x + _margin * 2.0
	for i in _count:
		var k := _kind[i]
		if _t_pass[k] != which:
			continue
		var top := _t_band_top[k] * _view.y - _margin
		var band_h := (_t_band_bottom[k] - _t_band_top[k]) * _view.y + _margin * 2.0
		var depth := _depth[i]
		var x := fposmod(_u[i] * field_w - _cam.x * depth, field_w) - _margin
		var y := fposmod(_v[i] * band_h - _cam.y * depth, band_h)
		var phase := _phase[i]
		var color := _color[i]
		# Smoke thins and an ember cools as it climbs: 1 at the foot of the band,
		# 0 at the top, read before the sway moves the mote off its own track.
		var rise := y / band_h
		if _t_fade_up[k] == 1:
			color.a *= rise
		var swing := sin(phase * TAU) * _sway[i]
		if _t_sway_y[k] == 1:
			y += swing
		else:
			x += swing
		# Whole pixels only. A mote at a fractional position is a blurred mote
		# on any display that is not an exact multiple of the art.
		x = floorf(x)
		y = floorf(y + top)
		_draw_mote(canvas, _t_shape[k], x, y, _size[i], _width[i], phase, rise, _t_duty[k], color)

func _draw_mote(canvas: CanvasItem, shape: int, x: float, y: float, s: float, w: float,
		phase: float, rise: float, duty: float, color: Color) -> void:
	match shape:
		Shape.DOT:
			canvas.draw_rect(Rect2(x, y, s, s), color)
		Shape.TUMBLE:
			# A sliver turning over: flat, tilted, on edge, tilted the other way.
			# Four poses per sway, so a leaf rocks as it swings.
			var half := maxf(1.0, floorf(s * 0.5))
			match int(phase * TUMBLE_POSES) % TUMBLE_POSES:
				0:
					canvas.draw_rect(Rect2(x, y, s, half), color)
				1:
					canvas.draw_rect(Rect2(x, y, half, half), color)
					canvas.draw_rect(Rect2(x + half, y + half, half, half), color)
				2:
					canvas.draw_rect(Rect2(x, y, half, s), color)
				_:
					canvas.draw_rect(Rect2(x + half, y, half, half), color)
					canvas.draw_rect(Rect2(x, y + half, half, half), color)
		Shape.GLINT:
			# Dark, a point, a cross, a point, dark. `duty` is how much of the
			# cycle it is lit at all, so a rare spark is a small duty on a long
			# period rather than a second kind of mote.
			if phase >= duty:
				return
			var lit := 1.0 - absf(phase / duty * 2.0 - 1.0)
			if lit > GLINT_CROSS_ABOVE:
				canvas.draw_rect(Rect2(x - s, y, s * 3.0, s), color)
				canvas.draw_rect(Rect2(x, y - s, s, s), color)
				canvas.draw_rect(Rect2(x, y + s, s, s), color)
			else:
				canvas.draw_rect(Rect2(x, y, s, s), color)
		# The shapes below are built from rectangles that TOUCH and never
		# overlap: these colours carry alpha, and two overlapping rectangles
		# would draw their shared pixels twice as dense.
		Shape.PUFF:
			# Grows as it climbs, and only ever by whole pixels.
			var grown := s + floorf(s * (1.0 - rise))
			canvas.draw_rect(Rect2(x, y, grown, grown), color)
			canvas.draw_rect(Rect2(x + CORNER, y - CORNER, grown - CORNER * 2.0, CORNER), color)
			canvas.draw_rect(Rect2(x + CORNER, y + grown, grown - CORNER * 2.0, CORNER), color)
		Shape.BALLOON:
			# A body with its corners cut, a shine, a knot and a string.
			canvas.draw_rect(Rect2(x + CORNER, y, s - CORNER * 2.0, CORNER), color)
			canvas.draw_rect(Rect2(x, y + CORNER, s, s), color)
			canvas.draw_rect(Rect2(x + CORNER, y + CORNER + s, s - CORNER * 2.0, CORNER), color)
			var mid := x + floorf(s * 0.5)
			var foot := y + s + CORNER * 2.0
			canvas.draw_rect(Rect2(mid - 1.0, foot, 2.0, 1.0), color)
			canvas.draw_rect(Rect2(mid, foot + 1.0, 1.0, s), Color(_shine, color.a * BALLOON_SHINE_ALPHA))
		Shape.STREAK:
			# A ray of the curtain, standing on (x, y): brightest along its foot
			# and thinning upward, in three flat steps rather than a gradient.
			# The feet follow the wave and the heads are ragged, which is what
			# makes a row of these read as a hanging curtain.
			var step := maxf(1.0, floorf(s / STREAK_STEPS))
			canvas.draw_rect(Rect2(x, y - step * 3.0, w, step), Color(color, color.a * STREAK_TAIL_ALPHA))
			canvas.draw_rect(Rect2(x, y - step * 2.0, w, step), Color(color, color.a * STREAK_MID_ALPHA))
			canvas.draw_rect(Rect2(x, y - step, w, step), color)
