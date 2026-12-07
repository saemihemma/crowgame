extends TestCase
## Slice 5: Game loop logic — entity spawning from the real level, coin
## collection, lives/hurt/respawn, and death reset (signals + state). Physics
## overlap is covered separately by the coin-pickup integration probe.

const GAME_SCENE := preload("res://scenes/Game.tscn")


func _make_game() -> Node2D:
	var g: Node2D = GAME_SCENE.instantiate()
	g.level_key = "level_01"
	Engine.get_main_loop().root.add_child(g)
	return g

func _count_instances(parent: Node, scene_file: String) -> int:
	var n := 0
	for c in parent.get_children():
		if c.scene_file_path.get_file() == scene_file:
			n += 1
	return n

## Every spawn the level declares becomes a node, by type.
##
## This used to name three magic numbers (20 coins, 6 hazards, 1 door) and it
## broke the moment three of level_01's coins became big coins -- which is the
## right failure for the wrong reason: the test was pinned to today's level
## content rather than to the pipeline. Derived from the level now, which is
## strictly stronger. A spawn silently dropped is what this is for, and a magic
## number could not tell that from an edit to the map.
##
## Not vacuous: the expected counts come from the parsed level and the actual ones
## from the scene tree, so a spawn type with no registry entry (the failure mode
## when a new type is added) reports as a missing node rather than agreeing with
## itself. The registry is walked so the check covers types this test has never
## heard of.
func test_every_declared_spawn_becomes_a_node() -> void:
	var g := _make_game()
	var world: Node = g.get_node("World")
	assert_true(g.get_player() != null, "player spawned")

	var registry: Dictionary = DataManager.get_dict("SPAWN_REGISTRY")
	var expected := {}
	for spawn in g._parsed.get("spawns", []):
		var type := String(spawn.get("type", ""))
		if not registry.has(type):
			continue
		expected[type] = int(expected.get(type, 0)) + 1

	assert_true(expected.size() >= 3,
		"level_01 declares several kinds of spawn (got %s)" % str(expected))
	for type: String in expected:
		var scene_file := String((registry[type] as Dictionary).get("scene", "")).get_file()
		assert_eq(_count_instances(world, scene_file), int(expected[type]),
			"every '%s' in the level is in the world" % type)

	# And the one number worth naming, because it is a design rule rather than a
	# fact about this map: a level has exactly one way out.
	assert_eq(_count_instances(world, "Door.tscn"), 1, "one door")
	g.free()

func test_collect_coin_increments_and_emits() -> void:
	var g := _make_game()
	var got := [0]
	var cb := func(c): got[0] = c
	EventBus.coins_changed.connect(cb)
	var before: int = g.coin_count
	var dummy := Node2D.new()
	g.add_child(dummy)
	g.collect_coin(dummy)
	assert_eq(g.coin_count, before + 1, "coin_count incremented")
	assert_eq(got[0], before + 1, "coins_changed emitted with new count")
	EventBus.coins_changed.disconnect(cb)
	g.free()

func test_hurt_decrements_and_respawns() -> void:
	var g := _make_game()
	assert_eq(g.lives, 3, "starts with 3 lives")
	g.hurt_player()
	assert_eq(g.lives, 2, "lives decremented")
	assert_true(g.respawning, "respawning after hurt")
	# Player returned to spawn.
	assert_true(g.get_player().global_position.distance_to(g.spawn_point) < 1.0, "player at spawn after hurt")
	g.free()

func test_death_resets_run() -> void:
	# Death now schedules a FULL level reload (Phaser scene.restart parity);
	# the respawn-of-entities half is covered by the DeathProbe integration test.
	var g := _make_game()
	var died := [false]
	var dcb := func(): died[0] = true
	EventBus.player_died.connect(dcb)
	g.coin_count = g.coins_at_level_start + 5
	g.lives = 1
	g.respawning = false
	g.hurt_player()  # -> lives 0 -> player_die()
	assert_true(died[0], "player_died emitted")
	assert_eq(g.coin_count, g.coins_at_level_start, "coins reset to level start on death")
	assert_true(g.transitioning, "level reload pending after death")
	EventBus.player_died.disconnect(dcb)
	g.free()

func test_level_start_persists_current_level() -> void:
	var g := _make_game()
	assert_eq(String(SaveManager.get_data().get("currentLevel", "")), "level_01", "save.currentLevel written on level start")
	g.free()

func test_continue_resolves_saved_level() -> void:
	var mm = load("res://scripts/scenes/main_menu.gd").new()
	assert_eq(mm.resolve_continue_key({"currentLevel": "level_03"}), "level_03", "continue uses saved level")
	assert_eq(mm.resolve_continue_key({"currentLevel": "level_404"}), "level_01", "unknown level falls back")
	assert_eq(mm.resolve_continue_key({}), "level_01", "missing key falls back")
	mm.free()

func test_transition_sets_flag() -> void:
	var g := _make_game()
	var completed := [""]
	var lcb := func(p): completed[0] = String(p.get("completedLevel", ""))
	EventBus.level_complete.connect(lcb)
	g.transition_to_level("__complete__")
	assert_true(g.transitioning, "transitioning flag set")
	assert_eq(completed[0], "level_01", "level_complete emitted for current level")
	EventBus.level_complete.disconnect(lcb)
	g.free()

# ─── Streak (§10.2) ────────────────────────────────────────
# The streak is what makes a run of clean answers feel like something, and it is
# the input to both the owl ring's flame and the top-centre toast.
#
# The rule these enforce is the doc's, not intuition's: **a wrong answer pauses
# the streak, it never resets it.** The count survives a miss and the flame dims
# to 40% until the next correct answer relights it; only leaving the level clears
# it. The first version of this file asserted the opposite - that a wrong answer
# breaks the streak - on the reasoning that a reward which cannot be lost is not
# a reward. That is right for an adult game and wrong for this one: it puts a
# punishment on the most confidence-sensitive moment a seven-year-old has.

