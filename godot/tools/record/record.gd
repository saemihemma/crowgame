extends Node
## Gameplay recorder: the moving half of the look-at-the-real-game loop.
##
## capture.gd photographs a state. A photograph cannot show a jump arc, a landing
## squash, a coin pickup or how long a board takes to open, and those are exactly
## the changes that get described in a commit message and never seen. This runs
## the real Game scene for one level with an autopilot holding the controls, and
## Godot's movie writer turns what it renders into frames:
##
##   bash godot/tools/record.sh level_01 20
##
## (record.sh owns the movie writer flags and the ffmpeg step; this scene only
## plays.) User arguments: <level> [seconds] [locale].
##
## THE AUTOPILOT PRESSES BUTTONS, AND ONLY BUTTONS. It moves the crow through the
## project's own input actions -- move_right, move_left, jump, sprint -- with
## Input.action_press, which is the same state the keyboard and the touch pads
## write. It never sets a position or a velocity, so a recording is evidence
## about how the game plays and not about the harness. The maths board is the one
## exception, on the same terms capture.gd's math variants use: the answer goes
## in through MathChallenge.submit_answer, the board's own entry point.
##
## It plays like a child who has been told where the door is: run right, jump
## what is in the way, stop at an owl and answer it, carry on. It is not a
## speedrunner and need not finish a level. What it must not do is stand still --
## see STUCK_FRAMES.
##
## Each run prints a line per event with its time in the film ("12.63s  owl
## saved"), so a reviewer can seek to the moment instead of scrubbing for it.
##
## What it is not good at, so nobody reads a failure as news about the game: it
## never goes back for an owl it missed, so a locked door leaves it pacing at the
## end of the level; and it loses hearts to the later worlds' harder furniture
## (spitters, spikes under a low ceiling at the start of level_15).

const GAME_SCENE := preload("res://scenes/Game.tscn")

## Must match --fixed-fps in record.sh: the movie writer steps the game exactly
## this many times per second of film, so seconds become a frame count here.
const FPS := 60
const DEFAULT_SECONDS := 20.0
## One fixed seed, so two recordings of the same build are the same film and a
## before/after pair differs only by the change being shown.
const RNG_SEED := 5701
## Frames before the first button goes down. Shorter than capture.gd's settle:
## a film may show the level arriving, it only must not walk into a half-built one.
const SETTLE_FRAMES := 30

# --- What the autopilot can see ---------------------------------------------
# Distances in world pixels. These tune the HARNESS, not the game, which is why
# they are named here and not in data/tuning: nothing a player feels reads them.

## How far past the crow's toes the floor is tested for an edge. Small on purpose:
## a late jump crosses the most gap, and coyote time forgives the last few pixels.
const EDGE_MARGIN := 6.0
## Floor probes start this far above the feet, so a one-pixel lip is still floor.
const PROBE_LIFT := 16.0
## A floor this far below the feet is a step down to walk off, not a gap to jump.
const DROP_OK := 112.0
## Walls are felt for at the ankle, the middle and the crown, this far in from
## each end of the body: a one-tile step stops the feet, and the edge of a
## platform at head height stops a crow standing on the step below it.
const WALL_PROBE_INSET := 6.0
const WALL_LOOK := 14.0
## Jump when something that walks or flies is this close in front of the toes.
const DANGER_LOOK := 44.0
## Spikes do not come to meet the crow, so the jump over them can leave late --
## and has to, where a low ceiling cuts the arc short. Late means this far out
## plus the ground covered while the feet rise clear of the points, which is
## further for a crow that is running.
const HAZARD_LOOK := 8.0
const HAZARD_LEAD := 0.075
## How far around a hazard still counts as the hazard when choosing a landing.
const DANGER_PAD := 6.0
## Where a walking or flying thing will be this many ticks from now counts as
## where it is: a cockroach is jumped by where it is going, and a spat
## projectile arrives long before it is "close".
const MOVER_LEAD_FRAMES := 14.0
## How long a mid-air brake takes to bite, for asking where it would set down.
const BRAKE_LEAD := 0.2
## Vertical slack when asking whether a hazard is on the crow's own storey.
const DANGER_BAND := 24.0
## How far down a landing is looked for.
const LAND_DEPTH := 400.0
## Above this speed a mid-air brake pushes back; below it, letting go is enough.
const BRAKE_SPEED := 60.0
## Looking across a gap for its far side.
const SCAN_STEP := 16.0
const SCAN_MAX := 352.0
const FAR_SIDE_LIFT := 96.0
## A gap wider than this wants the sprint key held on the way in. Under the
## walking reach measured in feature_flags.json (5.9 tiles), with margin.
const WALK_REACH := 150.0
## How far ahead a wide gap, or a place the crow was hurt before, starts the run.
const RUNUP_LOOK := 224.0
## A big coin this far ahead and this far overhead is worth a jump.
const COIN_LOOK_MIN := 8.0
const COIN_LOOK_MAX := 56.0
const COIN_RISE_MIN := 40.0
const COIN_RISE_MAX := 150.0

