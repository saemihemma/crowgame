extends Area2D
## Coin — reusable collectible (Godot port of GameScene spawnCoin/collectCoin).
## Spinning 9-frame animation (12 fps). On player overlap it notifies the Game,
## which increments the count and emits coins_changed. Its pickup box, its bob
## and its pop when collected are PickupMotion's.

const SPRITE_KEY := "coin"

@onready var _anim: AnimatedSprite2D = $Anim
var _motion: PickupMotion

func setup_from_spawn(s: Dictionary) -> void:
	position = Vector2(s["x"], s["y"])

func _ready() -> void:
	_anim.sprite_frames = SpriteSheet.frames(SPRITE_KEY)
	_anim.offset = SpriteSheet.anchor_offset(SPRITE_KEY)
	_anim.play("spin")
	_motion = PickupMotion.attach(self, _anim, SPRITE_KEY)
	body_entered.connect(_on_body_entered)

func _on_body_entered(body: Node) -> void:
	# Already taken this frame: the Game frees a collected coin, and a freed coin
	# is still here until the frame ends.
	if is_queued_for_deletion() or not body.is_in_group("player"):
		return
	var game := _find_game()
	if game != null:
		game.collect_coin(self)
	else:
		queue_free()
	# Only if the Game actually took it -- it declines while a door is closing.
	if is_queued_for_deletion():
		_motion.pop()

func _find_game() -> Node:
	var n := get_parent()
	while n != null:
		if n.has_method("collect_coin"):
			return n
		n = n.get_parent()
	return null
