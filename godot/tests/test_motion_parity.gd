extends TestCase
## Tier-1 movement-feel parity: replays scripted input sequences through
## PlayerMotion and asserts vx/vy/timers match the TS reference tick-for-tick
## (tools/golden/gen_motion_fixtures.ts).

const FIX_PATH := "res://tests/fixtures/motion_fixtures.json"
const TOL := 1e-6

var _fix: Dictionary = {}
var _tuning: Dictionary = {}

## Per-test setup: load the golden fixtures and the motion tuning once.
func _reset() -> void:
	if _fix.is_empty():
		var f := FileAccess.open(FIX_PATH, FileAccess.READ)
		_fix = JSON.parse_string(f.get_as_text())
		f.close()
		var t := FileAccess.open("res://data/tuning/player_base.json", FileAccess.READ)
		_tuning = JSON.parse_string(t.get_as_text())
		t.close()

func test_motion_parity() -> void:
	var dt := float(_fix["dt"])
	for sc in _fix["scenarios"]:
		var state := PlayerMotion.new_state()
		var x := 100.0
		var y := 100.0
		var ticks: Array = sc["ticks"]
		var frames: Array = sc["frames"]
		for i in ticks.size():
			var input: Dictionary = ticks[i]
			var on_floor := bool(input.get("on_floor", false))
			PlayerMotion.compute_velocity(state, input, on_floor, _tuning, dt)
			x += float(state["vx"]) * dt
			y += float(state["vy"]) * dt
			var exp: Dictionary = frames[i]
			assert_almost_eq(float(state["vx"]), float(exp["vx"]), TOL, "%s f%d vx" % [sc["name"], i])
			assert_almost_eq(float(state["vy"]), float(exp["vy"]), TOL, "%s f%d vy" % [sc["name"], i])
			assert_almost_eq(float(state["coyote_ms"]), float(exp["coyote_ms"]), 1e-4, "%s f%d coyote" % [sc["name"], i])
			assert_almost_eq(float(state["jump_buffer_ms"]), float(exp["jump_buffer_ms"]), 1e-4, "%s f%d buffer" % [sc["name"], i])
			assert_eq(bool(state["is_jumping"]), bool(exp["is_jumping"]), "%s f%d is_jumping" % [sc["name"], i])
			assert_almost_eq(x, float(exp["x"]), 1e-4, "%s f%d x" % [sc["name"], i])
			assert_almost_eq(y, float(exp["y"]), 1e-4, "%s f%d y" % [sc["name"], i])

## compute_velocity says, by its return value, on which tick the jump impulse
## fired. That is the only way to know: `is_jumping` cannot tell a caller,
## because a jump that starts on the floor raises it and clears it in the same
## call (see full_jump_arc frame 0 in the fixture: vy -475, is_jumping false).
## player.gd used to wait for that flag to rise, and so the jump sound and dust
## only ever played for coyote jumps.
##
## The tick each scenario jumps on, by name. Every scenario not listed here must
## never report a jump at all.
const JUMP_TICKS := {
	"full_jump_arc": [0],
	"tap_jump_is_full_height": [0],
	"coyote_jump": [3],
	"coyote_tap_full_height": [3],
	"jump_buffer_then_land": [2],
	"buffered_tap_full_height": [2],
	"sprint_jump_keeps_speed": null,  # jumps once; the tick is the fixture's business
}

func test_the_jump_tick_is_reported_exactly_once() -> void:
	var dt := float(_fix["dt"])
	var jump_velocity := float(_tuning["jumpVelocity"])
	for sc in _fix["scenarios"]:
		var state := PlayerMotion.new_state()
		var fired: Array = []
		var ticks: Array = sc["ticks"]
		for i in ticks.size():
			var input: Dictionary = ticks[i]
			if PlayerMotion.compute_velocity(state, input, bool(input.get("on_floor", false)), _tuning, dt):
				fired.append(i)
				assert_almost_eq(float(state["vy"]), -jump_velocity, TOL,
					"%s f%d: a reported jump is the tick vy becomes the impulse" % [sc["name"], i])
		var scenario := String(sc["name"])
		if not JUMP_TICKS.has(scenario):
			assert_eq(fired.size(), 0, "%s never jumps" % scenario)
		elif JUMP_TICKS[scenario] == null:
			assert_eq(fired.size(), 1, "%s jumps once" % scenario)
		else:
			assert_eq(fired, JUMP_TICKS[scenario], "%s reports its jump on the tick it starts" % scenario)

## One button, one height. However a jump starts -- held from the ground, tapped
## from the ground, tapped a moment late off a ledge (coyote), tapped a moment
## early before landing (buffered) -- it rises exactly as far, and that distance
## is the one tools/check_level_reachability.py builds every level against.
##
## It used to be three heights. Letting go early was meant to cut the ascent, but
## the cut could not fire on a jump from the floor, so it only ever landed on the
## two forgiveness cases: 145px held or tapped from the ground, 54px for a late
## tap, 37px for an early one. The children those windows exist for were the only
## ones it punished.
const FULL_ARC := "full_jump_arc"
## (coyote_jump and jump_buffer_then_land are not here only because they are
## older scenarios that stop before the apex, and their frames are not ours to
## lengthen.)
const SAME_HEIGHT_AS_FULL_ARC := [
	"tap_jump_is_full_height", "coyote_tap_full_height", "buffered_tap_full_height",
]

func test_every_jump_rises_the_same_distance() -> void:
	var full := _rise_of(FULL_ARC)
	var v := float(_tuning["jumpVelocity"])
	# Sanity against the closed form the reachability guard uses, v^2 / 2g: the
	# stepped integration lands a few pixels above it and never below.
	assert_true(full >= v * v / (2.0 * PlayerMotion.WORLD_GRAVITY * float(_tuning["gravityScale"])),
		"the full arc reaches at least the height levels are checked against (got %.2f)" % full)
	for scenario in SAME_HEIGHT_AS_FULL_ARC:
		assert_almost_eq(_rise_of(scenario), full, 1e-4, "%s rises as far as a held jump from the ground" % scenario)

## How far above its take-off point a scenario's jump gets: the y the crow had
## going into the tick the impulse fired, minus the highest y it reaches after.
## -1 if the scenario does not exist or never jumps, which no rise can equal.
func _rise_of(scenario: String) -> float:
	var dt := float(_fix["dt"])
	for sc in _fix["scenarios"]:
		if String(sc["name"]) != scenario:
			continue
		var state := PlayerMotion.new_state()
		var y := 0.0
		var takeoff_y := 0.0
		var top_y := 0.0
		var jumped := false
		for input in sc["ticks"]:
			var y_before := y
			if PlayerMotion.compute_velocity(state, input, bool(input.get("on_floor", false)), _tuning, dt):
				jumped = true
				takeoff_y = y_before
				top_y = y_before
			y += float(state["vy"]) * dt
			if jumped:
				top_y = minf(top_y, y)
		return takeoff_y - top_y if jumped else -1.0
	return -1.0
