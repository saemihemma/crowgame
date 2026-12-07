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
