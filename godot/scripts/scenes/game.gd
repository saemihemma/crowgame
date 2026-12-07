extends Node2D
## Game — Godot port of the GameScene core: level load, spawns, coins, lives,
## hazards, doors, camera follow, hurt/respawn/death, and pit death.
## NPCs/enemies arrive in slices 6-7. Screen shake + damage flash are ported as
## Godot-native FX (Tier-2), not transliterated Phaser tweens.

const PLAYER_SCENE := preload("res://scenes/Player.tscn")
const COIN_SCENE := preload("res://scenes/Coin.tscn")
const HAZARD_SCENE := preload("res://scenes/Hazard.tscn")
const DOOR_SCENE := preload("res://scenes/Door.tscn")
const NPC_SCENE := preload("res://scenes/Npc.tscn")
const ENEMY_SCENE := preload("res://scenes/Enemy.tscn")
const MATH_CHALLENGE_SCENE := preload("res://scenes/MathChallenge.tscn")
const MATH_TUTORIAL_SCENE := preload("res://scenes/MathTutorial.tscn")
const HUD_SCENE := preload("res://scenes/Hud.tscn")
const TOUCH_SCENE := preload("res://scenes/TouchControls.tscn")
const PAUSE_SCENE := preload("res://scenes/Pause.tscn")

const MAX_LIVES := 3
## How far below a level the soil is painted. The tallest supported viewport is
## 720 world units (4:3) against a 640-tall level, so 240 is three times the
## worst case - cheap insurance against a taller device than anyone has now.
const UNDERFILL_DEPTH := 240.0

@export var level_key := ""

var _parsed: Dictionary = {}
var _player: CharacterBody2D
var _world: Node2D
var _camera: Camera2D

var coin_count := 0
var coins_at_level_start := 0
## Consecutive correct answers within the level. Session state, so it lives here
## with coins and lives rather than in the HUD (which only draws it) or in the
## challenge overlay (which is rebuilt for every problem and would forget).
var streak := 0
## A wrong answer sets this; the next correct answer clears it. See §10.2 - the
## count itself survives a miss.
var streak_paused := false
var lives := MAX_LIVES
var transitioning := false
var respawning := false
var spawn_point := Vector2.ZERO
## The door's gate. Freeing the basic owls is what clears a level, so the magic
## door stays shut until enough of them are out of their chains - see
## LevelManager.owls_required_for_door for why "enough" is per level rather than
## "all of them".
##
## Counted here rather than read off the owl ring: the ring is a drawing of this
## number and a HUD component must not be the thing a door asks permission from.
var _owls_freed := 0
var _owls_required := 0
## Every big coin this child now HAS in this level: the ones already banked, plus
## the ones found in this run. Not the run alone.
##
## The distinction cost a screenshot to notice. Seeded empty, a returning child
## with one already banked saw an empty row of three -- while the banked one had
## come back as a ghost they cannot collect, so 3/3 was unreachable and the HUD
## was promising something the level could not give. The question a child is
## actually asking is "how close am I to finishing this level", and that includes
## what they already own.
##
## It is still not written to the save as coins are picked up: banking happens at
## the door, and dying reloads the level and throws the run's additions away along
## with the coins themselves. Seeding also makes banking a union, which is the
## same thing as taking the best of the two.
var _big_coins_found: Array[String] = []
var _big_coins_in_level := 0

# Tier-2 FX state
## How far ahead of the crow the camera's target currently sits, in px; signed.
var _camera_lead := 0.0
var _shake_time := 0.0
var _shake_strength := 0.0
var _flash: ColorRect
var _hurt_vignette: Panel
var _vignette_tween: Tween
## Sky, ranges and valley floor, as one node this scene owns. Freed and rebuilt
## on every level load, so a door or a death replaces the picture behind the
## level instead of stacking another one on top of it.
var _backdrop: LevelBackdrop
## Kept so the on-screen controls can be taken away while something else owns
## the screen. TouchScreenButton reads input in _input, which runs before the
## GUI layer, so an overlay's scrim does NOT stop a thumb from reaching the pads
## underneath it - a child could jump and fire mid-question.
var _touch: CanvasLayer
## Kept so the purse can be rebased on it directly (see _on_save_replaced).
var _hud: CanvasLayer

func _ready() -> void:
	coin_count = int(SaveManager.get_data().get("coins", 0))
	coins_at_level_start = coin_count
	_setup_fx_layer()
	EventBus.owl_saved.connect(_on_owl_saved)
	# Per attempt, not per problem: a miss has to dim the flame the moment it
	# happens, and a retry that lands has to relight it.
	EventBus.math_answer_submitted.connect(_on_answer_submitted)
	_hud = HUD_SCENE.instantiate()
	add_child(_hud)
	EventBus.save_adopted.connect(_on_save_replaced)
	_touch = TOUCH_SCENE.instantiate()
	add_child(_touch)
	var key := level_key
	if key == "":
		key = LevelManager.get_current_level_key()
	if key == "":
		key = "level_01"
	_load_level(key)

## Dress the level in its own world theme before anything reads a colour.
##
## Called from _load_level, before the sky is painted, so every themed component
## builds from the right palette rather than being re-tinted after. It used to be
## called from _ready instead, which meant only the FIRST level of a session ever
## got its own palette -- see the note on _load_level.
func _apply_level_theme(key: String) -> void:
	var entry = LevelManager.get_level(key)
	if entry == null:
		return
	var theme_id := String(entry.get("theme", ""))
	if theme_id == "":
		return
	if not ThemeManager.has_theme(theme_id):
		push_warning("[Game] level '%s' wants unknown theme '%s'; keeping current." % [key, theme_id])
		return
	if ThemeManager.get_theme_id() != theme_id:
		ThemeManager.set_theme(theme_id)
	# THE BED IS A PROPERTY OF THE PLACE, so it is named in the theme beside that
	# world's palette rather than per level. Levels 1 and 6 are both Emberwood and
	# share a track already; without this they would still have sounded like two
	# different forests, because the track is the only thing they shared.
	AudioManager.play_bed(String(ThemeManager.get_theme().get("ambience", "")))