# --- How it behaves ----------------------------------------------------------

## Frames without getting any further right before it gives up on walking and
## backs off for a running jump. A second and a half, so the film never holds
## two seconds of a crow leaning on a wall.
const STUCK_FRAMES := 90
const PROGRESS_PX := 8.0
## Further left than this in one tick is a respawn, not a step.
const TELEPORT_PX := 32.0
const BACKUP_FRAMES := 40
const RUNUP_FRAMES := 100
## A jump that did not leave the ground is let go after this long, so the next
## press is a new press.
const JUMP_GROUND_FRAMES := 6
## How long a maths question is "read" before it is answered.
const THINK_FRAMES := 50
## How long a lesson card is read, and the longest it will wait on a card's own
## animation before moving on regardless.
const CARD_READ_FRAMES := 48
const CARD_MAX_FRAMES := 180
## After a board closes: watch the owl leave, then wait this long for a chained
## owl's next question before walking on.
const OWL_SETTLE_FRAMES := 50
const OWL_PATIENCE_FRAMES := 120
const OWL_NEAR := 110.0
## An enemy this close, on either side, is a reason to stop standing about.
const THREAT_LOOK := 96.0

const MOVE_ACTIONS := ["move_left", "move_right", "jump", "sprint"]

var _game: Node = null
var _frame := 0
var _total_frames := 0
var _held: Dictionary = {}
var _jump_frames := 0

## The crow, re-read every frame: a level swap frees one and spawns another.
var _player: CharacterBody2D = null
var _player_id := 0
var _body := Vector2.ZERO
var _feet := Vector2.ZERO

var _world_id := 0
var _hazards: Array[Rect2] = []
var _big_coins: Array[Node2D] = []
## Where each mover was last tick, by instance id, to tell which way it is going.
var _mover_x: Dictionary = {}
var _moving: Array[Rect2] = []
var _movers_frame := 0

var _best_x := 0.0
var _last_x := 0.0
var _stalled := 0
var _backing := 0
var _runup := 0
## Where the crow has been hurt in this level, so the next approach is a run.
var _hard_spots: Array[float] = []

var _overlay_key := ""
var _overlay_frames := 0
var _overlay_was_up := false
var _linger := 0
var _owl: Node2D = null
var _owl_wait := 0

var _stats := {"answered": 0, "owls": 0, "hurt": 0, "unstuck": 0, "furthest": 0.0}
var _levels_seen: PackedStringArray = []

func _ready() -> void:
	# Overlays and the pause screen stop parts of the tree; the recorder is the
	# hand on the controller and has to keep going through all of it.
	process_mode = Node.PROCESS_MODE_ALWAYS
	# Before the crow, so a button pressed this tick is read this tick.
	process_physics_priority = -1
	seed(RNG_SEED)

	var args := OS.get_cmdline_user_args()
	var key := String(args[0]) if args.size() > 0 else ""
	if not _is_level(key):
		printerr("[record] no such level '%s'" % key)
		get_tree().quit(1)
		return
	var seconds := DEFAULT_SECONDS
	if args.size() > 1 and args[1] != "":
		seconds = float(args[1])
	if seconds <= 0.0:
		printerr("[record] seconds must be above zero, got '%s'" % args[1])
		get_tree().quit(1)
		return
	_total_frames = int(round(seconds * FPS))
	if args.size() > 2 and args[2] != "":
		TextManager.set_locale(args[2])

	EventBus.player_hurt.connect(_on_player_hurt)
	EventBus.owl_saved.connect(_on_owl_saved)

	_game = GAME_SCENE.instantiate()
	_game.level_key = key
	add_child(_game)
	print("[record] %s  %d frames at %d fps" % [key, _total_frames, FPS])