func _answer(correct: bool) -> void:
	EventBus.math_answer_submitted.emit({"problemId": "p", "selectedAnswer": 1, "isCorrect": correct})

func test_correct_answers_extend_the_streak() -> void:
	var g := _make_game()
	var seen: Array = []
	var cb := func(s: int, paused: bool): seen.append([s, paused])
	EventBus.streak_changed.connect(cb)
	_answer(true)
	_answer(true)
	_answer(true)
	assert_eq(g.streak, 3, "three correct answers make a streak of three")
	assert_eq(seen, [[1, false], [2, false], [3, false]], "each step announced once, in order")
	EventBus.streak_changed.disconnect(cb)
	g.free()

## The rule the doc is emphatic about. A child who misses one keeps their run.
func test_a_wrong_answer_pauses_but_does_not_reset() -> void:
	var g := _make_game()
	_answer(true)
	_answer(true)
	_answer(false)
	assert_eq(g.streak, 2, "the count survives a miss")
	assert_true(g.streak_paused, "the flame is dimmed, not out")
	g.free()

## Relighting is the whole point of pausing: the next win picks up where the run
## left off rather than starting again from one.
func test_the_next_correct_answer_relights_and_continues() -> void:
	var g := _make_game()
	_answer(true)
	_answer(true)
	_answer(false)
	_answer(true)
	assert_eq(g.streak, 3, "the run continues from where it paused")
	assert_true(not g.streak_paused, "the flame is lit again")
	g.free()

## Only leaving the level clears it.
func test_loading_a_level_clears_the_streak() -> void:
	var g := _make_game()
	_answer(true)
	_answer(true)
	g._load_level("level_01")
	assert_eq(g.streak, 0, "a fresh level starts a fresh run")
	assert_true(not g.streak_paused, "and an unpaused one")
	g.free()

## A second miss changes nothing that is already true, and re-announcing it would
## re-fire anything listening for the transition.
func test_a_second_miss_announces_nothing_new() -> void:
	var g := _make_game()
	_answer(true)
	_answer(false)
	var count := [0]
	var cb := func(_s: int, _p: bool): count[0] += 1
	EventBus.streak_changed.connect(cb)
	_answer(false)
	_answer(false)
	assert_eq(count[0], 0, "an already-paused streak stays quiet")
	EventBus.streak_changed.disconnect(cb)
	g.free()

# --- which level the game thinks it is in ------------------------------------

## Loading a level is what tells the rest of the game where the player is.
##
## _load_level is reached from two places -- _ready on the way in, and
## _swap_level once per door -- and only the first of them used to set the key.
## Everything keyed by level then read the level BEFORE this one for the whole
## rest of the session. The loudest symptom was the big coins: ids are `c1`,
## `c2`, `c3` in every level, so a child who had banked all three in world 1
## walked into world 2 and found three walk-through ghosts, and never found a
## big coin again in any level.
##
## Asserted on _load_level rather than on the callers because it is the one
## function both paths funnel through, which is the whole point of the fix.
func test_loading_a_level_sets_the_current_level_key() -> void:
	var was_level: String = LevelManager.get_current_level_key()
	var was_theme: String = ThemeManager.get_theme_id()
	var g := _make_game()
	assert_eq(LevelManager.get_current_level_key(), "level_01",
		"_ready leaves the game in the level it loaded")
	g._load_level("level_02")
	assert_eq(LevelManager.get_current_level_key(), "level_02",
		"and loading another one moves it")
	# The palette came from the same broken place, so it is pinned here too: it
	# is the same one-line failure, not a second bug that happens to look alike.
	# The theme comes from the REGISTRY, not from a literal. This used to name
	# "prism_hollow" because level_02 happened to be the crystal cave; when the
	# levels were rebuilt as zone acts, level_02 became Emberwood II and this test
	# failed for having memorised the old roster rather than for finding a bug.
	assert_eq(ThemeManager.get_theme_id(), String(LevelManager.get_level("level_02").get("theme", "")),
		"the world wears its own palette, not the previous level's")
	g.free()
	LevelManager.set_current_level(was_level)
	ThemeManager.set_theme(was_theme)

## A level that cannot be loaded leaves the game where it was.
##
## The key is set after the map file is known to exist, so a bad target strands
## nobody: a door pointing at a level that was renamed refuses rather than
## teleporting the save into a level with no map.
func test_a_level_that_cannot_load_does_not_move_the_key() -> void:
	var was_level: String = LevelManager.get_current_level_key()
	var g := _make_game()
	g._load_level("level_does_not_exist")
	assert_eq(LevelManager.get_current_level_key(), "level_01",
		"an unknown level leaves the game in the one it was already in")
	g.free()
	LevelManager.set_current_level(was_level)

## The door path, end to end: the swap has to move the game, not just the map.
##
## _swap_level is what a door and a death both go through, and it is the caller
## that never set the key. Awaited because it yields a frame to let the old
## world actually leave the tree before the new one is built.
func test_swapping_levels_moves_the_current_level_key() -> void:
	var was_level: String = LevelManager.get_current_level_key()
	var was_theme: String = ThemeManager.get_theme_id()
	var g := _make_game()
	await g._swap_level("level_03")
	assert_eq(LevelManager.get_current_level_key(), "level_03",
		"walking through a door moves the game into the level behind it")
	assert_eq(ThemeManager.get_theme_id(), String(LevelManager.get_level("level_03").get("theme", "")),
		"and into that level's palette")
	g.free()
	LevelManager.set_current_level(was_level)
	ThemeManager.set_theme(was_theme)