## Build a level, from either direction into it.
##
## THIS is where the game learns which level it is in, and it has to be: the
## function is reached twice -- once from _ready, and once per door from
## _swap_level -- and for a long time only the caller in _ready ever told
## LevelManager. Everything keyed by level therefore read the level BEFORE this
## one for the whole rest of the session, and each symptom looked like its own
## unrelated bug:
##
##   - the three big coins asked SaveManager whether level_01's `c1` was banked
##     while standing in level_02. Coin ids are `c1`/`c2`/`c3` in every level, so
##     a child who had found all three in world 1 walked into world 2 and found
##     three walk-through ghosts. From world 2 onward there were no big coins
##     left to find, in any level, ever;
##   - dying reloaded level_01 rather than the level being played;
##   - the run banked at the next door was written into level_01's record, and
##     the level actually finished was never marked complete;
##   - and the palette stayed on world 1's, because the theme was applied from
##     the same place.
##
## Set after the level is known to be loadable, so a bad key leaves the game
## where it was instead of stranding it somewhere that does not exist.
func _load_level(key: String) -> void:
	var entry = LevelManager.get_level(key)
	if entry == null:
		push_error("[Game] unknown level: %s" % key)
		return
	# Via LevelManager, so the wide_gap_pass A/B applies here too.
	var map_path := "res://%s" % LevelManager.map_file(key)
	if not FileAccess.file_exists(map_path):
		push_error("[Game] missing map file: %s" % map_path)
		return
	LevelManager.set_current_level(key)
	_apply_level_theme(key)
	var f := FileAccess.open(map_path, FileAccess.READ)
	var level: Dictionary = JSON.parse_string(f.get_as_text())
	f.close()

	_rebuild_backdrop()

	_world = Node2D.new()
	_world.name = "World"
	# NOT interpolated as a whole, on purpose. The bodies in it that walk on the
	# physics tick ask for it themselves (player.gd, enemy.gd, and the camera
	# rides on the crow); everything else a level holds either stands still or
	# is animated per rendered frame, and is drawn as set. A container that
	# opted in would opt in whatever is added to it next.
	add_child(_world)
	_parsed = LevelLoader.build(_world, level)
	_paint_underfill()

	lives = MAX_LIVES
	streak = 0
	streak_paused = false
	EventBus.streak_changed.emit(streak, streak_paused)
	transitioning = false
	respawning = false
	_in_beat = false
	_has_safe_ground = false
	_ground_time = 0.0
	_reset_assist_for(key)
	# Resolved BEFORE anything spawns: the door asks this every frame, and a door
	# that spawned into a not-yet-known requirement would count as unlocked for
	# the frame it took to find out.
	_owls_freed = 0
	_owls_required = LevelManager.owls_required_for_door(key)
	_big_coins_found.clear()
	for banked in SaveManager.get_level_record(key).get("bigCoins", []):
		_big_coins_found.append(String(banked))
	_big_coins_in_level = _count_big_coins()
	EventBus.big_coins_changed.emit(_big_coins_found.size(), _big_coins_in_level)
	# Persist where the player is (GameScene.ts does this on create) so the
	# main menu's Continue resumes the right level.
	SaveManager.set_current_level(key)
	_world.add_child(WorldAmbience.new())  # the world's air; leaves with _world
	_spawn_entities()
	# A level can be rebuilt under an overlay (a last-life reload that a board
	# opened during): the new crow and the new patrols are held like the old.
	_refresh_holds()
	_setup_camera()
	# Everything in the level was just PLACED, not moved there. Without this the
	# first tick of a level draws each interpolated body on its way in from the
	# origin.
	_world.reset_physics_interpolation()
	# ONE TRACK PER WORLD, from the theme, with the level able to override it.
	#
	# The registry used to name a track per level, and the mapping was already
	# strictly per theme -- all three Emberwood levels named level_01_music -- so
	# the names described the wrong thing and levels 6-8 were right only because
	# the author repeated himself. _apply_level_theme has run by here (line above),
	# so the theme is the one this level is actually dressed in.
	var music := String(entry.get("music", ""))
	if music == "":
		music = String(ThemeManager.get_theme().get("music", ""))
	if music != "":
		AudioManager.play_music(music)
	EventBus.coins_changed.emit(coin_count)
	EventBus.lives_changed.emit(lives)
	# Deferred by a frame: the HUD is a sibling added in _ready, so on the very
	# first level it is still building its nodes when we get here and would miss
	# a same-frame emit. The ring would then sit on its placeholder count.
	_emit_owl_count.call_deferred()

## How many owls this level asks the player to free. The owl ring draws one
## segment per owl, so this is what turns the ring from decoration into a
## progress bar - and it has to come from the level, not a constant, because
## level_03 has three owls and level_99 has one.
func _emit_owl_count() -> void:
	var registry: Dictionary = DataManager.get_dict("NPC_REGISTRY")
	var by_id := {}
	for entry in registry.get("npcs", []):
		by_id[String(entry.get("id", ""))] = entry
	var owls := 0
	for s in _parsed.get("spawns", []):
		if String(s.get("type", "")) != "npc":
			continue
		var id := String(s.get("props", {}).get("npc_id", ""))
		var definition: Dictionary = by_id.get(id, {})
		# Only challengers count. A signpost NPC is not a goal.
		if String(definition.get("behavior", "")) == "math_challenger":
			owls += 1
	EventBus.level_owls.emit(owls)

## The picture behind the level, in the theme _apply_level_theme just set.
##
## Freed at once rather than queued: nothing calls into a backdrop, and a queued
## one would still be drawing under its replacement for the rest of this frame.
func _rebuild_backdrop() -> void:
	if is_instance_valid(_backdrop):
		_backdrop.free()
	_backdrop = LevelBackdrop.new()
	_backdrop.name = "Backdrop"
	add_child(_backdrop)