func _is_level(key: String) -> bool:
	for entry in LevelManager.get_levels():
		if String(entry.get("key", "")) == key:
			return true
	return false

func _physics_process(_delta: float) -> void:
	if _game == null:
		return
	_frame += 1
	var want := {}
	if _frame > SETTLE_FRAMES and _frame < _total_frames:
		want = _decide()
	_apply(want)
	# On the last tick, not the one after: the frame this tick draws is the
	# film's last, and one more would make every clip a frame longer than asked.
	if _frame >= _total_frames:
		_finish()

func _finish() -> void:
	set_physics_process(false)
	_apply({})
	print("[record] played %s  furthest x=%d  owls freed %d  answers %d  hurt %d  unstuck %d" % [
		" > ".join(_levels_seen), int(_stats["furthest"]), _stats["owls"],
		_stats["answered"], _stats["hurt"], _stats["unstuck"]])
	get_tree().quit(0)

## One line per thing that happened, stamped with where it is in the film, so a
## reviewer can seek straight to the owl or the stumble instead of scrubbing.
func _log(what: String) -> void:
	print("[record] %6.2fs  %s" % [float(_frame) / FPS, what])

# --- The hand on the controller ----------------------------------------------

## Make the held buttons match `want`. Only changes are sent, so a held key is
## one press and Input.is_action_just_pressed means what it means for a child.
func _apply(want: Dictionary) -> void:
	for action in MOVE_ACTIONS:
		var down := bool(want.get(action, false))
		if down == bool(_held.get(action, false)):
			continue
		_held[action] = down
		if down:
			Input.action_press(action)
		else:
			Input.action_release(action)

# --- Deciding what to press --------------------------------------------------

func _decide() -> Dictionary:
	var key := LevelManager.get_current_level_key()
	if _levels_seen.is_empty() or _levels_seen[_levels_seen.size() - 1] != key:
		_levels_seen.append(key)
		_log("enters %s" % key)

	# A board is up: hands off the crow, attend to the board.
	if _drive_overlay():
		_overlay_was_up = true
		_stalled = 0
		return {}
	if _overlay_was_up:
		_overlay_was_up = false
		_overlay_key = ""
		_linger = OWL_SETTLE_FRAMES
		_owl = _nearest_owl()
		_owl_wait = 0

	_player = _game.get_player()
	# No crow, or a crow the game has frozen (a stumble, a door, a level swap):
	# nothing to steer, and not the autopilot's fault that nothing moves.
	if _player == null or not is_instance_valid(_player) or not _player.is_physics_processing():
		_stalled = 0
		return {}
	_read_player()
	_read_world()
	# Once per tick: reading the movers is also what remembers where they were.
	_moving = _movers()

	# Watch the owl go, and give a chained one the chance to ask again -- unless
	# something is walking up while the crow stands there, which ends the wait.
	if _danger_between(_moving, _feet.x - THREAT_LOOK, _feet.x + THREAT_LOOK):
		_linger = 0
		_owl = null
	if _linger > 0:
		_linger -= 1
		_stalled = 0
		return {}
	if _owl != null:
		if is_instance_valid(_owl) and _owl_wait < OWL_PATIENCE_FRAMES:
			_owl_wait += 1
			_stalled = 0
			return {}
		_owl = null

	_track_progress()
	if _backing > 0:
		return _back_up()
	return _run_right()

func _read_player() -> void:
	_feet = _player.global_position
	if _player.get_instance_id() == _player_id:
		return
	# A new crow means a new level (or the first one): forget the old one's map.
	_player_id = _player.get_instance_id()
	_body = _rect_of(_player).size
	_best_x = _feet.x
	_last_x = _feet.x
	_stalled = 0
	_backing = 0
	_runup = 0
	_hard_spots.clear()

## The parts of the level that never move, found once per level. By scene file,
## the way capture.gd finds its owls: neither spikes nor big coins join a group.
func _read_world() -> void:
	var world := _game.get_node_or_null("World")
	if world == null or world.get_instance_id() == _world_id:
		return
	_world_id = world.get_instance_id()
	_hazards.clear()
	_big_coins.clear()
	for child in world.get_children():
		var scene := child.scene_file_path.get_file()
		if scene == "Hazard.tscn":
			_hazards.append(_rect_of(child as Node2D))
		elif scene == "BigCoin.tscn":
			_big_coins.append(child as Node2D)