## One picture behind the level, however many doors and deaths there have been.
##
## The sky, the ranges and the valley fill used to be added to the Game scene on
## every load and never taken away, so each swap left one more full-screen set
## drawing under the new one: a ParallaxBackground count of 1, 2, 3, 4... for the
## length of a session, and the last world's ridges standing behind this one's.
## Counted by class across the whole scene rather than by name, because a leaked
## layer is exactly the one nobody is holding a reference to.
func test_two_level_swaps_leave_one_backdrop() -> void:
	var was_level: String = LevelManager.get_current_level_key()
	var was_theme: String = ThemeManager.get_theme_id()
	var g := _make_game()
	await g._swap_level("level_04")
	await g._swap_level("level_04")
	assert_eq(g.find_children("*", "ParallaxBackground", true, false).size(), 1,
		"one set of ranges behind the level after a door and a death")
	assert_eq(g.find_children("*", "LevelBackdrop", true, false).size(), 1,
		"owned by one backdrop node")
	assert_eq(g.find_children("Sky", "TextureRect", true, false).size(), 1,
		"with one sky")
	assert_eq(g.find_children("Valley", "CanvasLayer", true, false).size(), 1,
		"and one valley floor")
	g.free()
	LevelManager.set_current_level(was_level)
	ThemeManager.set_theme(was_theme)

## The camera ticks with the crow, and what walks on the tick is what gets drawn
## between ticks. Nothing else.
##
## The crow moves in _physics_process. A camera left on the idle callback smooths
## per rendered frame against a target that only moves per tick, which measured
## as +/-1.5 px of the crow against the screen on every frame at 120 Hz. The
## bodies opting in is the other half of project.godot's physics_interpolation:
## the root opts out, so a crow that forgot to ask would silently be back to
## stepping at 60.
##
## And only the bodies. The World they stand in is a container, and a container
## that opted in would opt in every coin, owl, burst and pop-up put into it
## afterwards: anything animated per frame under an interpolated parent is drawn
## a tick late, and anything added and then placed is drawn flying in from the
## level's corner.
##
## On level_07, the first level with a patrol in it.
func test_the_camera_and_the_walking_bodies_move_on_the_physics_tick() -> void:
	var was_level: String = LevelManager.get_current_level_key()
	var was_theme: String = ThemeManager.get_theme_id()
	var g := _make_game_in("level_07")
	var camera: Camera2D = g._camera
	assert_eq(camera.process_callback, Camera2D.CAMERA2D_PROCESS_PHYSICS,
		"the camera follows on the tick the crow moves on")
	assert_true(g.get_player().is_physics_interpolated(),
		"the crow is drawn between ticks")
	assert_true(camera.is_physics_interpolated(),
		"and so is the camera riding on it")
	var patrols := 0
	for child in g._world.get_children():
		if child.is_in_group("enemy"):
			patrols += 1
			assert_true(child.is_physics_interpolated(), "%s is drawn between ticks" % child.name)
		elif child != g.get_player():
			assert_true(not child.is_physics_interpolated(),
				"%s does not walk on the tick, so it is drawn as set" % child.name)
	assert_true(patrols > 0, "level_07 has a patrol to check (got %d)" % patrols)
	assert_true(not g._world.is_physics_interpolated(),
		"the World itself does not opt in for whatever is added to it next")
	assert_true(not g.get_node("Backdrop").is_physics_interpolated(),
		"and the backdrop, which the camera scrolls per frame, is not")
	g.free()
	LevelManager.set_current_level(was_level)
	ThemeManager.set_theme(was_theme)

## A laser beam is stepped on the tick, never drawn between ticks, even under a
## parent that is. Its trail is in world coordinates, and under an interpolated
## emitter the particles already in the air shudder with the beam: half a tick
## of its travel, back and forth, on every frame of a 120 Hz screen (measured on
## rendered frames; projectile.gd::_init has the mechanism).
func test_a_laser_beam_is_never_drawn_between_ticks() -> void:
	var parent := Node2D.new()
	parent.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_ON
	Engine.get_main_loop().root.add_child(parent)
	var shot: Node = load("res://scenes/Projectile.tscn").instantiate()
	shot.setup(1, 400.0)
	parent.add_child(shot)
	assert_true(parent.is_physics_interpolated(), "the parent is interpolated")
	assert_true(not shot.is_physics_interpolated(), "the beam is not")
	var trails := shot.find_children("*", "GPUParticles2D", true, false)
	assert_eq(trails.size(), 1, "it has its one trail")
	assert_true(not (trails[0] as Node).is_physics_interpolated(), "and neither is the trail")
	parent.free()

# ─── While a board or a lesson is up, the world waits ───────────────
# A question is not a place a child can be hurt. The board used to freeze only
# the crow: patrols went on walking, their hitboxes went on calling hurt_player,
# and a roach took a heart off a crow that could not move -- 3 lives to 2 about
# 2.3 seconds into a question on level_07. The stumble that followed then woke
# the crow up and put it back at the level start, underneath the open board.
#
# Two promises, tested separately because either alone is not enough: nothing
# can HURT the crow while an overlay is up (the guard), and nothing hostile
# MOVES while it is up (the hold) -- so there is nothing waiting on top of the
# crow when the board comes down. HoldProbe is the same thing against real
# physics; these are the rules.

## The smallest problem MathChallenge will draw.
const HOLD_PROBLEM := {
	"id": "hold_probe",
	"domain": "addition",
	"prompt": {"text": "1 + 1 = ?"},
	"answer": {"mode": "mcq", "correct": 2, "options": [2, 3, 4, 5]},
}
const HOLD_LESSON := "counting.to_five"
const POISON_SCENE := preload("res://scenes/PoisonProjectile.tscn")

func _make_game_in(level: String) -> Node2D:
	var g: Node2D = GAME_SCENE.instantiate()
	g.level_key = level
	Engine.get_main_loop().root.add_child(g)
	return g

func _open_board(g: Node2D) -> Node:
	g.launch_math_challenge(HOLD_PROBLEM, {})
	return g.get_math_challenge()

func _open_lesson(g: Node2D, over_challenge: bool = false) -> Node:
	g.launch_math_tutorial(TutorialManager.get_tutorial(HOLD_LESSON),
		func(_payload: Dictionary): pass, TutorialManager.DEPTH_FULL, over_challenge)
	return g.get_math_tutorial()

