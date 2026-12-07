extends Node
class_name PickupMotion
## What makes a thing you can collect look like one: it is as big as its
## drawing, it bobs, and it pops when you take it.
##
## One component for the coin and the big coin, so the two cannot drift apart
## and a third pickup gets all three by adding a line.
##
## THE BOX IS THE DRAWING. The pickup boxes were literals in the .tscn files --
## 20x20 under a coin that fills its 32px frame, 44x44 under a 64px big coin --
## and when the crow's body was narrowed from 40px to 24 so it could fall through
## one-tile holes, the reach of every pickup shrank with it and nobody noticed. A
## child could put the beak 10px into a coin and not collect it. The box now
## comes from sprite_spec.json (`pickup`, per class) the way the crow's body does,
## and test_collision_fidelity.gd fails if it is ever smaller than the art.
##
## THE BOB (BRAND 9.5) moves the sprite, never the Area2D. The pickup box stays
## exactly where the level put it, so what a child can reach does not change
## twice a second and check_level_reachability.py is still describing the game.
## Phase comes from where the coin stands, so a row of coins ripples instead of
## pulsing in unison.
##
## THE POP (BRAND 9.2) has to outlive the coin. Game.collect_coin frees the
## pickup the moment it is touched -- which is right, a coin that lingers can be
## collected twice -- so the sprite is handed to the level and finishes its 140ms
## there, with no collider and nothing left to collect.

var _pickup: Node2D
var _sprite: Node2D
var _rest := Vector2.ZERO
var _time := 0.0
var _amplitude := 0.0
var _rate := 0.0
var _phase := 0.0
var _popped := false

## Fit `pickup`'s collider to its drawing and start `sprite` bobbing.
static func attach(pickup: Area2D, sprite: Node2D, sprite_key: String) -> PickupMotion:
	size_box(pickup, sprite_key)
	var motion := PickupMotion.new()
	motion.name = "PickupMotion"
	motion._pickup = pickup
	motion._sprite = sprite
	pickup.add_child(motion)
	return motion

## The collider, from the spec. A pickup floats, so the box is centred on the
## node the way its `anchor: center` drawing is.
static func size_box(pickup: Area2D, sprite_key: String) -> void:
	var box := SpriteSheet.pickup_box(sprite_key)
	var body := pickup.get_node_or_null("CollisionShape2D") as CollisionShape2D
	if body == null or box == Vector2.ZERO:
		return
	var shape := RectangleShape2D.new()
	shape.size = box
	body.shape = shape
	body.position = Vector2.ZERO

func _ready() -> void:
	_rest = _sprite.position
	# Half the travel either side of where the level put it.
	_amplitude = float(Config.fx("coin/bob_px", 0.0)) * 0.5
	_rate = TAU / maxf(float(Config.fx("coin/bob_period_s", 1.0)), 0.001)
	var ripple := float(Config.fx("coin/bob_ripple_px", 0.0))
	if ripple > 0.0:
		_phase = TAU * _pickup.position.x / ripple
	if _amplitude <= 0.0 or UiFx.reduced_motion():
		set_process(false)

func _process(delta: float) -> void:
	_time += delta
	_sprite.position.y = _rest.y + bob_offset(_time)

## Where the sprite sits, relative to rest, `seconds` into its life. Whole
## pixels: the coin is pixel art and the tiles it hangs beside are on a grid.
func bob_offset(seconds: float) -> float:
	return roundf(sin(seconds * _rate + _phase) * _amplitude)

## Swell and vanish. Call it once the pickup has been collected; the sprite
## leaves the pickup and finishes on its own.
func pop() -> void:
	if _popped or not is_instance_valid(_sprite):
		return
	_popped = true
	set_process(false)
	if UiFx.reduced_motion():
		return
	var world := _pickup.get_parent()
	if world == null:
		return
	var at := _sprite.global_position
	_sprite.get_parent().remove_child(_sprite)
	world.add_child(_sprite)
	_sprite.global_position = at
	var total := float(Config.fx("coin/pop_ms", 0.0)) / 1000.0
	var swell := total * float(Config.fx("coin/pop_rise_share", 0.0))
	var peak := Vector2.ONE * float(Config.fx("coin/pop_scale", 1.0))
	var tween := _sprite.create_tween()
	tween.tween_property(_sprite, "scale", peak, swell).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(_sprite, "scale", Vector2.ZERO, total - swell).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_callback(_sprite.queue_free)