## Soil below the level, so a viewport taller than the level shows ground rather
## than sky under the ground.
##
## The viewport is `expand` now, which fills any screen but means its height in
## world units is 960/aspect: 540 on 16:9, 671 on an 11-inch iPad, 720 on a 4:3
## one. Levels are 640 tall. Camera limits cannot help - when the viewport is
## taller than the limit range there is nothing to clamp against - so on a tablet
## the camera showed the sky gradient continuing underneath the soil.
##
## Painted rather than built out of tiles: a real fix in the level data would be
## 80 rows of ground across six levels for a strip no player can ever reach,
## since everything below the ground is already a death plane.
func _paint_underfill() -> void:
	var level_w := int(_parsed.get("width", 0)) * int(_parsed.get("tile_w", 32))
	var level_h := int(_parsed.get("height", 0)) * int(_parsed.get("tile_h", 32))
	if level_w <= 0 or level_h <= 0:
		return
	var fill := ColorRect.new()
	fill.name = "Underfill"
	# `ink_world`, not `ground_shadow`: the shadow role is a mid-tone that each
	# world tints to taste, and in Sugarstorm it is hot pink - which painted a
	# bright stripe across the bottom of the screen instead of reading as depth.
	# ink_world is the near-black every theme defines for exactly this.
	fill.color = ThemeManager.get_color_value("ink_world")
	# Wide and deep enough to cover the widest viewport at the level's edges and
	# the tallest one below its floor, with room to spare - it costs one quad.
	fill.position = Vector2(-level_w, level_h)
	fill.size = Vector2(level_w * 3, UNDERFILL_DEPTH)
	fill.z_index = -50
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_world.add_child(fill)

## Data-driven spawning: player_spawn is special (player + camera); every other
## object type is looked up in spawn_registry.json -> scene, which self-configures
## from the Tiled object via setup_from_spawn(spawn). New object type = new scene
## + one registry entry, no code here.
func _spawn_entities() -> void:
	var registry := DataManager.get_dict("SPAWN_REGISTRY")
	for s in _parsed.get("spawns", []):
		var type := String(s["type"])
		if type == "player_spawn":
			spawn_point = Vector2(s["x"] + s["width"] * 0.5, s["y"] + s["height"])
			_player = PLAYER_SCENE.instantiate()
			_player.global_position = spawn_point
			_world.add_child(_player)
			continue
		var entry: Dictionary = registry.get(type, {})
		var scene_path := String(entry.get("scene", ""))
		if scene_path == "" or not ResourceLoader.exists(scene_path):
			continue
		var node: Node = load(scene_path).instantiate()
		# setup_from_spawn runs BEFORE _ready (so @export/id props are set in time).
		if node.has_method("setup_from_spawn"):
			node.setup_from_spawn(s)
		_world.add_child(node)

func _setup_camera() -> void:
	if _player == null:
		return
	_camera = Camera2D.new()
	_camera.name = "Camera"
	_camera_lead = 0.0
	var tuning := DataManager.get_dict("CAMERA_TUNING")
	_camera.position_smoothing_enabled = true
	_camera.position_smoothing_speed = maxf(1.0, float(tuning.get("followLerp", 0.1)) * 50.0)
	var dz: Dictionary = tuning.get("deadzone", {"width": 200, "height": 100})
	_camera.drag_horizontal_enabled = true
	_camera.drag_vertical_enabled = true
	_camera.drag_left_margin = clampf((float(dz.get("width", 200)) * 0.5) / 480.0, 0.0, 0.9)
	_camera.drag_right_margin = _camera.drag_left_margin
	_camera.drag_top_margin = clampf((float(dz.get("height", 100)) * 0.5) / 270.0, 0.0, 0.9)
	_camera.drag_bottom_margin = _camera.drag_top_margin
	_camera.limit_left = 0
	_camera.limit_top = 0
	_camera.limit_right = int(_parsed["width"]) * int(_parsed["tile_w"])
	_camera.limit_bottom = int(_parsed["height"]) * int(_parsed["tile_h"])
	# ON THE PHYSICS TICK, like the crow it follows.
	#
	# The crow moves in _physics_process. A camera that smooths per rendered
	# frame chases a target that only moves 60 times a second, so on a 90, 120
	# or 144 Hz screen (and on any 60 Hz frame that got zero or two ticks) the
	# world glided while the crow stepped: about 1.3 px of back-and-forth on the
	# crow every frame, which is the shimmer. Ticking the camera with the crow
	# keeps the two in step, and physics interpolation (project.godot) then
	# draws both between ticks. An engine mode, not a tuning number.
	_camera.process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS
	_player.add_child(_camera)
	_camera.make_current()

func _physics_process(delta: float) -> void:
	_track_safe_ground(delta)
	_check_pit_death()
	_update_camera_lead(delta)
	_update_shake(delta)

## Look-ahead: open the view a little in the direction the crow is walking.
##
## The lead moves the camera's TARGET -- its position under the crow -- and not
## its `offset`. An offset is added after the level limits and the dead zone, so
## a lead written there shows the void past the edge of the level at its first
## and last screen and jumps the picture by whatever it is on the frame it
## changes. A target is just somewhere else to follow: limits clamp it, the dead
## zone absorbs it (a crow that stops does not get a pan it did not ask for --
## the target slides back inside the zone and the camera stays where it is), and
## the camera's own smoothing draws it. `offset` stays the shake's alone.
##
## Eased on the physics tick, which is the camera's tick, and written against
## time so the curve is the same at any tick rate; physics interpolation then
## draws it between ticks like everything else that walks. Nothing while the
## crow is held: its velocity is stale then, and a camera drifting under a
## board is exactly what _settle_camera_for_overlay is there to stop.
func _update_camera_lead(delta: float) -> void:
	if not is_instance_valid(_camera) or _player == null or not _player.is_physics_processing():
		return
	var tuning := DataManager.get_dict("CAMERA_TUNING")
	var dz: Dictionary = tuning.get("deadzone", {})
	# Never further than the dead zone is wide: past that the lead would stand
	# the crow further from the middle of the screen than the zone itself does.
	var reach := minf(float(tuning.get("leadAhead", 0.0)), float(dz.get("width", 0.0)))
	var target := 0.0
	var vx: float = _player.velocity.x
	if not UiFx.reduced_motion() and absf(vx) >= float(Config.ui("player/walk_speed_threshold", 10.0)):
		target = signf(vx) * reach
	if UiFx.reduced_motion():
		_camera_lead = 0.0
	else:
		var per_tick := clampf(float(tuning.get("leadLerp", 0.05)), 0.0, 1.0)
		var weight := 1.0 - pow(1.0 - per_tick, delta * float(tuning.get("lerpReferenceHz", 60.0)))
		_camera_lead = lerpf(_camera_lead, target, weight)
	_camera.position.x = _camera_lead

