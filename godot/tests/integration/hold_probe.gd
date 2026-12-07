extends Node
## Headless physics probe: while a lesson or a maths board is up, the world holds
## still and the crow is safe -- and when the last of them closes, the level is
## exactly as live as it was.
##
## WHAT THIS IS HERE TO CATCH. The board used to freeze only the crow. Park it in
## front of a patrol on level_07, open a question, and the roach walks into a
## crow that cannot move: 3 lives to 2 after about 2.3 seconds, then a stumble
## that wakes the crow and puts it back at the level start underneath the open
## board. The unit tests in test_game_logic.gd pin the rules; this drives the
## real hitbox, the real patrol and the real overlays through real frames,
## because "hurt_player returns early" and "nothing arrives to call it" are
## different promises and only the second is visible from in here.
##
## The script, in the order a child would meet it:
##   1. park the crow in the path of the first patrol;
##   2. open a lesson, the way an owl does, and hold it;
##   3. skip it, and open the question it was for from the lesson's own closed
##      callback -- the same hand-over MathChallengeComponent makes;
##   4. hold the board, then answer it correctly and let it close itself;
##   5. watch the patrol walk on and take the heart it was always going to take.
##
## Step 5 is not an afterthought. A hold that never lets go would pass 1-4.
##
## Run: godot --headless --fixed-fps 60 --path godot res://tests/integration/HoldProbe.tscn
## (--fixed-fps makes each frame exactly one physics tick with no wait between
## them; without it the probe is the same test at wall-clock speed.)

const GAME_SCENE := preload("res://scenes/Game.tscn")
const LEVEL := "level_07"
const LESSON := "counting.to_five"
## How far ahead of the patrol the crow stands. At the roach's 40px/s this is
## the reviewers' "about 2.3 seconds" once both half-widths are taken off.
const PARK_GAP := 120.0
## Frames to let the level settle, and to read which way the patrol is walking.
const SETTLE_FRAMES := 5
const READ_FRAMES := 10
## The overlays are up for ~1500 physics frames between them: 25 seconds, ten
## times longer than the bug needed.
const LESSON_FRAMES := 300
const BOARD_FRAMES := 1200
## Long enough for the patrol to cover PARK_GAP four times over once released.
const RELEASE_FRAMES := 600
const MAX_FRAMES := 3000

enum Phase {SETTLE, READ, LESSON, BOARD, CLOSING, RELEASED}

var _game: Node2D
var _enemy: Node2D
var _frames := 0
var _phase: int = Phase.SETTLE
var _phase_started := 0
var _enemy_x_at_settle := 0.0
var _parked := Vector2.ZERO
var _enemy_held := Vector2.ZERO
var _board_opened_in_handover := false
var _enemy_moved_after := false

func _ready() -> void:
	# Fresh learner, as OwlProbe does: the board is answered for real below and
	# the answer goes through the learner model.
	ELOManager.initialize(null)
	LearnerStateManager.initialize({"childId": "c", "familyId": "f"}, null, ELOManager.get_stats())
	MathProblemManager.reset_answered()
	_game = GAME_SCENE.instantiate()
	_game.level_key = LEVEL
	add_child(_game)

func _overlay_up() -> bool:
	return _game.is_math_challenge_active() or _game.is_math_tutorial_active()