func _track_progress() -> void:
	_stats["furthest"] = maxf(float(_stats["furthest"]), _feet.x)
	# Put back at the start (a stumble, a fall): no step moves a crow this far,
	# so it was moved. Progress is measured from where it was put, or the walk
	# back to where it had got to would read as a second and a half of going
	# nowhere and send it backing away from open ground.
	if _feet.x < _last_x - TELEPORT_PX:
		_best_x = _feet.x
		_stalled = 0
		_backing = 0
	_last_x = _feet.x
	if _feet.x > _best_x + PROGRESS_PX:
		_best_x = _feet.x
		_stalled = 0
		return
	_stalled += 1
	if _stalled >= STUCK_FRAMES and _backing == 0:
		_stalled = 0
		_backing = BACKUP_FRAMES
		_stats["unstuck"] += 1
		_log("stuck at x=%d, backing up for a run" % int(_feet.x))

## Step back from whatever it was, then come at it again with the run key down.
func _back_up() -> Dictionary:
	_backing -= 1
	var behind := _feet.x - _body.x * 0.5 - EDGE_MARGIN
	# Not off a ledge: backing into a pit to get a run-up is not a run-up.
	var floor_behind := not is_nan(_ground_y(behind, _feet.y - PROBE_LIFT, _feet.y + DROP_OK))
	if _backing == 0 or (_player.is_on_floor() and not floor_behind):
		_backing = 0
		_runup = RUNUP_FRAMES
		# Progress is measured from where the run starts, or the walk back to
		# where it stalled would count as a second stall.
		_best_x = _feet.x
		return {}
	return {"move_left": true}

func _run_right() -> Dictionary:
	var want := {"move_right": true}
	var toes := _feet.x + _body.x * 0.5
	var on_floor := _player.is_on_floor()

	if _runup > 0:
		_runup -= 1
		want["sprint"] = true
	for spot in _hard_spots:
		if spot >= _feet.x and spot - _feet.x <= RUNUP_LOOK:
			want["sprint"] = true

	if on_floor:
		var edge := toes + EDGE_MARGIN
		var gap_here := not _floor_at(edge)
		var gap_from := edge if gap_here else _next_gap(edge)
		var width := _gap_width(gap_from) if not is_nan(gap_from) else 0.0
		if width > WALK_REACH and width != INF:
			want["sprint"] = true
		if gap_here and width == INF:
			# Nothing to land on out there: that is the end of the level, not a
			# gap. Stop at the edge instead of jumping off the world.
			want.erase("move_right")
			if _player.velocity.x > BRAKE_SPEED:
				want["move_left"] = true
			return want
		var jump_now := gap_here \
			or _wall_ahead() \
			or _danger_between(_hazards, toes, \
				toes + HAZARD_LOOK + absf(_player.velocity.x) * HAZARD_LEAD) \
			or _danger_between(_moving, toes, toes + DANGER_LOOK) \
			or _coin_overhead()
		if jump_now and not bool(_held.get("jump", false)):
			want["jump"] = true
			_jump_frames = 0
		elif bool(_held.get("jump", false)) and _jump_frames < JUMP_GROUND_FRAMES:
			want["jump"] = true
		_jump_frames += 1
		return want

	# In the air. Hold the jump to the top of the arc: letting go early is how
	# this crow makes a short hop, and the autopilot wants the whole one.
	if bool(_held.get("jump", false)) and _player.velocity.y < 0.0:
		want["jump"] = true
	# Over good ground, on an arc that comes down somewhere bad -- past the end
	# of a stepping stone, or onto spikes: stay over the good ground. Only when
	# braking would set it down somewhere good, though. Over a pit, or already
	# out over the spikes, there is nothing to stay over and the only way is on.
	# Spikes and holes only: a cockroach will not be where it is by the time the
	# crow lands, and hovering in front of one is how to be walked into.
	var stop_x := _feet.x + _player.velocity.x * BRAKE_LEAD
	if _safe_landing(_feet.x) and _safe_landing(stop_x) and not _safe_landing(_landing_x()):
		want.erase("move_right")
		if _player.velocity.x > BRAKE_SPEED:
			want["move_left"] = true
	return want