## However the level is left. See EventBus.level_exited.
func _exit_tree() -> void:
	EventBus.level_exited.emit()
	# The duck belongs to this level's overlays and beats. Leaving in the middle
	# of one must not hand the next screen a track that is still turned down.
	AudioManager.duck_music(false)

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause") and not is_math_challenge_active():
		_toggle_pause()

var _pause_overlay: CanvasLayer

## Stop the world moving the instant a maths board opens.
##
## An overlay used to be a camera move: a 150px lift tweened over 0.28s, on top
## of a camera that was still settling. The two together are what a player
## reported as "it goes to the left then centers again" -- and the sideways half
## was never the lift at all. The camera runs with position smoothing at
## followLerp*50 (camera_tuning.json: 5.0, so ~0.4s of travel) and horizontal
## drag margins, so at the moment the challenge freezes the crow the camera is
## mid-drag and keeps gliding to its target with nothing on screen moving to
## explain why. A board that arrives on top of a drifting world reads as a scene
## transition, and a maths question is not a place you go.
##
## reset_smoothing() lands the camera on its own target in one frame, under the
## overlay's scrim, and then it is still. No lift: the board no longer needs the
## crow pushed out from under it now that it centres on the whole viewport
## (math_challenge/board_screen_share), and a pan the child did not ask for was
## paying for a glimpse of a sprite they cannot control while the board is up.
func _settle_camera_for_overlay() -> void:
	if not is_instance_valid(_camera):
		return
	_camera.offset = Vector2.ZERO
	_camera.reset_smoothing()
	_camera.reset_physics_interpolation()

## Hide the on-screen controls while an overlay owns the screen. Visibility is
## the whole fix: a hidden TouchScreenButton does not take input.
func _set_touch_visible(shown: bool) -> void:
	if is_instance_valid(_touch):
		_touch.visible = shown and _touch_supported()

## The same condition TouchControls uses to decide whether it belongs on this
## device at all - so showing it back does not summon a d-pad onto a desktop.
func _touch_supported() -> bool:
	return TouchControls.supported()

func _toggle_pause() -> void:
	if is_instance_valid(_pause_overlay):
		return
	_pause_overlay = PAUSE_SCENE.instantiate()
	# Same reason as the maths board: the pads sit under the pause card and would
	# still take a thumb through it.
	_set_touch_visible(false)
	_pause_overlay.tree_exited.connect(func():
		_set_touch_visible(true)
		AudioManager.play_event("pause_close")
		# Not simply "off": a beat or a lesson can still be up under the card.
		# But only while the level is still here to end them: the card's Quit
		# swaps the scene with the card on it, so the card leaves the tree
		# AFTER _exit_tree has handed the track back, and a beat that will now
		# never finish must not turn the menu's music down behind it.
		AudioManager.duck_music(is_inside_tree() and (_overlay_up() or _in_beat)))
	add_child(_pause_overlay)
	AudioManager.play_event("pause_open")
	AudioManager.duck_music(true)
	get_tree().paused = true

## The save was replaced under this level -- in practice a cloud save adopted
## mid-run, when a sync is answered "another device is ahead".
##
## coin_count is this scene's own running copy of the purse, and every pickup
## writes it into the save. Left alone, the next coin put the purse from BEFORE
## the adoption back over the adopted one. So the run is rebased: it now starts
## from the adopted purse, and keeps what was picked up since the level began.
func _on_save_replaced() -> void:
	var picked_this_run := maxi(0, coin_count - coins_at_level_start)
	coins_at_level_start = int(SaveManager.get_data().get("coins", 0))
	coin_count = coins_at_level_start + picked_this_run
	# Told directly and first: the jump in the number is not a pickup, and must
	# not be celebrated as one that crossed a milestone.
	if _hud != null:
		_hud.rebase_coins(coin_count)
	EventBus.coins_changed.emit(coin_count)

func award_enemy_coins(amount: int) -> void:
	coin_count += amount
	EventBus.coins_changed.emit(coin_count)

# ─── Owl saved (the emotional payoff for doing the math) ──
## Streak accounting, per brand/BRAND_SYSTEM.md §10.2.
##
## **A wrong answer pauses the streak; it never resets it.** The count survives a
## miss and the flame dims to 40% until the next correct answer relights it. Only
## leaving the level clears it.
##
## This was implemented backwards at first - wrong answers zeroed the count, on
## the reasoning that a streak which cannot be lost is not a reward. That is a
## fine rule for an adult game and the wrong one here: it puts a punishment on
## the single most confidence-sensitive moment a child has, which is the one
## thing this product cannot afford. The doc had already made that call, in those
## words, and children replaying a level to protect a streak are children doing
## more maths - which is the entire mechanic.
func _on_answer_submitted(payload: Dictionary) -> void:
	if bool(payload.get("isCorrect", false)):
		streak += 1
		streak_paused = false
		EventBus.streak_changed.emit(streak, streak_paused)
		if streak >= int(Config.fx("streak/flame", 3)):
			_streak_toast()
		return

	if streak_paused:
		return  # already dimmed; a second miss changes nothing
	streak_paused = true
	EventBus.streak_changed.emit(streak, streak_paused)

## The top centre of the HUD is kept empty precisely so this reads as an event
## rather than as another readout. It appears, it says one thing, it leaves.
##
## It says the COUNT, not a multiplier. The string was "x{0} COINS!" ("x{0}
## MYNTIR!" in Icelandic) and nothing in the game multiplies coins: an owl coin is
## `coin_count += 1` and an enemy drop is `+= amount`, neither of which reads
## `streak`. A six-year-old was being shown "x3 COINS!" and handed one coin, in a
## product whose whole thesis is that the reward has to be real. Renamed from
## fx.streak_multiplier so the key cannot re-acquire the claim by accident, and
## test_i18n.gd asserts neither locale's toast names the currency.
func _streak_toast() -> void:
	var layer := get_node_or_null("FX")
	if layer == null:
		return
	var hot := streak >= int(Config.fx("streak/hot", 5))
	var vw := float(ProjectSettings.get_setting("display/window/size/viewport_width"))
	var key := "fx.streak_on_fire" if hot else "fx.streak_count"
	DopamineFX.number_fly_up(layer, Vector2(vw * 0.5, 96.0), TextManager.t(key, [streak]))
	# THE STREAK IS AUDIBLE, and it climbs with itself: pitch_step walks `streak`
	# up the sound's pentatonic ladder in audio_manifest.json, so answer four in a
	# row and the toast rises four times. It used to borrow `milestone`, which is
	# also the level-up sound -- so "you got three right" and "you levelled up"
	# were the same event to the ear, and the one a child hears far more often was
	# the one wearing the other's clothes.
	AudioManager.play_event("streak", {"pitch_step": streak - 1})