func _physics_process(_delta: float) -> void:
	_frames += 1
	if _frames >= MAX_FRAMES:
		_finish(false, "timed out in phase %d" % _phase)
		return
	match _phase:
		Phase.SETTLE:
			if _frames < SETTLE_FRAMES:
				return
			_enemy = _first_patrol()
			if _enemy == null:
				_finish(false, "%s has no patrol to stand in front of" % LEVEL)
				return
			_enemy_x_at_settle = _enemy.global_position.x
			_enter(Phase.READ)
		Phase.READ:
			if _frames - _phase_started < READ_FRAMES:
				return
			var dir := signf(_enemy.global_position.x - _enemy_x_at_settle)
			if dir == 0.0:
				_finish(false, "the patrol is not walking before anything is opened")
				return
			# In its path, on its floor, facing nothing in particular.
			_parked = _enemy.global_position + Vector2(dir * PARK_GAP, 0.0)
			var player: CharacterBody2D = _game.get_player()
			player.global_position = _parked
			player.velocity = Vector2.ZERO
			player.get_motion_state()["vx"] = 0.0
			player.get_motion_state()["vy"] = 0.0
			if _parked.distance_to(_game.spawn_point) < PARK_GAP:
				_finish(false, "parked on the spawn point; 'not sent back to spawn' would prove nothing")
				return
			if not _game.launch_math_tutorial(TutorialManager.get_tutorial(LESSON), _on_lesson_closed):
				_finish(false, "the lesson did not open")
				return
			_enter(Phase.LESSON)
		Phase.LESSON:
			# The lesson was opened from inside a physics tick, and Game holds the
			# hostiles at the end of the tick it is asked in (bodies cannot leave
			# the physics space mid-tick). So the patrol's held position is read
			# here, one tick after the launch -- and must never change again.
			if _frames - _phase_started == 1:
				_enemy_held = _enemy.global_position
			if not _held_ok("the lesson"):
				return
			if _frames - _phase_started < LESSON_FRAMES:
				return
			# Skipping hands over to the question inside the lesson's own closed
			# callback, so there is no frame between the two with nothing up.
			_game.get_math_tutorial().skip()
			if not _board_opened_in_handover or not _game.is_math_challenge_active():
				_finish(false, "the question did not open as the lesson closed")
				return
			_enter(Phase.BOARD)
		Phase.BOARD:
			if not _held_ok("the board"):
				return
			if _frames - _phase_started < BOARD_FRAMES:
				return
			var board: Node = _game.get_math_challenge()
			var idx := _correct_index(board.current_problem)
			if idx < 0:
				_finish(false, "the board has no correct option to tap")
				return
			# The right answer, tapped: the board celebrates and closes ITSELF a
			# beat later, and stays up -- and the world stays held -- until it does.
			board.submit_answer(idx)
			_enter(Phase.CLOSING)
		Phase.CLOSING:
			if _overlay_up():
				_held_ok("the closing board")
				return
			if _game.lives != 3:
				_finish(false, "lives were %d the moment the board closed" % _game.lives)
				return
			_enter(Phase.RELEASED)
		Phase.RELEASED:
			if _enemy.global_position != _enemy_held:
				_enemy_moved_after = true
			if _game.lives < 3:
				if not _enemy_moved_after:
					_finish(false, "a heart was lost after the board closed, but the patrol never moved")
					return
				_finish(true, "world held for %d frames of lesson and board (lives 3, crow and patrol where they were); released, the patrol walked on and took a heart after %d more" % [
					LESSON_FRAMES + BOARD_FRAMES, _frames - _phase_started])
				return
			if _frames - _phase_started >= RELEASE_FRAMES:
				_finish(false, "the level never came back: %d frames after the board closed the patrol %s and lives are still %d" % [
					RELEASE_FRAMES, "had moved" if _enemy_moved_after else "had not moved", _game.lives])

func _enter(phase: int) -> void:
	_phase = phase
	_phase_started = _frames

## Everything that must be true on every frame an overlay is up. Returns false
## (having finished the probe) on the first frame it is not, with the frame in
## the message: "at frame 141" is the roach arriving, and reads very differently
## from "at frame 0".
func _held_ok(what: String) -> bool:
	var into := _frames - _phase_started
	var player: CharacterBody2D = _game.get_player()
	if _game.lives != 3:
		_finish(false, "lost a heart under %s (lives %d, %d frames in)" % [what, _game.lives, into])
		return false
	if _game.respawning:
		_finish(false, "a respawn started under %s (%d frames in)" % [what, into])
		return false
	if not is_instance_valid(_enemy):
		_finish(false, "the patrol vanished under %s (%d frames in)" % [what, into])
		return false
	if _enemy.global_position != _enemy_held:
		_finish(false, "the patrol moved under %s: %s -> %s (%d frames in)" % [
			what, str(_enemy_held), str(_enemy.global_position), into])
		return false
	if player.global_position.distance_to(_parked) > 1.0:
		_finish(false, "the crow moved under %s: %s -> %s (%d frames in)" % [
			what, str(_parked), str(player.global_position), into])
		return false
	return true

func _on_lesson_closed(_payload: Dictionary) -> void:
	var problem: Variant = MathProblemManager.get_next_problem({})
	if problem == null:
		return
	_game.launch_math_challenge(problem, {"coinsReward": 0, "currentProblemIndex": 1, "problemCount": 1})
	_board_opened_in_handover = true

## The patrol nearest the start of the level, among this game's own.
func _first_patrol() -> Node2D:
	var best: Node2D = null
	for node in get_tree().get_nodes_in_group("enemy"):
		if not (node is Node2D) or not _game.is_ancestor_of(node):
			continue
		if best == null or (node as Node2D).global_position.x < best.global_position.x:
			best = node
	return best

func _correct_index(problem: Dictionary) -> int:
	var answer: Dictionary = problem.get("answer", {})
	var options: Array = answer.get("options", [])
	for i in options.size():
		if str(options[i]) == str(answer.get("correct", null)):
			return i
	return -1

func _finish(ok: bool, msg: String) -> void:
	set_physics_process(false)
	print(("[pass] " if ok else "[FAIL] ") + "hold_probe: " + msg)
	get_tree().quit(0 if ok else 1)
