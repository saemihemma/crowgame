extends Node
## Headless physics integration probe (Slice 4): loads the real Game scene with
## level_01, runs physics frames, and asserts the crow falls and lands on the
## ground tile (is_on_floor, resting near the spawn's feet row). Unit tests can't
## advance physics, so this runs as its own scene and self-quits with an exit code.
##
## Then it jumps, from that ground, and asserts the jump announced itself. For a
## long time it did not: PlayerMotion raised is_jumping and cleared it in the same
## call whenever the jump started on the floor, player.gd waited for an edge that
## never came, and only coyote jumps -- the ones that start in the air -- ever
## played the jump sound or kicked up dust. The dust burst is what is counted
## here because it is the half of _on_jumped a headless run can see.
##
## Run: godot --headless --path godot res://tests/integration/LandProbe.tscn

const GAME_SCENE := preload("res://scenes/Game.tscn")
const MAX_FRAMES := 150
## A jump from the ground has to be SEEN to start: its dust appears on the tick
## the impulse fires. Two frames is one more than it needs.
const JUMP_FRAMES := 2

var _game: Node2D
var _frames := 0
var _jump_started_at := -1
var _dust_before := 0
var _landed_y := 0.0

func _ready() -> void:
	_game = GAME_SCENE.instantiate()
	_game.level_key = "level_01"
	add_child(_game)

func _physics_process(_delta: float) -> void:
	_frames += 1
	if _jump_started_at >= 0:
		_check_jump()
		return
	if _frames < MAX_FRAMES:
		return
	var ok := true
	var msgs: Array[String] = []
	var player: CharacterBody2D = _game.get_player()
	if player == null:
		ok = false
		msgs.append("player did not spawn")
	else:
		var y := player.global_position.y
		if not player.is_on_floor():
			ok = false
			msgs.append("player not on floor after %d frames (y=%.1f)" % [_frames, y])
		# Feet should rest at the top of the ground row (~512), within a tile.
		if absf(y - 512.0) > 40.0:
			ok = false
			msgs.append("player rest y=%.1f not near expected 512" % y)
		if not is_finite(y):
			ok = false
			msgs.append("player y is not finite")

	if not ok:
		print("[FAIL] land_probe:")
		for m in msgs:
			print("        %s" % m)
		get_tree().quit(1)
		return
	# Landed. Now jump: pressed here, in the same physics tick the crow is about
	# to run, which is exactly what a key press between two ticks looks like.
	_landed_y = player.global_position.y
	_dust_before = _bursts_in_world()
	_jump_started_at = _frames
	Input.action_press("jump")

func _check_jump() -> void:
	var player: CharacterBody2D = _game.get_player()
	var rising := player.velocity.y < 0.0
	var dust := _bursts_in_world() - _dust_before
	if dust == 0 and _frames - _jump_started_at < JUMP_FRAMES:
		return
	Input.action_release("jump")
	set_physics_process(false)
	if dust == 1 and rising:
		print("[pass] land_probe: crow landed on ground (y=%.1f), then jumped from it with one puff of dust" % _landed_y)
		get_tree().quit(0)
		return
	print("[FAIL] land_probe: landed, but a jump from the ground made %d dust burst(s) in %d frames (rising=%s); expected exactly 1" % [
		dust, _frames - _jump_started_at, str(rising)])
	get_tree().quit(1)

func _bursts_in_world() -> int:
	var n := 0
	for child in _game.get_node("World").get_children():
		if child is GPUParticles2D:
			n += 1
	return n