func _on_owl_saved() -> void:
	_owls_freed += 1
	AudioManager.play_event("owl_saved")
	var layer := get_node_or_null("FX")
	if layer == null:
		return
	var vw := float(ProjectSettings.get_setting("display/window/size/viewport_width"))
	DopamineFX.burst(layer, Vector2(vw * 0.5, 200.0), ThemeManager.get_color_value("coin"), int(Config.fx("burst/owl_saved", 30)))
	var banner := Label.new()
	banner.text = TextManager.t("game.owl_saved")
	banner.add_theme_font_size_override("font_size", 44)
	banner.add_theme_color_override("font_color", ThemeManager.get_color_value("accent"))
	banner.add_theme_color_override("font_shadow_color", Color.BLACK)
	banner.add_theme_constant_override("shadow_offset_x", 3)
	banner.add_theme_constant_override("shadow_offset_y", 3)
	banner.anchor_right = 1.0
	banner.anchor_bottom = 1.0
	banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	layer.add_child(banner)
	UiFx.elastic_entrance.call_deferred(banner)
	var tw := banner.create_tween()
	tw.tween_interval(0.9)
	tw.tween_property(banner, "modulate:a", 0.0, 0.4)
	tw.tween_callback(banner.queue_free)

# ─── Coins ────────────────────────────────────────────────
func collect_coin(coin: Node) -> void:
	if transitioning:
		return
	if _world and coin is Node2D:
		DopamineFX.burst(_world, coin.position, ThemeManager.get_color_value("coin"), int(Config.fx("burst/coin", 20)))
	coin.queue_free()
	coin_count += 1
	AudioManager.play_event("coin")
	EventBus.coins_changed.emit(coin_count)

## One of the level's big coins. The moment, not the arithmetic.
##
## The third one gets a bigger sound than the first two, because 3/3 in a level is
## the achievement and the first two are progress toward it. Nothing is written to
## the save here -- see transition_to_level, which is where a run becomes a record.
func collect_big_coin(coin: Node) -> void:
	if transitioning:
		return
	var id := String(coin.get("coin_id"))
	if id == "" or _big_coins_found.has(id):
		return
	_big_coins_found.append(id)
	if _world and coin is Node2D:
		DopamineFX.burst(_world, (coin as Node2D).position,
			ThemeManager.get_color_value("coin"), int(Config.fx("burst/big_coin", 46)))
	coin.queue_free()
	# Two statements, not a ternary. Partly because check_hardcoding.py reads
	# play_event call sites to prove every registered event has a caller and a
	# key hidden inside an expression is invisible to it -- and partly because
	# these are two different announcements, and one line made them look like one
	# sound with a parameter.
	if _big_coins_found.size() >= _big_coins_in_level and _big_coins_in_level > 0:
		AudioManager.play_event("big_coin_all")
	else:
		AudioManager.play_event("big_coin")
	EventBus.big_coins_changed.emit(_big_coins_found.size(), _big_coins_in_level)

## How many big coins this level holds. The denominator for its share of the
## completion percentage, and for the HUD row -- read off the level rather than
## assumed to be three, because a level that holds two must not display "2/3".
func _count_big_coins() -> int:
	var n := 0
	for spawn in _parsed.get("spawns", []):
		if String(spawn.get("type", "")) == "big_coin":
			n += 1
	return n

# ─── Damage / death / respawn ─────────────────────────────
func hurt_player() -> void:
	if respawning or transitioning or _overlay_up():
		return
	# The silent assist: a last heart that is owed a save takes the hit and
	# stays. Everything else about the hit is the same -- the sound, the pulse,
	# the stumble -- and nothing says a heart was spared; the HUD is not told
	# because the number it shows has not changed.
	if lives == 1 and _last_heart_saves_left > 0:
		_last_heart_saves_left -= 1
	else:
		lives -= 1
		EventBus.lives_changed.emit(lives)
	EventBus.player_hurt.emit()
	AudioManager.play_event("hurt")
	# Gate B9: a child who asked for no motion gets no shake. The vignette is
	# already the "border pulse" the brand asks a flash to become, so it stays.
	if not UiFx.reduced_motion():
		_camera_shake(Config.fx("shake/duration", 0.15), Config.fx("shake/strength", 6.0))
	_pulse_hurt_vignette()
	if lives <= 0:
		player_die()
	else:
		_stumble()

## The stumble: a life lost with lives still in hand.
##
## THIS is the path a child actually hits, and it used to have nothing -- the
## crow was teleported back to the spawn point mid-stride, no beat, no
## acknowledgement, which is what a playtester reported as "not instant respawn".
## Only running out of lives got a beat, which is the rarer event.
##
## Physics off for the duration so the crow does not keep falling behind the
## overlay, and the respawn happens when the beat ENDS rather than immediately,
## so the child sees where they were before they are moved.
func _stumble() -> void:
	respawning = true
	_in_beat = true
	_refresh_holds()
	var beat := DeathBeat.make(DeathBeat.Kind.STUMBLE)
	beat.finished.connect(func() -> void:
		_in_beat = false
		_refresh_holds()
		respawn_player())
	add_child(beat)

func player_die() -> void:
	_deaths_in_level += 1
	respawning = true
	transitioning = true
	_in_beat = true
	AudioManager.play_event("player_die")
	EventBus.player_died.emit()
	# Coins collected this level are lost (back to level-start count).
	coin_count = coins_at_level_start
	EventBus.coins_changed.emit(coin_count)
	# And so is everything this level had ever banked. See
	# SaveManager.forget_level_run for what survives and why: the world stays
	# unlocked and the maths is never taken away, but the place itself has to be
	# earned again. Before the reload, so _load_level rebuilds the level against
	# the cleared record and the big coins come back solid rather than as the
	# ghosts of coins the child no longer has.
	SaveManager.forget_level_run(LevelManager.get_current_level_key())
	_refresh_holds()
	# Full level reload, mirroring Phaser's scene.restart(): coins and enemies
	# respawn, lives refill (handled by _load_level). Driven off the beat
	# finishing rather than a parallel timer, so the two can never disagree about
	# how long a death lasts.
	var beat := DeathBeat.make(DeathBeat.Kind.LAST_LIFE)
	beat.finished.connect(_swap_level.bind(LevelManager.get_current_level_key()))
	add_child(beat)

