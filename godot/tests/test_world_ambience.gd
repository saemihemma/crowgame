extends TestCase
## The air of each world (scripts/ui/fx/world_ambience.gd).
##
## Three promises, and each of them fails without anything looking broken:
##
## 1. It is CHEAP. The field is hard-capped; a world tuned past the cap would
##    still draw, just slower, on the phones this game is for.
## 2. It LEAVES WITH THE LEVEL. One field per level, and none left behind by a
##    door -- a leak here is invisible until the tenth level of a session.
## 3. It is the WORLD'S. Every colour is a role the world's own palette defines,
##    so a typo is a failure here and not a white mote in a child's forest.

const GAME_SCENE := preload("res://scenes/Game.tscn")

func _root() -> Node:
	return Engine.get_main_loop().root

func _worlds() -> Dictionary:
	var worlds: Variant = Config.fx("ambience/worlds", {})
	return worlds if worlds is Dictionary else {}

func _count_ambience(node: Node) -> int:
	var n := 1 if node is WorldAmbience else 0
	for child in node.get_children():
		n += _count_ambience(child)
	return n

func _find_ambience(node: Node) -> WorldAmbience:
	if node is WorldAmbience:
		return node
	for child in node.get_children():
		var found := _find_ambience(child)
		if found != null:
			return found
	return null

## A field built for a world outside any level, so the tuning can be checked for
## all five without loading fifteen maps.
func _field_for(world: String) -> WorldAmbience:
	ThemeManager.set_theme(world)
	var field := WorldAmbience.new()
	_root().add_child(field)
	return field

func _set_reduced_motion(on: bool) -> void:
	var ui: Dictionary = DataManager.get_dict("UI_TUNING")
	var a11y: Dictionary = ui.get("a11y", {})
	ui["a11y"] = a11y
	a11y["reduced_motion"] = on


func test_every_world_has_air() -> void:
	var worlds := _worlds()
	for key in ThemeManager.THEME_KEYS:
		var id := String(DataManager.get_dict(key).get("id", ""))
		assert_true(worlds.has(id) and (worlds[id] as Array).size() >= 2,
			"%s has at least two kinds of mote (BRAND 9.5)" % id)

func test_every_colour_is_a_role_that_world_defines() -> void:
	var worlds := _worlds()
	for key in ThemeManager.THEME_KEYS:
		var theme := DataManager.get_dict(key)
		var id := String(theme.get("id", ""))
		var palette: Dictionary = theme.get("palette", {})
		for spec in worlds.get(id, []):
			assert_true(WorldAmbience.SHAPES.has(String(spec.get("shape", ""))),
				"%s / %s names a shape the node can draw" % [id, spec.get("_what", "?")])
			assert_true(not (spec.get("colors", []) as Array).is_empty(),
				"%s / %s names its colours" % [id, spec.get("_what", "?")])
			for role in spec.get("colors", []):
				assert_true(palette.has(String(role)),
					"%s / %s: '%s' is a role in that world's palette" % [id, spec.get("_what", "?"), role])

## Everything on the back pass is behind the crow by construction. The front pass
## is not, so what may go on it is pinned here rather than left to taste.
func test_nothing_in_front_of_the_world_is_big_enough_to_hide_anything() -> void:
	var worlds := _worlds()
	var front := 0
	for id in worlds:
		for spec in worlds[id]:
			if String(spec.get("layer", "back")) != "front":
				continue
			front += 1
			var where := "%s / %s" % [id, spec.get("_what", "?")]
			assert_eq(String(spec.get("shape", "")), "dot", "%s is a plain dot" % where)
			assert_true(float((spec.get("size", [1, 1]) as Array)[1]) <= 2.0, "%s is at most 2px" % where)
			assert_true(int(spec.get("count", 0)) <= 4, "%s is sparse" % where)
	assert_true(front > 0, "the check above looked at something")
	assert_true(int(Config.fx("ambience/back_layer", 0)) < 0,
		"the back pass is on a canvas layer below the world's")

