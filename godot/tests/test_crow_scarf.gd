extends TestCase
## Hörmann's scarf (scripts/entities/crow_scarf.gd; BRAND 2.3).
##
## It is drawn by code beside hand-drawn art, so the things that can go wrong
## are the things art would never get wrong: tied to the wrong pixel, the wrong
## length, on the wrong side of him, or quietly changing what he collides with.

const PLAYER_SCENE := preload("res://scenes/Player.tscn")
const TICK := 1.0 / 60.0

func _root() -> Node:
	return Engine.get_main_loop().root

func _make_player() -> CharacterBody2D:
	var player: CharacterBody2D = PLAYER_SCENE.instantiate()
	player.position = Vector2(400, 300)
	_root().add_child(player)
	return player

func _scarf(player: Node) -> CrowScarf:
	return player.get_node("Scarf") as CrowScarf

func _run(scarf: CrowScarf, ticks: int) -> void:
	for _i in ticks:
		scarf._physics_process(TICK)

func _tip(scarf: CrowScarf) -> Vector2:
	return scarf._points[scarf._points.size() - 1] - scarf._points[0]


## TIED TO HIM, in every frame of every sheet.
##
## The neck points are measurements of today's art. The day he is redrawn they
## are wrong, and nothing else would say so: the scarf would simply be tied to
## the air beside a new crow.
func test_the_knot_is_on_the_crow_in_every_frame() -> void:
	var frames := 0
	for key in CrowScarf.SPRITE_KEYS:
		var entry := SpriteSheet.entry(key)
		var necks: Array = entry.get("neck", [])
		assert_eq(necks.size(), int(entry.get("frames", 0)), "%s names a neck for each of its frames" % key)
		var tex: Texture2D = load(SpriteSheet.path_of(key))
		var img := tex.get_image()
		var fw := int(entry.get("frameWidth", 64))
		var fh := int(entry.get("frameHeight", 64))
		var cols := maxi(1, img.get_width() / fw)
		for i in necks.size():
			var x := int(necks[i][0])
			var y := int(necks[i][1])
			assert_true(x >= 0 and x < fw and y >= 0 and y < fh, "%s frame %d: the neck is inside the frame" % [key, i])
			var drawn := img.get_pixel((i % cols) * fw + x, (i / cols) * fh + y).a > 0.5
			assert_true(drawn, "%s frame %d: (%d, %d) is on the crow, not beside him" % [key, i, x, y])
			frames += 1
	assert_true(frames >= 14, "every crow frame was checked (got %d)" % frames)

func test_it_changes_nothing_about_his_body() -> void:
	var player := _make_player()
	var scarf := _scarf(player)
	assert_true(scarf != null, "the crow wears a scarf")
	var shape := (player.get_node("CollisionShape2D") as CollisionShape2D).shape as RectangleShape2D
	assert_eq(shape.size, SpriteSheet.body_box("crow_walk"), "his collider is still the declared body box")
	var sprite := player.get_node("Sprite") as AnimatedSprite2D
	assert_eq(sprite.offset, SpriteSheet.anchor_offset("crow_walk", SpriteSheet.grounding_sink()),
		"his sprite is still anchored where it was")
	assert_eq(scarf.get_child_count(), 0, "and the scarf is a plain Node2D that draws: no collider, no area, nothing under it")
	player.free()

func test_it_is_the_length_the_brand_asks_for() -> void:
	var length := float(Config.fx("scarf/length_px"))
	assert_true(length >= 20.0 and length <= 28.0, "BRAND 2.3: trailing 20-28px (tuned to %s)" % length)
	var player := _make_player()
	var scarf := _scarf(player)
	player.velocity = Vector2(160, 0)
	_run(scarf, 90)
	var total := 0.0
	for i in range(1, scarf._points.size()):
		total += scarf._points[i].distance_to(scarf._points[i - 1])
	assert_almost_eq(total, length, 0.5, "and running flat out does not stretch it")
	player.free()