## Where the arc the crow is on meets the height of the ground now under it.
## An estimate for steering by, from the motion model's own gravity; the real
## landing is whatever the physics decides.
func _landing_x() -> float:
	var ground := _ground_y(_feet.x, _feet.y - PROBE_LIFT * 0.25, _feet.y + LAND_DEPTH)
	if is_nan(ground):
		return _feet.x
	var v := _player.velocity
	var g := PlayerMotion.WORLD_GRAVITY
	var t := (-v.y + sqrt(v.y * v.y + 2.0 * g * maxf(0.0, ground - _feet.y))) / g
	return _feet.x + v.x * t

# --- Senses ------------------------------------------------------------------

## Height of the first solid thing under a point, or NAN. Asked of the physics
## server with the crow's own mask, so "solid" means what it means to the crow.
func _ground_y(x: float, from_y: float, to_y: float) -> float:
	var query := PhysicsRayQueryParameters2D.create(
		Vector2(x, from_y), Vector2(x, to_y), _player.collision_mask)
	# A probe that starts inside a wall is standing on something, not over a hole.
	query.hit_from_inside = true
	var hit := _player.get_world_2d().direct_space_state.intersect_ray(query)
	return float((hit["position"] as Vector2).y) if not hit.is_empty() else NAN

func _floor_at(x: float) -> bool:
	return not is_nan(_ground_y(x, _feet.y - PROBE_LIFT, _feet.y + DROP_OK))

## Where the floor next gives out ahead, within a run-up's distance, or NAN.
func _next_gap(from_x: float) -> float:
	var d := SCAN_STEP
	while d <= RUNUP_LOOK:
		if not _floor_at(from_x + d):
			return from_x + d
		d += SCAN_STEP
	return NAN

## How far it is across a gap to something to land on; INF when there is nothing.
func _gap_width(from_x: float) -> float:
	var d := SCAN_STEP
	while d <= SCAN_MAX:
		if not is_nan(_ground_y(from_x + d, _feet.y - FAR_SIDE_LIFT, _feet.y + LAND_DEPTH)):
			return d
		d += SCAN_STEP
	return INF

func _wall_ahead() -> bool:
	var space := _player.get_world_2d().direct_space_state
	var reach := Vector2(_body.x * 0.5 + WALL_LOOK, 0.0)
	for lift in [WALL_PROBE_INSET, _body.y * 0.5, _body.y - WALL_PROBE_INSET]:
		var from := Vector2(_feet.x, _feet.y - float(lift))
		var query := PhysicsRayQueryParameters2D.create(from, from + reach, _player.collision_mask)
		if not space.intersect_ray(query).is_empty():
			return true
	return false

## Whatever is walking or flying about that hurts. Enemies and projectiles
## announce themselves by group; the spikes, which never move, are in _hazards.
func _movers() -> Array[Rect2]:
	var out: Array[Rect2] = []
	var seen := {}
	# "Last tick" has to have been the last tick. After a board, the remembered
	# places are seconds old, and the distance since reads as a cockroach moving
	# at the speed of a train -- which the crow then jumps at from across the level.
	if _frame - _movers_frame != 1:
		_mover_x.clear()
	_movers_frame = _frame
	for group in ["enemy", "hazard"]:
		for node in get_tree().get_nodes_in_group(group):
			if not (node is Node2D) or node.is_queued_for_deletion():
				continue
			if node.has_method("is_dead") and node.is_dead():
				continue
			var r := _rect_of(node as Node2D)
			var id := node.get_instance_id()
			var x := (node as Node2D).global_position.x
			# Stretched toward where it is heading, by how far it moved this tick.
			var lead := (x - float(_mover_x.get(id, x))) * MOVER_LEAD_FRAMES
			seen[id] = x
			out.append(r.expand(Vector2(r.position.x + lead, r.position.y)) if lead < 0.0 \
				else r.expand(Vector2(r.end.x + lead, r.position.y)))
	_mover_x = seen
	return out

## Is any danger on the crow's storey between two x positions?
func _danger_between(dangers: Array[Rect2], x0: float, x1: float, floor_y: float = NAN) -> bool:
	var base := _feet.y if is_nan(floor_y) else floor_y
	for r in dangers:
		if r.end.x < x0 or r.position.x > x1:
			continue
		if r.end.y > base - _body.y - DANGER_BAND and r.position.y < base + DANGER_BAND:
			return true
	return false

## Ground under a point, with no spikes on it.
func _safe_landing(x: float) -> bool:
	var ground := _ground_y(x, _feet.y - PROBE_LIFT * 0.25, _feet.y + LAND_DEPTH)
	if is_nan(ground):
		return false
	var reach := _body.x * 0.5 + DANGER_PAD
	return not _danger_between(_hazards, x - reach, x + reach, ground)