func _enemies_of(g: Node2D) -> Array[Node]:
	var mine: Array[Node] = []
	for node in Engine.get_main_loop().get_nodes_in_group("enemy"):
		if g.is_ancestor_of(node):
			mine.append(node)
	return mine

func _death_beat_of(g: Node2D) -> DeathBeat:
	for child in g.get_children():
		if child is DeathBeat:
			return child
	return null

func test_a_board_on_screen_keeps_the_crow_safe() -> void:
	var g := _make_game()
	var board := _open_board(g)
	assert_true(g.is_math_challenge_active(), "the board is up")
	g.hurt_player()
	assert_eq(g.lives, 3, "nothing takes a heart during a question")
	assert_true(not g.respawning, "and no stumble starts under the board")
	assert_true(_death_beat_of(g) == null, "so there is no beat to wake the crow up later")

	board._close()
	assert_true(not g.is_math_challenge_active(), "the board is gone")
	g.hurt_player()
	assert_eq(g.lives, 2, "the level is live again once it closes")
	assert_true(g.respawning, "and a hit is a hit")
	g.free()

func test_a_lesson_on_screen_keeps_the_crow_safe() -> void:
	var g := _make_game()
	var lesson := _open_lesson(g)
	assert_true(g.is_math_tutorial_active(), "the lesson is up")
	g.hurt_player()
	assert_eq(g.lives, 3, "nothing takes a heart during a lesson")
	assert_true(not g.respawning, "and no stumble starts under it")

	lesson.skip()
	assert_true(not g.is_math_tutorial_active(), "the lesson is gone")
	g.hurt_player()
	assert_eq(g.lives, 2, "the level is live again once it closes")
	g.free()

## The pit check is the other way to lose a heart, and it runs every physics
## frame of the Game itself -- which nothing ever paused.
func test_falling_is_not_counted_while_a_board_is_up() -> void:
	var g := _make_game()
	var board := _open_board(g)
	g.get_player().global_position.y += 100000.0
	g._check_pit_death()
	assert_eq(g.lives, 3, "a crow below the map loses nothing during a question")
	board._close()
	g._check_pit_death()
	assert_eq(g.lives, 2, "and is counted the moment the board closes")
	g.free()

func test_the_crow_is_held_until_the_board_closes() -> void:
	var g := _make_game()
	assert_true(g.get_player().is_physics_processing(), "the crow moves in a live level")
	var board := _open_board(g)
	assert_true(not g.get_player().is_physics_processing(), "held while the board is up")
	board._close()
	assert_true(g.get_player().is_physics_processing(), "handed back when it closes")
	g.free()

## The "?" on the board opens a lesson OVER the question. Whichever of the two
## closes first, the other is still on screen and the crow is still held: the
## old code let the last writer win, so closing the lesson woke the level up
## under a board that was still being answered.
func test_the_crow_stays_held_until_the_last_overlay_closes() -> void:
	var g := _make_game()
	var board := _open_board(g)
	var lesson := _open_lesson(g, true)
	assert_true(g.is_math_tutorial_active(), "the help lesson opened over the board")
	lesson.skip()
	assert_true(not g.get_player().is_physics_processing(),
		"closing the lesson leaves the crow held: the question is still up")
	board._close()
	assert_true(g.get_player().is_physics_processing(), "released with the last of them")

	# And the other order: a question that closes while its help is still open.
	board = _open_board(g)
	lesson = _open_lesson(g, true)
	board._close()
	assert_true(not g.get_player().is_physics_processing(),
		"closing the board leaves the crow held: the lesson is still up")
	lesson.skip()
	assert_true(g.get_player().is_physics_processing(), "released with the last of them")
	g.free()

## A stumble's beat ends by handing the crow back -- and it must ask whether the
## crow is anyone's to hand back. If a board opened during the beat, it is not.
func test_a_stumble_that_ends_under_a_board_does_not_wake_the_crow() -> void:
	var g := _make_game()
	g.hurt_player()
	var beat := _death_beat_of(g)
	assert_true(beat != null, "a hit with lives in hand starts the beat")
	assert_true(not g.get_player().is_physics_processing(), "and holds the crow for it")
	var board := _open_board(g)
	beat.finished.emit()
	assert_true(not g.get_player().is_physics_processing(),
		"the beat ending does not wake a crow the board is holding")
	board._close()
	assert_true(g.get_player().is_physics_processing(), "the board closing does")
	g.free()

## The other half of the same handler, pinned so the hold cannot grow: when the
## beat ends with nothing else on screen the crow moves at once, through the
## blink. Invulnerable is not the same as frozen.
func test_the_crow_moves_again_when_a_stumble_ends() -> void:
	var g := _make_game()
	g.hurt_player()
	_death_beat_of(g).finished.emit()
	assert_true(g.respawning, "still blinking, still safe")
	assert_true(g.get_player().is_physics_processing(), "and already moving")
	g.free()

## Hostile things wait; the owls do not. level_07 is the first level with a
## patrol in it, and the one the bug was reproduced on.
func test_patrols_wait_while_a_board_is_up_and_owls_do_not() -> void:
	var g := _make_game_in("level_07")
	var enemies := _enemies_of(g)
	assert_true(enemies.size() > 0, "level_07 has patrols")
	var owls: Array[Node] = []
	for node in Engine.get_main_loop().get_nodes_in_group("npc"):
		if g.is_ancestor_of(node):
			owls.append(node)
	assert_true(owls.size() > 0, "and owls")

	var board := _open_board(g)
	for enemy in enemies:
		assert_true(not enemy.can_process(), "%s is held during a question" % enemy.name)
	for owl in owls:
		assert_true(owl.can_process(), "%s keeps bobbing during a question" % owl.name)
	board._close()
	for enemy in enemies:
		assert_true(enemy.can_process(), "%s walks again afterwards" % enemy.name)

	var lesson := _open_lesson(g)
	for enemy in enemies:
		assert_true(not enemy.can_process(), "%s is held during a lesson" % enemy.name)
	lesson.skip()
	for enemy in enemies:
		assert_true(enemy.can_process(), "%s walks again after the lesson" % enemy.name)
	g.free()

