extends TestCase
## Collectibles: as big as they are drawn, bobbing, and popping when taken
## (scripts/entities/pickup_motion.gd; BRAND 9.2 and 9.5).

const GAME_SCENE := preload("res://scenes/Game.tscn")
const COIN_SCENE := preload("res://scenes/Coin.tscn")
const BIG_COIN_SCENE := preload("res://scenes/BigCoin.tscn")
const PICKUPS := {"coin": COIN_SCENE, "big_coin": BIG_COIN_SCENE}

func _root() -> Node:
	return Engine.get_main_loop().root

func _make_game() -> Node2D:
	var g: Node2D = GAME_SCENE.instantiate()
	g.level_key = "level_01"
	_root().add_child(g)
	return g

func _first_coin(world: Node) -> Area2D:
	for child in world.get_children():
		if child.scene_file_path.get_file() == "Coin.tscn":
			return child
	return null

func _set_reduced_motion(on: bool) -> void:
	var ui: Dictionary = DataManager.get_dict("UI_TUNING")
	var a11y: Dictionary = ui.get("a11y", {})
	ui["a11y"] = a11y
	a11y["reduced_motion"] = on


## A PICKUP IS NEVER SMALLER THAN ITS DRAWING.
##
## The mirror image of the crow's rule. A body box has to end inside the art,
## because there is nothing outside it to stand on; a pickup box has to reach the
## edge of the art, because a child who has put the crow's beak into a coin has
## collected it as far as they are concerned. Measured over every frame of the
## spin, since the coin is 32px face-on and 12px edge-on.
func test_a_pickup_box_is_never_smaller_than_its_drawing() -> void:
	for key in PICKUPS:
		var box := SpriteSheet.pickup_box(key)
		assert_true(box != Vector2.ZERO, "%s declares a pickup box" % key)
		var path := SpriteSheet.path_of(key)
		var tex: Texture2D = load(path) if ResourceLoader.exists(path) else null
		assert_true(tex != null, "the %s sheet loads" % key)
		if tex == null or box == Vector2.ZERO:
			continue
		var img := tex.get_image()
		var entry := SpriteSheet.entry(key)
		var fw := int(entry.get("frameWidth", 0))
		var fh := int(entry.get("frameHeight", 0))
		var widest := 0
		var tallest := 0
		for fy in maxi(1, img.get_height() / fh):
			for fx in maxi(1, img.get_width() / fw):
				var used := img.get_region(Rect2i(fx * fw, fy * fh, fw, fh)).get_used_rect()
				widest = maxi(widest, used.size.x)
				tallest = maxi(tallest, used.size.y)
		assert_true(widest > 0, "the %s sheet has something drawn in it" % key)
		assert_true(int(box.x) >= widest and int(box.y) >= tallest,
			"%s is drawn %dx%d but can only be collected inside %dx%d" % [
				key, widest, tallest, int(box.x), int(box.y)])

## Declaring a box is not having one: the scene has to be wearing it.
func test_the_scene_wears_the_declared_box() -> void:
	for key in PICKUPS:
		var pickup: Area2D = PICKUPS[key].instantiate()
		_root().add_child(pickup)
		var shape := (pickup.get_node("CollisionShape2D") as CollisionShape2D).shape as RectangleShape2D
		assert_eq(shape.size, SpriteSheet.pickup_box(key), "%s collides where the spec says" % key)
		pickup.free()

func test_a_coin_bobs_its_drawing_and_not_its_box() -> void:
	var coin: Area2D = COIN_SCENE.instantiate()
	coin.position = Vector2(320, 200)
	_root().add_child(coin)
	var motion := coin.get_node("PickupMotion") as PickupMotion
	var sprite := coin.get_node("Anim") as Node2D
	var travel := float(Config.fx("coin/bob_px"))
	var period := float(Config.fx("coin/bob_period_s"))
	var low := INF
	var high := -INF
	var steps := 64
	for i in steps:
		motion._process(period / steps)
		low = minf(low, sprite.position.y)
		high = maxf(high, sprite.position.y)
		assert_almost_eq(sprite.position.y, roundf(sprite.position.y), 0.0001, "the bob lands on whole pixels")
	assert_almost_eq(high - low, travel, 0.0001, "one period carries the drawing the whole bob")
	assert_eq(coin.position, Vector2(320, 200), "and the coin itself -- the thing you collect -- has not moved")
	assert_almost_eq(motion.bob_offset(0.3), motion.bob_offset(0.3 + period), 0.0001, "it repeats every period")
	coin.free()

## "Phase-offset by index so a row of coins ripples instead of pulsing in unison."
func test_a_row_of_coins_ripples() -> void:
	var row: Array[Area2D] = []
	for i in 3:
		var coin: Area2D = COIN_SCENE.instantiate()
		coin.position = Vector2(320 + i * 32, 200)
		_root().add_child(coin)
		row.append(coin)
	var twin: Area2D = COIN_SCENE.instantiate()
	twin.position = Vector2(320, 120)
	_root().add_child(twin)

	var period := float(Config.fx("coin/bob_period_s"))
	var differ := false
	var same := true
	for i in 16:
		var t := period * i / 16.0
		var first := (row[0].get_node("PickupMotion") as PickupMotion).bob_offset(t)
		if first != (row[1].get_node("PickupMotion") as PickupMotion).bob_offset(t):
			differ = true
		if first != (twin.get_node("PickupMotion") as PickupMotion).bob_offset(t):
			same = false
	assert_true(differ, "neighbours in a row are out of step")
	assert_true(same, "and it is the place along the row that decides, so a column moves together")
	for coin in row:
		coin.free()
	twin.free()

func test_a_collected_coin_pops_and_counts_once() -> void:
	var g := _make_game()
	var world := g.get_node("World")
	var coin := _first_coin(world)
	var sprite := coin.get_node("Anim") as Node2D
	var before: int = g.coin_count
	var player: Node = g.get_player()

	coin._on_body_entered(player)
	coin._on_body_entered(player)
	assert_eq(int(g.coin_count), before + 1, "touching a coin twice in one frame is still one coin")
	assert_true(coin.is_queued_for_deletion(), "the coin itself is gone at once: nothing is left to collect")
	assert_true(is_instance_valid(sprite) and sprite.get_parent() == world,
		"its drawing stays behind in the level to pop")

	var peak := 1.0
	var deadline := Time.get_ticks_msec() + 1000
	while is_instance_valid(sprite) and Time.get_ticks_msec() < deadline:
		peak = maxf(peak, sprite.scale.x)
		await Engine.get_main_loop().process_frame
	assert_true(peak > 1.0, "it swells first (peaked at %.2f)" % peak)
	assert_true(not is_instance_valid(sprite), "and then it is gone, and frees itself")
	g.free()

func test_reduced_motion_neither_bobs_nor_pops() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(true)
	var g := _make_game()
	var coin := _first_coin(g.get_node("World"))
	var sprite := coin.get_node("Anim") as Node2D
	var motion := coin.get_node("PickupMotion") as PickupMotion
	assert_true(not motion.is_processing(), "a child who asked for less motion gets coins that hold still")
	var before: int = g.coin_count
	coin._on_body_entered(g.get_player())
	assert_eq(int(g.coin_count), before + 1, "the coin still counts")
	assert_true(sprite.get_parent() == coin, "and simply goes with its coin, with no pop")
	g.free()
	_set_reduced_motion(was)