func _coin_overhead() -> bool:
	for coin in _big_coins:
		if not is_instance_valid(coin) or coin.is_queued_for_deletion():
			continue
		var ahead := coin.global_position.x - _feet.x
		var rise := _feet.y - coin.global_position.y
		if ahead >= COIN_LOOK_MIN and ahead <= COIN_LOOK_MAX \
				and rise >= COIN_RISE_MIN and rise <= COIN_RISE_MAX:
			return true
	return false

func _nearest_owl() -> Node2D:
	var player: CharacterBody2D = _game.get_player()
	if player == null or not is_instance_valid(player):
		return null
	var best: Node2D = null
	var best_d := OWL_NEAR
	for node in get_tree().get_nodes_in_group("npc"):
		if not (node is Node2D) or node.is_queued_for_deletion():
			continue
		var d := player.global_position.distance_to((node as Node2D).global_position)
		if d < best_d:
			best = node as Node2D
			best_d = d
	return best

## The box a body collides with, in world space: every collision shape under the
## node, merged. Measured, not assumed, so a resized sprite moves the autopilot's
## idea of it too.
func _rect_of(node: Node2D) -> Rect2:
	var out := Rect2()
	var found := false
	for child in node.find_children("*", "CollisionShape2D", true, false):
		var shape_node := child as CollisionShape2D
		if shape_node.shape == null or shape_node.disabled:
			continue
		var r := shape_node.shape.get_rect()
		r.position += shape_node.global_position
		out = out.merge(r) if found else r
		found = true
	return out if found else Rect2(node.global_position, Vector2.ZERO)

func _on_owl_saved() -> void:
	_stats["owls"] += 1
	_log("owl saved")

func _on_player_hurt() -> void:
	_stats["hurt"] += 1
	_log("hurt at x=%d%s" % [int(_feet.x), " (with a board up)" if _overlay_was_up else ""])
	_hard_spots.append(_feet.x)

# --- The boards ---------------------------------------------------------------

## Attend to whichever board is up. Returns whether one was.
func _drive_overlay() -> bool:
	if _game.is_math_tutorial_active():
		var lesson = _game.get_math_tutorial()
		_tick_overlay("lesson:%d:%d" % [lesson.get_instance_id(), lesson.current_index()])
		var ready: bool = _overlay_frames >= CARD_READ_FRAMES and not lesson.visual_is_animating()
		if ready or _overlay_frames >= CARD_MAX_FRAMES:
			_overlay_frames = 0
			_turn_card(lesson)
		return true
	if _game.is_math_challenge_active():
		var board = _game.get_math_challenge()
		_tick_overlay("board:%d:%s" % [
			board.get_instance_id(), str(board.current_problem.get("id", ""))])
		# Every THINK_FRAMES, not once: a board that is still up has not been
		# answered, whatever the reason, and waiting on it would hang the film.
		if _overlay_frames >= THINK_FRAMES and board.is_active():
			_overlay_frames = 0
			var answer: Dictionary = board.current_problem.get("answer", {})
			var index := _index_of(answer.get("options", []), answer.get("correct", null))
			if index >= 0:
				board.submit_answer(index)
				_stats["answered"] += 1
				_log("answers %s" % str(answer.get("correct", "")))
		return true
	return false

func _tick_overlay(key: String) -> void:
	if key != _overlay_key:
		if key.get_slice(":", 1) != _overlay_key.get_slice(":", 1):
			_log("%s opens" % key.get_slice(":", 0))
		_overlay_key = key
		_overlay_frames = 0
	_overlay_frames += 1

## A lesson card either asks something or waits to be turned.
func _turn_card(lesson: Node) -> void:
	var choice: Variant = lesson.current_card().get("choice", null)
	if choice is Dictionary and not ((choice as Dictionary).get("options", []) as Array).is_empty():
		var options: Array = (choice as Dictionary).get("options", [])
		var index := _index_of(options, (choice as Dictionary).get("correct", null))
		if index >= 0:
			lesson.choose(index)
			return
	lesson.advance()

## Compared as text, as the board itself compares them: options arrive as ints,
## floats or strings depending on who authored the problem.
func _index_of(options: Array, correct: Variant) -> int:
	for i in options.size():
		if str(options[i]) == str(correct):
			return i
	return -1