# --- Where a lost heart puts the crow back -------------------------
## The flag's other answer. "spawn" needs no constant: it is whatever this is not.
const RETURN_TO_SAFE_GROUND := "last_safe_ground"

## The last place the crow stood, and whether there is one yet this level.
var _last_safe_ground := Vector2.ZERO
var _has_safe_ground := false
## How long the crow has been on the floor without a break, in seconds.
var _ground_time := 0.0

## Remember where the crow last STOOD.
##
## Stood, not touched: the spot only counts once the crow has been on the floor
## for respawn/safe_ground_min_ms, so a platform clipped mid-jump is never where
## it comes back to. Nothing is recorded while the crow is held, mid-beat or
## blinking -- the blink is the moment it has just been put somewhere, and where
## it was put is not evidence that it is a good place to stand.
##
## Recorded always, used only when death/stumble_returns_to asks for it, so
## flipping the flag mid-level has somewhere to send the crow straight away.
func _track_safe_ground(delta: float) -> void:
	if _player == null or respawning or transitioning or not _player.is_physics_processing():
		_ground_time = 0.0
		return
	if not _crow_is_standing():
		_ground_time = 0.0
		return
	_ground_time += delta
	if _ground_time * 1000.0 >= float(Config.fx("respawn/safe_ground_min_ms", 250.0)):
		_last_safe_ground = _player.global_position
		_has_safe_ground = true

## On the floor, here, now.
##
## is_on_floor() alone is last tick's answer: it is what the crow's own move
## found, and this runs before that move. Anything that puts the crow somewhere
## else between ticks leaves the flag saying "floor" about a place that may be
## mid-air or under the map, and that place would be recorded. So the floor is
## also asked for where the crow actually is.
func _crow_is_standing() -> bool:
	if not _player.is_on_floor():
		return false
	var reach := _player.floor_snap_length + _player.safe_margin
	return _player.test_move(_player.global_transform, Vector2.DOWN * reach)

## Where a stumble returns the crow: the level's spawn, unless the open decision
## death/stumble_returns_to says the last safe ground and there is some.
func _return_point() -> Vector2:
	if _has_safe_ground and String(Config.flag("death/stumble_returns_to", "")) == RETURN_TO_SAFE_GROUND:
		return _last_safe_ground
	return spawn_point

func respawn_player() -> void:
	respawning = true
	_reset_player_to_spawn()
	_blink_invuln()

func _reset_player_to_spawn() -> void:
	if _player == null:
		return
	_player.velocity = Vector2.ZERO
	_player.get_motion_state()["vx"] = 0.0
	_player.get_motion_state()["vy"] = 0.0
	_player.global_position = _return_point()
	# Put back standing still, so not led anywhere: whatever lead the crow had
	# where it fell belongs to that place.
	_camera_lead = 0.0
	if is_instance_valid(_camera):
		_camera.position.x = 0.0
	# A teleport, so it must not be drawn as movement: with physics interpolation
	# on, the frames up to the next tick would otherwise show the crow streaking
	# across the level from where it fell to where it stands.
	_player.reset_physics_interpolation()

# --- The silent assist ---------------------------------------------
# A child who keeps losing every heart in one level meets exactly the same level
# every time, and the cost of the last heart is the heaviest thing in the game.
# The maths side already answers repeated failure by easing off without saying
# so (a silent demotion); this is the same rule for the platforming. It does not
# touch what the last heart costs -- it makes that cost a little harder to reach
# for a child who has already paid it more than once.
#
# OFF unless combat_tuning assist/last_heart_extra_hits is above 0.

## How many times every heart has been lost on `_deaths_level_key` in a row.
var _deaths_in_level := 0
var _deaths_level_key := ""
## Hits the last heart will still survive on this load of the level.
var _last_heart_saves_left := 0

func _assist_num(key: String, default: int) -> int:
	return int(Config.get_value("COMBAT_TUNING", "assist/%s" % key, default))

## Whether this level has been lost often enough to be eased.
func _assist_eased() -> bool:
	return _assist_num("last_heart_extra_hits", 0) > 0 \
		and _deaths_in_level >= _assist_num("deaths_before_ease", 2)

## Called on every level load. A different level starts the count again; the
## same one, reloaded after a loss, keeps it and is owed its saves afresh.
func _reset_assist_for(key: String) -> void:
	if key != _deaths_level_key:
		_deaths_level_key = key
		_deaths_in_level = 0
	_last_heart_saves_left = _assist_num("last_heart_extra_hits", 0) if _assist_eased() else 0

## How many blinks of safety follow a stumble.
func _invuln_blinks() -> int:
	if _assist_eased():
		return _assist_num("eased_invuln_blinks", 10)
	return int(Config.fx("invuln_blinks", 5))

func _blink_invuln() -> void:
	if _player == null:
		respawning = false
		return
	var sprite: Node = _player.get_node_or_null("Sprite")
	var tw := create_tween()
	for i in _invuln_blinks():
		if sprite:
			tw.tween_property(sprite, "modulate:a", 0.3, 0.1)
			tw.tween_property(sprite, "modulate:a", 1.0, 0.1)
	tw.tween_callback(func():
		if sprite:
			sprite.modulate.a = 1.0
		respawning = false)

func _check_pit_death() -> void:
	if respawning or transitioning or _overlay_up() or _player == null or _parsed.is_empty():
		return
	var map_height := int(_parsed["height"]) * int(_parsed["tile_h"])
	if _player.global_position.y > map_height + int(Config.fx("pit_margin", 64)):
		hurt_player()

# ─── Doors / transitions ──────────────────────────────────
# --- The door's gate ---------------------------------------------
# The door owns proximity and contact; this owns whether it may open at all.

## How many owls the door is still waiting on. 0 means it will open.
func owls_still_needed() -> int:
	return maxi(0, _owls_required - _owls_freed)

func door_is_locked() -> bool:
	return owls_still_needed() > 0