func test_it_streams_behind_him_when_he_runs() -> void:
	var player := _make_player()
	var scarf := _scarf(player)
	var sprite := player.get_node("Sprite") as AnimatedSprite2D
	player.velocity = Vector2(160, 0)
	_run(scarf, 90)
	var right := _tip(scarf)
	assert_true(right.x < -12.0 and absf(right.y) < absf(right.x),
		"running right, it trails left and more across than down (%s)" % right)

	sprite.flip_h = true
	player.velocity = Vector2(-160, 0)
	_run(scarf, 90)
	var left := _tip(scarf)
	assert_true(left.x > 12.0 and absf(left.y) < absf(left.x),
		"turn round and it comes round with him (%s)" % left)
	player.free()

func test_it_settles_behind_him_and_never_across_his_chest() -> void:
	var player := _make_player()
	var scarf := _scarf(player)
	player.velocity = Vector2(160, 0)
	_run(scarf, 60)
	# A dead stop is when it swings hardest toward his front.
	player.velocity = Vector2.ZERO
	var furthest_forward := -INF
	for _i in 120:
		scarf._physics_process(TICK)
		for i in range(1, scarf._points.size()):
			furthest_forward = maxf(furthest_forward, scarf._points[i].x - scarf._points[0].x)
	assert_true(furthest_forward <= 0.001, "no link ever passes the knot (%f)" % furthest_forward)
	var before := _tip(scarf)
	_run(scarf, 1)
	assert_true(_tip(scarf).distance_to(before) < 1.0, "and two seconds on it has settled")
	assert_true(before.x < 0.0, "behind him (%s)" % before)
	player.free()

func test_it_lifts_as_he_falls_and_droops_as_he_rises() -> void:
	var player := _make_player()
	var scarf := _scarf(player)
	_run(scarf, 90)
	var standing := _tip(scarf).y
	player.velocity = Vector2(0, 400)
	_run(scarf, 30)
	var falling := _tip(scarf).y
	player.velocity = Vector2(0, -400)
	_run(scarf, 30)
	var rising := _tip(scarf).y
	assert_true(falling < standing, "falling, the tip rides higher than at rest (%f < %f)" % [falling, standing])
	assert_true(rising > standing, "rising, it trails under him (%f > %f)" % [rising, standing])
	player.free()

func test_the_knot_follows_his_head_and_mirrors_when_he_turns() -> void:
	var player := _make_player()
	var scarf := _scarf(player)
	var sprite := player.get_node("Sprite") as AnimatedSprite2D
	sprite.flip_h = false
	var facing_right := scarf.neck_local()
	sprite.flip_h = true
	var facing_left := scarf.neck_local()
	assert_almost_eq(facing_left.x - sprite.offset.x, -(facing_right.x - sprite.offset.x), 0.001,
		"the knot mirrors across the sprite when he faces the other way")
	assert_almost_eq(facing_left.y, facing_right.y, 0.001, "at the same height")
	assert_true(facing_right.y < 0.0 and facing_right.y > -64.0, "and it is on him, above his feet")
	sprite.flip_h = false
	sprite.scale = Vector2(1.0, 0.5)
	assert_almost_eq(scarf.neck_local().y, facing_right.y * 0.5, 0.001, "squash him and the knot goes down with his head")
	player.free()

## A respawn moves him a screen in one tick.
func test_being_moved_does_not_drag_it_across_the_level() -> void:
	var player := _make_player()
	var scarf := _scarf(player)
	_run(scarf, 30)
	player.position += Vector2(900, -200)
	_run(scarf, 1)
	var length := float(Config.fx("scarf/length_px"))
	for i in scarf._points.size():
		assert_true(scarf._points[i].distance_to(scarf._points[0]) <= length + 0.5,
			"link %d arrived with him" % i)
	player.free()