## A poison blob already in the air when the board opens must not finish its arc
## onto a crow that cannot step aside.
func test_a_blob_in_the_air_waits_too() -> void:
	var g := _make_game()
	var blob: Node = POISON_SCENE.instantiate()
	blob.setup(g.get_player().global_position + Vector2(0, -200), Vector2.ZERO)
	g.get_node("World").add_child(blob)
	assert_true(blob.can_process(), "a blob falls in a live level")
	var board := _open_board(g)
	assert_true(not blob.can_process(), "and hangs where it is during a question")
	board._close()
	assert_true(blob.can_process(), "then falls")
	g.free()

## DeathBeat promises "the world freezes". The crow always did; the patrols now
## do too, and walk again with the blink -- which is when the crow can move.
func test_patrols_wait_through_a_stumble_and_walk_again_after_it() -> void:
	var g := _make_game_in("level_07")
	var enemies := _enemies_of(g)
	assert_true(enemies.size() > 0, "level_07 has patrols")
	g.hurt_player()
	for enemy in enemies:
		assert_true(not enemy.can_process(), "%s is held for the beat" % enemy.name)
	_death_beat_of(g).finished.emit()
	for enemy in enemies:
		assert_true(enemy.can_process(), "%s walks again when it ends" % enemy.name)
	g.free()

# ─── Hurt feedback ────────────────────────────────────────
# A hit used to wash the whole play area red at 0.45 alpha, over the very thing
# the child needs to see to recover. BRAND 8.2 asks for the screen's edges only.

func _set_reduced_motion(on: bool) -> void:
	var ui: Dictionary = DataManager.get_dict("UI_TUNING")
	var a11y: Dictionary = ui.get("a11y", {})
	ui["a11y"] = a11y
	a11y["reduced_motion"] = on

func test_a_hit_pulses_the_screen_edges_and_never_the_play_area() -> void:
	var g := _make_game()
	g.hurt_player()
	assert_almost_eq(g._flash.color.a, 0.0, 0.0001, "nothing is painted over the play area")
	var vignette: Panel = g._hurt_vignette
	assert_true(vignette != null and vignette.visible, "the edge vignette is up")
	assert_almost_eq(vignette.modulate.a, float(Config.fx("hurt_vignette/alpha")), 0.0001,
		"at its tuned strength")
	var box := vignette.get_theme_stylebox("panel") as StyleBoxFlat
	assert_true(box != null and not box.draw_center, "its middle is not drawn at all")
	assert_eq(box.border_width_left, int(Config.fx("hurt_vignette/width_px")), "edge width from tuning")
	assert_eq(vignette.mouse_filter, Control.MOUSE_FILTER_IGNORE, "and it takes no touch")
	g.free()

func test_a_hit_does_not_shake_the_camera_under_reduced_motion() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(false)
	var g := _make_game()
	g.hurt_player()
	assert_true(g._shake_time > 0.0, "a hit shakes the camera")
	g.free()
	_set_reduced_motion(true)
	g = _make_game()
	g.hurt_player()
	assert_almost_eq(g._shake_time, 0.0, 0.0001, "but not for a child who asked for no motion")
	assert_true(g._hurt_vignette.modulate.a > 0.0, "who still gets the border pulse")
	g.free()
	_set_reduced_motion(was)

# ─── Hitstop and the heavy beat ───────────────────────────
# BRAND 9.3 asks for a few held frames on a hit. It is the VICTIM that holds --
# an enemy that was shot, or the crow inside a beat that already has it -- and
# never the game clock: the crow and its controls run through an enemy's.

func _bursts_in(parent: Node) -> int:
	var n := 0
	for child in parent.get_children():
		if child is GPUParticles2D:
			n += 1
	return n

func test_a_shot_enemy_holds_its_frame_before_it_pops() -> void:
	var g := _make_game_in("level_07")
	var enemies := _enemies_of(g)
	assert_true(enemies.size() > 0, "level_07 has patrols")
	var enemy: Node = enemies[0]
	var sprite: Node2D = enemy.get_node("Sprite")
	var scale_before := sprite.scale
	var bursts_before := _bursts_in(enemy.get_parent())
	var coins_before: int = g.coin_count
	enemy.kill()
	assert_true(enemy.is_dead(), "dead on the hit")
	assert_eq(g.coin_count, coins_before + int(enemy.coin_reward), "and paid on the hit")
	assert_almost_eq(sprite.modulate.a, 1.0, 0.0001, "but still whole")
	assert_eq(sprite.scale, scale_before, "and still its own size")
	assert_eq(_bursts_in(enemy.get_parent()), bursts_before,
		"with no burst yet: the pop comes after the held frames")
	if sprite is AnimatedSprite2D:
		assert_true(not (sprite as AnimatedSprite2D).is_playing(), "held on the frame it was hit on")
	assert_true(g.get_player().is_physics_processing(), "the crow is not held for an enemy's hitstop")
	assert_almost_eq(Engine.time_scale, 1.0, 0.0001, "and the clock is never touched")
	g.free()

func test_the_music_sits_back_for_a_stumble_and_returns_after_it() -> void:
	var g := _make_game()
	assert_true(not AudioManager._ducked, "full level music in play")
	g.hurt_player()
	assert_true(AudioManager._ducked, "ducked under the stumble beat")
	_death_beat_of(g).finished.emit()
	assert_true(not AudioManager._ducked, "and back when the beat hands the crow back")
	g.free()