## The player walked into a shut door.
##
## Two things happen together and neither works alone: a card appears saying how
## many owls are left, and the HUD's owl ring pulses. The card is the answer to
## "what now"; the ring pulse is the answer to "where do I watch this", which is
## what stops the card from being the only place a child can find the number.
##
## `door_locked` is a soft double knock, not the hurt sound - brand/SOUND_DESIGN.md
## is explicit that arriving early is not damage.
func refuse_door() -> void:
	if transitioning:
		return
	AudioManager.play_event("door_locked")
	EventBus.door_refused.emit(owls_still_needed())
	LockedDoorCard.present(get_node_or_null("FX") as CanvasLayer, _owls_freed, _owls_required)

func transition_to_level(target_level: String) -> void:
	if transitioning:
		return
	transitioning = true
	if _player:
		_player.velocity = Vector2.ZERO
	_refresh_holds()
	# The run becomes a record HERE, at the door, and nowhere else. A big coin
	# found on a run that ended in death does not count: death reloads the level
	# and the coin comes back, which is what makes a run a run. Banking is
	# best-of, so a worse second visit takes nothing away.
	# The fourth argument is the tick on the journey screen: every big coin in
	# this level, found on THIS visit. It cannot be derived from the record, which
	# unions across every visit a child has ever made.
	var perfect: bool = _big_coins_in_level > 0 and _big_coins_found.size() >= _big_coins_in_level
	SaveManager.bank_run(LevelManager.get_current_level_key(), _big_coins_found, _owls_freed, perfect)
	LevelManager.transition_to(target_level)
	if target_level == "__complete__":
		AudioManager.stop_music()
		# The bed goes with it. The completion screen is not a place in the world,
		# and leaving a forest breathing behind a fanfare is the one moment where
		# ambience reads as a bug rather than as atmosphere.
		AudioManager.stop_bed()
		call_deferred("_show_completion_screen")
		return
	# Arriving somewhere new is its own moment. `door` marks getting CLOSE to the
	# door and opens it; this is the step through, and the two are deliberately
	# different sounds - the first is an invitation, the second is a departure.
	AudioManager.play_event("level_enter")
	# Swap to the next level (deferred so we're outside the Area2D callback).
	call_deferred("_swap_level", target_level)

## The run is over. The screen itself is ui/completion_screen.gd; this stays as
## the one name the door path and tools/capture both reach it by.
func _show_completion_screen() -> void:
	CompletionScreen.present(self, coin_count)

func _swap_level(target_level: String) -> void:
	if _world:
		# Vacate the "World" name now: the freed node lingers until end of frame
		# and would force the replacement to be auto-renamed (@World@2).
		_world.name = "WorldOld"
		_world.queue_free()
	_player = null
	await get_tree().process_frame
	_load_level(target_level)

# ─── Tier-2 FX ────────────────────────────────────────────
func _setup_fx_layer() -> void:
	var layer := CanvasLayer.new()
	layer.name = "FX"
	add_child(layer)
	_flash = ColorRect.new()
	_flash.color = Color.TRANSPARENT
	_flash.anchor_right = 1.0
	_flash.anchor_bottom = 1.0
	_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(_flash)
	_hurt_vignette = _make_hurt_vignette()
	layer.add_child(_hurt_vignette)

## The hurt pulse: red at the screen's edges, fading to nothing a few tiles in.
## A border-only stylebox, so the middle of the screen -- where the crow and the
## thing that hit it are -- is not drawn over at all (BRAND 8.2: "an edge
## vignette, not a full wash"). border_blend runs the border from its colour at
## the outer edge to the transparent centre colour at the inner one.
func _make_hurt_vignette() -> Panel:
	var edge := ThemeManager.get_color_value("danger_flash")
	var width := int(Config.fx("hurt_vignette/width_px", 48))
	var box := StyleBoxFlat.new()
	box.draw_center = false
	box.bg_color = Color(edge, 0.0)
	box.border_color = edge
	box.border_blend = true
	box.set_border_width_all(width)
	var panel := Panel.new()
	panel.name = "HurtVignette"
	panel.add_theme_stylebox_override("panel", box)
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.modulate.a = 0.0
	panel.visible = false
	return panel

func _pulse_hurt_vignette() -> void:
	if _hurt_vignette == null:
		return
	if _vignette_tween and _vignette_tween.is_valid():
		_vignette_tween.kill()
	_hurt_vignette.visible = true
	_hurt_vignette.modulate.a = Config.fx("hurt_vignette/alpha", 0.25)
	_vignette_tween = create_tween()
	_vignette_tween.tween_property(_hurt_vignette, "modulate:a", 0.0,
		Config.fx("hurt_vignette/duration", 0.2))
	_vignette_tween.tween_callback(_hurt_vignette.hide)

## Public screen flash (used for damage, muzzle flash, etc).
func flash_screen(color: Color, duration: float) -> void:
	_screen_flash(color, duration)

func _screen_flash(color: Color, duration: float) -> void:
	if _flash == null:
		return
	_flash.color = color
	var tw := create_tween()
	tw.tween_property(_flash, "color:a", 0.0, duration)

func _camera_shake(duration: float, strength: float) -> void:
	_shake_time = duration
	_shake_strength = strength

func _update_shake(delta: float) -> void:
	if _camera == null:
		return
	if _shake_time > 0.0:
		_shake_time -= delta
		var amp := _shake_strength * (_shake_time / maxf(0.001, Config.fx("shake/duration", 0.15)))
		_camera.offset = Vector2(randf_range(-amp, amp), randf_range(-amp, amp))
	elif _camera.offset != Vector2.ZERO:
		_camera.offset = Vector2.ZERO

func get_player() -> CharacterBody2D:
	return _player

# ─── Who is holding the world ─────────────────────────────
## Groups whose members can hurt the crow. Owls ("npc") are deliberately not
## here: they drive the encounter the board belongs to.
const HOSTILE_GROUPS: Array[StringName] = [&"enemy", &"hazard"]

## True from a hit until its DeathBeat hands back. NOT the same as `respawning`,
## which also covers the blink afterwards -- and the crow moves through the blink.
var _in_beat := false

## A question or a lesson is on screen.
func _overlay_up() -> bool:
	return is_math_challenge_active() or is_math_tutorial_active()