func test_no_world_exceeds_the_cap() -> void:
	var was := ThemeManager.get_theme_id()
	var cap := int(Config.fx("ambience/max_motes", 0))
	assert_true(cap > 0, "there is a cap")
	for id in _worlds():
		var asked := 0
		for spec in _worlds()[id]:
			asked += int(spec.get("count", 0))
		var field := _field_for(id)
		assert_true(field.mote_count() > 0, "%s has motes" % id)
		assert_true(field.mote_count() <= cap, "%s stays under the cap" % id)
		assert_eq(field.mote_count(), mini(asked, cap), "%s builds what its tuning asks for" % id)
		field.free()
	ThemeManager.set_theme(was)

## The cap is enforced by the node, not by whoever last edited the JSON.
func test_the_cap_holds_even_when_the_tuning_asks_for_more() -> void:
	var was := ThemeManager.get_theme_id()
	var fx: Dictionary = DataManager.get_dict("FX_TUNING")
	var ambience: Dictionary = fx["ambience"]
	var cap: Variant = ambience["max_motes"]
	ambience["max_motes"] = 5
	var field := _field_for("emberwood")
	assert_eq(field.mote_count(), 5, "a field asked for more than the cap builds exactly the cap")
	field.free()
	ambience["max_motes"] = cap
	ThemeManager.set_theme(was)

func test_reduced_motion_is_sparse_and_still() -> void:
	var was_theme := ThemeManager.get_theme_id()
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(false)
	var full := _field_for("aurora_spire")
	var full_count := full.mote_count()
	full.free()

	_set_reduced_motion(true)
	var field := _field_for("aurora_spire")
	assert_true(field.mote_count() > 0, "a child who asked for less motion still gets a world with air in it")
	assert_true(field.mote_count() < full_count, "but less of it (%d of %d)" % [field.mote_count(), full_count])
	var u_before := field._u.duplicate()
	var v_before := field._v.duplicate()
	var phase_before := field._phase.duplicate()
	field._process(0.5)
	assert_true(field._u == u_before and field._v == v_before and field._phase == phase_before,
		"and none of it drifts, sways or twinkles")
	field.free()
	_set_reduced_motion(was)
	ThemeManager.set_theme(was_theme)

func test_motes_move_by_time_not_by_frames() -> void:
	var was := ThemeManager.get_theme_id()
	var one := _field_for("geyserworks")
	var many := _field_for("geyserworks")
	one._process(0.5)
	for _i in 30:
		many._process(0.5 / 30.0)
	var worst := 0.0
	for i in one.mote_count():
		worst = maxf(worst, absf(one._v[i] - many._v[i]))
	assert_true(worst < 0.001, "half a second is the same half second at 2 fps and at 60 (off by %f)" % worst)
	one.free()
	many.free()
	ThemeManager.set_theme(was)

## One field per level, under the level's own World node, and a door takes the
## old one with it.
func test_a_level_has_one_field_and_a_door_does_not_leave_one_behind() -> void:
	var was_level: String = LevelManager.get_current_level_key()
	var was_theme: String = ThemeManager.get_theme_id()
	var before := _count_ambience(_root())
	var g: Node2D = GAME_SCENE.instantiate()
	g.level_key = "level_01"
	_root().add_child(g)
	assert_eq(_count_ambience(g), 1, "a level has exactly one field")
	assert_true(_find_ambience(g).get_parent().name == "World", "and it belongs to that level's World")
	var first := _find_ambience(g)

	await g._swap_level("level_04")
	await Engine.get_main_loop().process_frame
	assert_true(not is_instance_valid(first), "the old level's field was freed with it")
	assert_eq(_count_ambience(g), 1, "and the next level has exactly one of its own")
	await g._swap_level("level_07")
	await Engine.get_main_loop().process_frame
	assert_eq(_count_ambience(g), 1, "still one, two doors later")

	g.free()
	assert_eq(_count_ambience(_root()), before, "and none outlives the game scene")
	LevelManager.set_current_level(was_level)
	ThemeManager.set_theme(was_theme)