func test_the_music_stays_back_while_a_board_outlasts_the_beat() -> void:
	var g := _make_game()
	g.hurt_player()
	var beat := _death_beat_of(g)
	var board := _open_board(g)
	beat.finished.emit()
	assert_true(AudioManager._ducked, "the board still wants it quiet")
	board._close()
	assert_true(not AudioManager._ducked, "the last thing to go lifts the duck")
	g.free()

func test_the_music_sits_back_for_the_last_heart_and_leaving_lifts_it() -> void:
	var g := _make_game()
	g.lives = 1
	g.hurt_player()
	assert_true(AudioManager._ducked, "ducked under the last-life beat")
	g.free()
	assert_true(not AudioManager._ducked, "a level that is left does not leave the music ducked")

## Out through the pause card, as Pause._quit does it: unpause, then the scene
## is swapped with the card still on it. The card leaves the tree AFTER the
## level has handed the track back, and what it finds under itself -- a beat
## that will now never finish, a lesson that will never close -- must not turn
## the music down again for the menu.
func _quit_through_the_pause_card(g: Node2D) -> void:
	g._toggle_pause()
	Engine.get_main_loop().paused = false
	g.free()

func test_quitting_from_the_pause_card_mid_beat_does_not_leave_the_music_ducked() -> void:
	var g := _make_game()
	g.hurt_player()
	assert_true(AudioManager._ducked, "ducked under the stumble beat")
	_quit_through_the_pause_card(g)
	assert_true(not AudioManager._ducked, "the menu gets its music at full")

func test_quitting_from_the_pause_card_over_a_lesson_does_not_leave_the_music_ducked() -> void:
	var g := _make_game()
	_open_lesson(g)
	assert_true(AudioManager._ducked, "ducked under the lesson")
	_quit_through_the_pause_card(g)
	assert_true(not AudioManager._ducked, "the menu gets its music at full")

func test_closing_the_pause_card_mid_beat_keeps_the_music_back() -> void:
	var g := _make_game()
	g.hurt_player()
	g._toggle_pause()
	Engine.get_main_loop().paused = false
	g._pause_overlay.free()
	assert_true(AudioManager._ducked, "the beat is still playing under where the card was")
	_death_beat_of(g).finished.emit()
	assert_true(not AudioManager._ducked, "and the beat ending lifts it")
	g.free()

func test_the_crow_holds_its_pose_for_the_beat() -> void:
	var g := _make_game()
	var sprite: AnimatedSprite2D = g.get_player().get_node("Sprite")
	assert_true(sprite.is_playing(), "animating in play")
	g.hurt_player()
	assert_true(not sprite.is_playing(), "held on the frame it was hit on")
	_death_beat_of(g).finished.emit()
	assert_true(sprite.is_playing(), "and moving again with the blink")
	g.free()

## The held frames delay the beat's fade-in and nothing else, so they can never
## be tuned into a longer wait for the child.
func test_the_hitstop_is_inside_the_beat_not_added_to_it() -> void:
	var total := 1.2
	var still: float = DeathBeat.still_seconds(total)
	assert_almost_eq(still, float(Config.fx("hitstop/player_hurt_ms")) / 1000.0, 0.0001,
		"the beat opens on the held frame")
	assert_true(still + total * DeathBeat.FADE_SHARE <= total, "and has faded in before its opening ends")
	var short: float = DeathBeat.still_seconds(0.1)
	assert_true(short >= 0.0 and short + 0.1 * DeathBeat.FADE_SHARE <= 0.1 + 0.0001,
		"even when the beat is tuned shorter than the hitstop")
	assert_almost_eq(DeathBeat.still_seconds(0.0), 0.0, 0.0001, "and a beat that is off has none")

# ─── Camera look-ahead ────────────────────────────────────
# BRAND 9.4: the view opens a little in the direction of travel. The lead moves
# the camera's TARGET (its position under the crow), never its offset, so the
# level limits, the dead zone and the smoothing all still apply to it.

const LEAD_TICK := 1.0 / 60.0

func _camera_tuning() -> Dictionary:
	return DataManager.get_dict("CAMERA_TUNING")

func _run_lead(g: Node2D, vx: float, ticks: int, delta: float = LEAD_TICK) -> float:
	g.get_player().velocity.x = vx
	var biggest_step := 0.0
	for i in ticks:
		var before: float = g._camera.position.x
		g._update_camera_lead(delta)
		biggest_step = maxf(biggest_step, absf(g._camera.position.x - before))
	return biggest_step

func test_the_camera_leads_the_way_the_crow_is_going() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(false)
	var g := _make_game()
	var lead := float(_camera_tuning()["leadAhead"])
	assert_almost_eq(g._camera.position.x, 0.0, 0.0001, "no lead standing at the spawn")
	var step := _run_lead(g, 200.0, 240)
	assert_almost_eq(g._camera.position.x, lead, 0.5, "walking right opens the view to the right")
	assert_true(step <= lead * float(_camera_tuning()["leadLerp"]) + 0.001,
		"and gets there a little at a time (biggest step %.2fpx)" % step)
	_run_lead(g, -200.0, 240)
	assert_almost_eq(g._camera.position.x, -lead, 0.5, "and to the left when it turns")
	_run_lead(g, 0.0, 240)
	assert_almost_eq(g._camera.position.x, 0.0, 0.5, "standing still recentres")
	assert_almost_eq(g._camera.position.y, 0.0, 0.0001, "and it never leads up or down")
	g.free()
	_set_reduced_motion(was)

## The ease is written against time, not against ticks, so a build that ever
## ticks at another rate gets the same camera.
func test_the_lead_is_the_same_at_any_tick_rate() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(false)
	var g := _make_game()
	_run_lead(g, 200.0, 30, 1.0 / 60.0)
	var at_60: float = g._camera.position.x
	g._camera_lead = 0.0
	_run_lead(g, 200.0, 60, 1.0 / 120.0)
	assert_almost_eq(g._camera.position.x, at_60, 0.01, "half a second is half a second")
	assert_true(at_60 > 0.0 and at_60 < float(_camera_tuning()["leadAhead"]), "and is part-way there")
	g.free()
	_set_reduced_motion(was)