## The one place that decides who may move. Every reason to hold the crow or the
## level is state that already exists (an overlay up, a beat playing, a door
## taken); this reads all of it and writes the answer, and everything that
## changes one of those reasons calls it. Before, each of eight sites wrote the
## crow's physics flag directly and the last writer won -- so closing a lesson
## woke the crow under a board, a stumble woke it under either, and nothing held
## the patrols at all: a roach walked into a crow that could not step aside and
## took a heart during a question that is promised to be untimed.
##
## Hostiles wait for an overlay and for a DeathBeat (which promises the child
## that "the world freezes"), and are free through the blink that follows it.
## They are held by process mode rather than set_physics_process: that stops
## their timers, tweens, animation and positional loop with them and takes their
## hitboxes out of the physics space, so a held roach is still, silent and
## harmless.
func _refresh_holds() -> void:
	if _player:
		_player.set_physics_process(not (_overlay_up() or _in_beat or transitioning))
		# The crow's own hitstop: held on the frame it was hit on for as long as
		# the beat has the world. Its physics is already off, so nothing the
		# child presses is being taken that this could swallow.
		_player.hold_pose(_in_beat)
	# The music sits back under whatever is holding the world -- a board, a
	# lesson, and now a beat, which used to play over the level's track at full.
	AudioManager.duck_music(_music_held())
	# A hit arrives inside a physics callback (a hitbox's body_entered), and the
	# engine refuses to take bodies out of the physics space from in there. So
	# from a physics tick the hostiles are held at the END of that tick; it reads
	# the state again when it runs, so a hold that was already released by then
	# is never applied late.
	if Engine.is_in_physics_frame():
		_hold_hostiles.call_deferred()
	else:
		_hold_hostiles()

## Whether anything on screen wants the level's track out of the way.
func _music_held() -> bool:
	return _overlay_up() or _in_beat or is_instance_valid(_pause_overlay)

func _hold_hostiles() -> void:
	if not is_inside_tree():
		return
	var held := _overlay_up() or _in_beat
	var mode := Node.PROCESS_MODE_DISABLED if held else Node.PROCESS_MODE_INHERIT
	for group in HOSTILE_GROUPS:
		for node in get_tree().get_nodes_in_group(group):
			if is_ancestor_of(node):
				node.process_mode = mode

# ─── Math challenge overlay ───────────────────────────────
var _math_challenge: CanvasLayer

func is_math_challenge_active() -> bool:
	return is_instance_valid(_math_challenge)

func get_math_challenge() -> CanvasLayer:
	return _math_challenge

func launch_math_challenge(problem: Dictionary, opts: Dictionary) -> void:
	if is_math_challenge_active():
		return
	_math_challenge = MATH_CHALLENGE_SCENE.instantiate()
	add_child(_math_challenge)
	_math_challenge.closed.connect(_on_challenge_closed)
	AudioManager.play_event("board_open")
	AudioManager.duck_music(true)
	_set_touch_visible(false)
	_settle_camera_for_overlay()
	_refresh_holds()
	_math_challenge.present(problem, opts)

## The lesson that precedes a challenge, hosted the same way and on the same
## terms: gameplay paused, camera settled, touch controls away. `on_closed` gets
## {"tutorialId", "skipped"} and is where the caller launches the question the
## lesson was for.
##
## Guarded on the challenge slot rather than a slot of its own: a tutorial and a
## question are the same interruption as far as the level is concerned, and
## letting both open at once would put two boards on one screen.
var _math_tutorial: CanvasLayer

func is_math_tutorial_active() -> bool:
	return is_instance_valid(_math_tutorial)

func get_math_tutorial() -> CanvasLayer:
	return _math_tutorial

## Open a lesson. Returns whether one actually opened.
##
## The return value is not decoration. A caller that opens a lesson is usually
## HOLDING something on the lesson's behalf -- the owl mid-encounter, the
## question it was taught for -- and a refusal it cannot see is a hold that is
## never released. That is exactly how an owl came to sit on its perch forever
## after being saved: the win launched its earned lesson while the challenge
## board was still on screen, the refusal below fired silently, and the caller
## believed a lesson was up and never flew the owl away.
##
## `over_challenge` is the help button's door in. Normally a lesson refuses to
## open while a question is on screen, because every automatic lesson either
## precedes a question or follows one and two boards at once would be a bug. The
## "?" on the board is the one case where the child asked for both: the tutorial
## is CanvasLayer 11 against the challenge's 10, so it lands on top and the
## question is exactly where they left it when they close it.
func launch_math_tutorial(tutorial: Dictionary, on_closed: Callable,
		depth: String = TutorialManager.DEPTH_FULL, over_challenge: bool = false) -> bool:
	if is_math_tutorial_active():
		return false
	if is_math_challenge_active() and not over_challenge:
		return false
	_math_tutorial = MATH_TUTORIAL_SCENE.instantiate()
	add_child(_math_tutorial)
	AudioManager.play_event("lesson_open")
	AudioManager.duck_music(true)
	_math_tutorial.closed.connect(func(payload: Dictionary):
		_math_tutorial = null
		# Hand the screen back to whatever was under the lesson. When the help
		# button opened it OVER a question, that is the question -- and giving the
		# crow its controls back there would put live touch pads under the board,
		# where a thumb reaching for an answer jumps instead.
		if not is_math_challenge_active():
			_set_touch_visible(true)
			AudioManager.duck_music(false)
		# The caller's turn FIRST: this is where an owl opens the question the
		# lesson was for, and the world must not get a frame of freedom between
		# the two. Whatever is on screen once it returns decides the hold.
		if on_closed.is_valid():
			on_closed.call(payload)
		_refresh_holds()
	)
	_set_touch_visible(false)
	_settle_camera_for_overlay()
	_refresh_holds()
	_math_tutorial.present(tutorial, depth)
	return true

func _on_challenge_closed() -> void:
	_math_challenge = null
	# Only if the board was the last thing up, for the same reason as the duck
	# below: live pads under a lesson that is still open take a thumb through it.
	if not is_math_tutorial_active():
		_set_touch_visible(true)
	# Only if the board was the last thing up: the help button can leave a lesson
	# open over a closing question, and lifting the duck under it would swell the
	# level's track back in under a card that is still being read.
	if not is_math_tutorial_active():
		AudioManager.duck_music(false)
	_refresh_holds()
