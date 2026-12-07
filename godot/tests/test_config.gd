extends TestCase
## Phase 0.5: Config autoload returns JSON tuning values via slash paths, with
## graceful fallback for missing keys. Asserts against the JSON directly so
## routine tuning changes never break the test (we test wiring, not values).


func _cfg() -> Node:
	return Engine.get_main_loop().root.get_node("Config")

func _load(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	var d: Dictionary = JSON.parse_string(f.get_as_text())
	f.close()
	return d

func test_ui_values_match_json() -> void:
	var c := _cfg()
	var ui := _load("res://data/tuning/ui_tuning.json")
	assert_almost_eq(float(c.ui("touch/button_size")), float(ui["touch"]["button_size"]), 0.001, "touch size wired from json")
	assert_almost_eq(float(c.ui("math_challenge/correct_delay")), float(ui["math_challenge"]["correct_delay"]), 0.001, "math delay wired")
	assert_eq((c.ui("hud/coin_milestones") as Array).size(), (ui["hud"]["coin_milestones"] as Array).size(), "milestone array wired")

func test_fx_values_match_json() -> void:
	var c := _cfg()
	var fx := _load("res://data/tuning/fx_tuning.json")
	assert_almost_eq(float(c.fx("shake/strength")), float(fx["shake"]["strength"]), 0.001, "fx shake strength wired")
	assert_almost_eq(float(c.fx("burst/coin")), float(fx["burst"]["coin"]), 0.001, "nested fx burst wired")

func test_missing_key_returns_default() -> void:
	var c := _cfg()
	assert_eq(c.ui("nope/missing", 42), 42, "missing path -> default")
	assert_eq(c.fx("also/missing"), null, "missing path -> null when no default")
	assert_true(c.get_value("UI_TUNING", "touch/gap", 0) != 0, "generic get_value resolves a real value")

## BRAND 12 / gate B9: nothing that covers the screen may flash above 0.4 alpha,
## and the hurt pulse is an edge vignette rather than a wash at all. Walked over
## the whole file so a new `*_flash_alpha` cannot be added above the ceiling.
func test_no_flash_is_brighter_than_the_brand_ceiling() -> void:
	var fx := _load("res://data/tuning/fx_tuning.json")
	var ceiling := float(fx["flash_alpha_ceiling"])
	assert_true(ceiling <= 0.4, "the ceiling itself is the brand's 0.4 or under")
	assert_true(fx.has("hurt_vignette"), "the hurt pulse is tuned as a vignette")
	assert_true(float(fx["hurt_vignette"]["alpha"]) <= ceiling, "hurt vignette under the ceiling")
	assert_true(not fx.has("hurt_flash_alpha"), "and the full-screen hurt wash is gone")
	for key in fx.keys():
		if String(key).ends_with("_flash_alpha"):
			assert_true(float(fx[key]) <= ceiling, "%s under the ceiling" % key)

## BRAND 9.3: a hit holds its victim for a few frames. The enemy's is the `snap`
## rung (80ms or under) so a shot never feels like lag, and the crow's own is the
## longer of the two because losing a heart is the heavier event.
func test_hitstop_is_short_and_the_crows_is_the_longer() -> void:
	var c := _cfg()
	var enemy := float(c.fx("hitstop/enemy_defeat_ms", -1.0))
	var crow := float(c.fx("hitstop/player_hurt_ms", -1.0))
	assert_true(enemy >= 0.0 and enemy <= 80.0, "enemy hitstop is a snap (got %s)" % enemy)
	assert_true(crow > enemy, "the crow's is the heavier beat (got %s)" % crow)
	assert_true(crow / 1000.0 < DeathBeat.hold_seconds() * 0.5,
		"and comes out of the stumble beat's own length rather than adding to it")

func test_camera_lead_is_tuned_in_json() -> void:
	var cam := _load("res://data/tuning/camera_tuning.json")
	assert_true(float(cam.get("leadAhead", 0.0)) > 0.0, "leadAhead is set")
	var lerp_share := float(cam.get("leadLerp", 0.0))
	assert_true(lerp_share > 0.0 and lerp_share < 1.0, "leadLerp is a share of the way per tick")
	assert_true(float(cam.get("lerpReferenceHz", 0.0)) > 0.0, "and says which tick it means")
	assert_true(float(cam["leadAhead"]) <= float(cam["deadzone"]["width"]),
		"the lead stays inside the dead zone it shares the screen with")