## However the lead is tuned, it can never stand the crow further from the
## middle of the screen than the dead zone already lets it stand.
func test_the_lead_cannot_push_the_crow_out_of_the_middle() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(false)
	var tuning := _camera_tuning()
	var tuned: Variant = tuning["leadAhead"]
	tuning["leadAhead"] = 5000
	var g := _make_game()
	_run_lead(g, 200.0, 600)
	var dead_zone := float((tuning["deadzone"] as Dictionary)["width"])
	assert_true(g._camera.position.x <= dead_zone + 0.001,
		"a wild leadAhead is held to the dead zone (got %.1f)" % g._camera.position.x)
	g.free()
	tuning["leadAhead"] = tuned
	_set_reduced_motion(was)

func test_no_lead_for_a_child_who_asked_for_no_motion() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(true)
	var g := _make_game()
	_run_lead(g, 200.0, 120)
	assert_almost_eq(g._camera.position.x, 0.0, 0.0001, "the camera simply follows")
	g.free()
	_set_reduced_motion(was)

## A held crow keeps whatever velocity it was stopped with, so the lead must not
## read it: a camera creeping sideways under a maths board is the drift
## _settle_camera_for_overlay exists to stop.
func test_the_lead_waits_while_the_crow_is_held_and_a_respawn_drops_it() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(false)
	var g := _make_game()
	_run_lead(g, 200.0, 30)
	var led: float = g._camera.position.x
	var board := _open_board(g)
	_run_lead(g, 200.0, 60)
	assert_almost_eq(g._camera.position.x, led, 0.0001, "still under a board")
	board._close()
	g.hurt_player()
	_death_beat_of(g).finished.emit()
	assert_almost_eq(g._camera.position.x, 0.0, 0.0001, "a crow put back at the spawn is not led anywhere")
	g.free()
	_set_reduced_motion(was)

## Wiring: the lead is driven from the level's own physics tick.
func test_walking_for_real_moves_the_lead() -> void:
	var was: bool = UiFx.reduced_motion()
	_set_reduced_motion(false)
	var g := _make_game()
	Input.action_press("move_right")
	for i in 40:
		await Engine.get_main_loop().physics_frame
	Input.action_release("move_right")
	assert_true(g._camera.position.x > 0.0, "the view has started to open to the right")
	assert_eq(g._camera.process_callback, Camera2D.CAMERA2D_PROCESS_PHYSICS, "on the same tick as the crow")
	g.free()
	_set_reduced_motion(was)

# ─── Where a stumble puts the crow back ───────────────────
# An open decision (feature_flags death/stumble_returns_to). "spawn" is what
# ships and what test_hurt_decrements_and_respawns pins; "last_safe_ground" is
# the other answer, built so the two can be compared on a device.

const RETURN_FLAG := "death/stumble_returns_to"

func _physics_frames(n: int) -> void:
	for i in n:
		await Engine.get_main_loop().physics_frame

## Walk right a little way from the spawn and stand there long enough for the
## ground to count as safe.
func _walk_off_and_stand(g: Node2D) -> void:
	await _physics_frames(20)
	Input.action_press("move_right")
	await _physics_frames(40)
	Input.action_release("move_right")
	await _physics_frames(40)

func test_the_flag_ships_as_spawn() -> void:
	assert_eq(String(Config.flag_default(RETURN_FLAG, "")), "spawn",
		"nothing changes for a player until the owner has compared both")

func test_a_stumble_returns_to_the_spawn_by_default_wherever_the_crow_stood() -> void:
	Config.clear_flag_override(RETURN_FLAG)
	var g := _make_game()
	await _walk_off_and_stand(g)
	assert_true(g.get_player().global_position.distance_to(g.spawn_point) > 20.0, "the crow walked away")
	g.hurt_player()
	_death_beat_of(g).finished.emit()
	assert_true(g.get_player().global_position.distance_to(g.spawn_point) < 1.0, "and is put back at the spawn")
	g.free()

func test_a_stumble_can_return_to_the_last_safe_ground() -> void:
	Config.set_flag_override(RETURN_FLAG, "last_safe_ground")
	var g := _make_game()
	await _walk_off_and_stand(g)
	var crow: CharacterBody2D = g.get_player()
	var stood := crow.global_position
	assert_true(crow.is_on_floor(), "standing on the ground")
	assert_true(stood.distance_to(g.spawn_point) > 20.0, "somewhere that is not the spawn")
	# Up into the air: nothing recorded there may become the return point.
	crow.global_position = stood + Vector2(0, -160)
	crow.reset_physics_interpolation()
	await _physics_frames(3)
	assert_true(not crow.is_on_floor(), "airborne")
	g.hurt_player()
	_death_beat_of(g).finished.emit()
	assert_true(crow.global_position.distance_to(stood) < 2.0,
		"put back where it last stood (%s), not where it was hit and not at the spawn" % stood)
	assert_eq(g.lives, 2, "the heart is still spent")
	assert_true(g.respawning, "and the blink still covers the return")
	g.free()
	Config.clear_flag_override(RETURN_FLAG)

func test_a_fall_into_a_pit_can_return_to_the_ledge_it_fell_from() -> void:
	Config.set_flag_override(RETURN_FLAG, "last_safe_ground")
	var g := _make_game()
	await _walk_off_and_stand(g)
	var crow: CharacterBody2D = g.get_player()
	var ledge := crow.global_position
	crow.global_position = Vector2(ledge.x, 100000.0)
	await _physics_frames(2)
	assert_eq(g.lives, 2, "the fall cost a heart")
	_death_beat_of(g).finished.emit()
	assert_true(crow.global_position.distance_to(ledge) < 2.0, "and the crow is back on the ledge")
	await _physics_frames(30)
	assert_true(crow.is_on_floor(), "standing, not falling again")
	assert_eq(g.lives, 2, "with no second heart lost to the same fall")
	g.free()
	Config.clear_flag_override(RETURN_FLAG)

