extends Area2D
## Hazard — reusable spike zone (Godot port of GameScene spawnHazard).
## The Tiled object says WHERE the spikes are; the spikes say where it hurts.
## Visual spikes are drawn as simple themeable triangles (Tier-2: optimized for
## Godot rather than transliterating the spike spritesheet frame-picking).
##
## The hurt area used to be the whole Tiled object. Every shipped zone is 32px
## tall with 16px of teeth along its bottom, so the top half was thin air that
## cost a heart -- a child who cleared the spikes they could see was hurt by the
## ones they could not. It is now the row of teeth, a little smaller: collision
## that ends inside the art is forgiving, collision that ends outside it is never
## right (test_collision_fidelity.gd holds this to it).

## The smallest zone a level can ask for, in px.
const MIN_ZONE := 8.0

var _w := 32.0
var _h := 32.0

var _pending := Vector2(32, 32)

@onready var _shape: CollisionShape2D = $CollisionShape2D
@onready var _spikes: Polygon2D = $Spikes

func setup_from_spawn(s: Dictionary) -> void:
	position = Vector2(s["x"], s["y"])
	_pending = Vector2(s.get("width", 32), s.get("height", 32))  # applied in _ready (needs nodes)

func configure(w: float, h: float) -> void:
	_w = maxf(MIN_ZONE, w)
	_h = maxf(MIN_ZONE, h)
	var tip := _tuned("spike_tip_px", 16.0)
	var inset := _tuned("hurt_inset_px", 4.0)
	# Inset at the top and at both ends, never at the floor: the tips and the
	# outer slopes are forgiven, walking into the teeth is not. Held to half the
	# teeth at least, so no inset can tune the spikes harmless.
	var hurt := Vector2(maxf(_w - inset * 2.0, _w * 0.5), maxf(tip - inset, tip * 0.5))
	var rect := RectangleShape2D.new()
	rect.size = hurt
	_shape.shape = rect
	_shape.position = Vector2(_w * 0.5, _h - hurt.y * 0.5)  # centred, sitting on the zone's bottom edge
	_draw_spikes()

func _tuned(key: String, default: float) -> float:
	return float(Config.get_value("COMBAT_TUNING", "hazard/%s" % key, default))

func _ready() -> void:
	configure(_pending.x, _pending.y)
	body_entered.connect(_on_body_entered)
	# Spikes are drawn as small triangles at the bottom of a zone and they are
	# easy to miss on a tablet held at arm's length. A short attenuation (200px)
	# keeps this a WARNING rather than a soundscape: you hear it about a jump
	# before you are on it, and nowhere else in the level.
	AudioManager.attach_loop("amb_hazard", self)

func _draw_spikes() -> void:
	# Row of triangles along the bottom of the zone.
	var pts := PackedVector2Array()
	var tip := _tuned("spike_tip_px", 16.0)
	var base := maxf(1.0, _tuned("spike_base_px", 16.0))  # a zero base would never finish the row
	var y0 := _h
	var x := 0.0
	while x < _w:
		pts.append(Vector2(x, y0))
		pts.append(Vector2(x + base * 0.5, y0 - tip))
		pts.append(Vector2(x + base, y0))
		x += base
	_spikes.polygon = pts
	_spikes.color = ThemeManager.get_color_value("spike")

func _on_body_entered(body: Node) -> void:
	if not body.is_in_group("player"):
		return
	var game := _find_game()
	if game != null:
		game.hurt_player()

func _find_game() -> Node:
	var n := get_parent()
	while n != null:
		if n.has_method("hurt_player"):
			return n
		n = n.get_parent()
	return null