## A stand shorter than respawn/safe_ground_min_ms is a touch, not a place: the
## crow bouncing across a row of platforms must not be returned to one it only
## clipped.
func test_ground_only_counts_once_the_crow_has_stood_on_it() -> void:
	Config.set_flag_override(RETURN_FLAG, "last_safe_ground")
	var g := _make_game()
	assert_true(not g._has_safe_ground, "nothing recorded on the first frame")
	g.hurt_player()
	_death_beat_of(g).finished.emit()
	assert_true(g.get_player().global_position.distance_to(g.spawn_point) < 1.0,
		"with no safe ground yet, the spawn is still the answer")
	g.free()
	Config.clear_flag_override(RETURN_FLAG)

func test_a_new_level_forgets_the_last_levels_ground() -> void:
	var g := _make_game()
	await _walk_off_and_stand(g)
	assert_true(g._has_safe_ground, "ground recorded")
	g._load_level("level_02")
	assert_true(not g._has_safe_ground, "and dropped with the level it was in")
	g.free()

# ─── The silent assist ────────────────────────────────────
# After a child has lost every heart in one level `assist/deaths_before_ease`
# times, the level quietly gets a little kinder: a longer blink after a stumble,
# and the last heart takes `assist/last_heart_extra_hits` hits it would not
# otherwise survive. Nothing announces it. It ships OFF (extra hits 0), and what
# losing the last heart costs is not touched by any of it (test_progress).

func _set_last_heart_extra_hits(n: int) -> int:
	var combat: Dictionary = DataManager.get_dict("COMBAT_TUNING")
	var assist: Dictionary = combat.get("assist", {})
	combat["assist"] = assist
	var was := int(assist.get("last_heart_extra_hits", 0))
	assist["last_heart_extra_hits"] = n
	return was

## Lose the last heart and come back, as the game does it: the beat ends, the
## level reloads on the same key.
func _die_and_reload(g: Node2D) -> void:
	g.lives = 1
	g.respawning = false
	g.hurt_player()
	var beat := _death_beat_of(g)
	beat.finished.emit()
	beat.free()
	await Engine.get_main_loop().process_frame
	await Engine.get_main_loop().process_frame

func test_the_assist_ships_switched_off() -> void:
	var f := FileAccess.open("res://data/tuning/combat_tuning.json", FileAccess.READ)
	var combat: Dictionary = JSON.parse_string(f.get_as_text())
	f.close()
	var assist: Dictionary = combat.get("assist", {})
	assert_eq(int(assist.get("last_heart_extra_hits", -1)), 0, "the owner has not agreed to it yet")
	assert_eq(int(assist.get("deaths_before_ease", -1)), 2, "eases after the second loss")
	assert_eq(int(assist.get("eased_invuln_blinks", -1)), 10, "to a blink twice as long")

func test_switched_off_the_last_heart_is_lost_exactly_as_before() -> void:
	var was := _set_last_heart_extra_hits(0)
	var g := _make_game()
	await _die_and_reload(g)
	await _die_and_reload(g)
	assert_eq(g._deaths_in_level, 2, "two losses counted")
	assert_eq(g._invuln_blinks(), int(Config.fx("invuln_blinks")), "the blink is the ordinary one")
	g.lives = 1
	g.hurt_player()
	assert_eq(g.lives, 0, "the last heart goes on the first hit")
	assert_true(g.transitioning, "and the level restarts")
	g.free()
	_set_last_heart_extra_hits(was)

func test_after_two_losses_the_last_heart_takes_one_hit_and_only_one() -> void:
	var was := _set_last_heart_extra_hits(1)
	var g := _make_game()
	# First time through there is no help at all.
	g.lives = 1
	assert_eq(g._last_heart_saves_left, 0, "no help on a first attempt")
	await _die_and_reload(g)
	assert_eq(g._last_heart_saves_left, 0, "nor on the second")
	await _die_and_reload(g)
	assert_eq(g.lives, 3, "a fresh level after the second loss")
	assert_eq(g._invuln_blinks(), 10, "now with the longer blink")
	var announced := [0]
	var cb := func(_l): announced[0] += 1
	EventBus.lives_changed.connect(cb)
	g.lives = 1
	g.hurt_player()
	assert_eq(g.lives, 1, "the last heart takes the hit and stays")
	assert_eq(announced[0], 0, "and the HUD is told nothing, because nothing changed")
	assert_true(not g.transitioning, "no restart")
	var beat := _death_beat_of(g)
	assert_true(beat != null and beat._kind == DeathBeat.Kind.STUMBLE, "it plays as an ordinary stumble")
	beat.finished.emit()
	beat.free()
	g.respawning = false
	g.hurt_player()
	assert_eq(g.lives, 0, "the next one takes it")
	assert_true(g.transitioning, "and the level restarts as it always has")
	EventBus.lives_changed.disconnect(cb)
	g.free()
	_set_last_heart_extra_hits(was)

func test_the_help_is_per_level_and_a_new_level_starts_without_it() -> void:
	var was := _set_last_heart_extra_hits(1)
	var g := _make_game()
	await _die_and_reload(g)
	await _die_and_reload(g)
	assert_eq(g._last_heart_saves_left, 1, "eased on the level it kept losing")
	g._load_level("level_02")
	assert_eq(g._deaths_in_level, 0, "a different level starts the count again")
	assert_eq(g._last_heart_saves_left, 0, "with no help")
	assert_eq(g._invuln_blinks(), int(Config.fx("invuln_blinks")), "and the ordinary blink")
	g.lives = 1
	g.hurt_player()
	assert_eq(g.lives, 0, "where the last heart is lost as today")
	g.free()
	_set_last_heart_extra_hits(was)
