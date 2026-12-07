extends CharacterBody2D
## Player — ported from the retired Phaser build; this is now the only implementation on a CharacterBody2D.
## Velocity is computed by the pure PlayerMotion model (Tier-1 feel parity);
## move_and_slide() resolves collisions, and we write the resolved velocity back
## so a landing zeroes vy exactly like Phaser's blocked.down does.
## Animation mirrors Player.ts: walk while moving on ground, static pose
## otherwise (no jump anim in the source). Jump fires dust + SFX.
##
## SHAPE IS SEPARATE FROM ANIMATION, and is where the jump feel lives.
## brand/BRAND_SYSTEM.md §2.4 asks for jump_rise, apex, fall and land as
## distinct states; the only crow art that exists is a one-frame idle and a
## nine-frame walk, so there are no sprites to hold. The doc already says `land`
## is "code, not frames" -- squash, overshoot, settle -- and the same is true of
## the other three here: they are scale on the pose the game already has, driven
## by vertical velocity, with every number in player_base.json's `feel` block.
##
## Deliberately NOT a change to PlayerMotion. Reduced gravity at the apex would
## be a physics change nobody has specified (the doc's `apex` is an animation
## state at |vy| < 60, not a gravity scale), and PlayerMotion is parity-locked
## against golden fixtures. Shape costs nothing and is most of what "the jump
## feels good" actually means.

const IDLE_SPRITE_KEY := "crow_idle"
const WALK_SPRITE_KEY := "crow_walk"
const JUMP_SPRITE_KEY := "crow_jump"

const PROJECTILE_SCENE := preload("res://scenes/Projectile.tscn")
@onready var WALK_SPEED_THRESHOLD: float = Config.ui("player/walk_speed_threshold", 10.0)  # |vx| for walk anim (Player.ts)

var _tuning: Dictionary = {}
var _state: Dictionary = PlayerMotion.new_state()
var _facing := 1
var _shoot_cooldown := 0.0
var _laser_speed := 400.0
var _laser_cooldown := 1.0

## Squash and stretch. `_shape` is where the sprite is now, `_shape_target` where
## the current state wants it; _apply_shape eases one toward the other so a state
## change reads as a move rather than a snap. A landing overrides both with a
## tween, because a landing is an event and the rest are conditions.
var _feel: Dictionary = {}
var _shape := Vector2.ONE
var _shape_target := Vector2.ONE
var _land_tween: Tween = null
var _was_on_floor := true
## Footsteps are measured in DISTANCE, not in time: a step every N pixels of
## ground travel stays in step with the walk cycle at any speed, so sprinting
## speeds the steps up for free and nothing has to know that sprint exists.
@onready var STEP_DISTANCE: float = Config.ui("player/step_distance_px", 46.0)
var _step_travel := 0.0

@onready var _sprite: AnimatedSprite2D = $Sprite
var _pose_held := false
var _pose_was_playing := false
@onready var _body: CollisionShape2D = $CollisionShape2D

## DRAWN BETWEEN PHYSICS TICKS, and it has to ask: the root opts every node out
## (scene_router.gd) and nothing above the crow opts back in. The camera is a
## child of the crow and inherits this. In _init rather than _ready so the node
## enters the tree already interpolated, which is when the engine resets it; a
## body that turned it on later would be drawn arriving from the origin.
func _init() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_ON

func _ready() -> void:
	add_to_group("player")
	add_child(CrowScarf.new())  # his scarlet scarf (BRAND 2.3); draws only, touches nothing
	# The body is drawn between ticks; the sprite's own squash is a per-frame
	# tween on top of that and is drawn as set.
	_sprite.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_size_body()
	_tuning = DataManager.get_dict("PLAYER_TUNING")
	if _tuning.is_empty():
		_tuning = {"accel": 600, "drag": 800, "maxSpeed": 160, "jumpVelocity": 475,
			"coyoteMs": 80, "jumpBufferMs": 100, "gravityScale": 1.0, "terminalVelocity": 500}
	_feel = _tuning.get("feel", {}) if _tuning.get("feel", null) is Dictionary else {}
	_build_animations()
	var combat := DataManager.get_dict("COMBAT_TUNING")
	_laser_speed = float(combat.get("laser_speed", 400))
	_laser_cooldown = float(combat.get("laser_cooldown_ms", 1000)) / 1000.0

## Fit the collider to the drawing, from sprite_spec.json.
func _size_body() -> void:
	var box := SpriteSheet.body_box(WALK_SPRITE_KEY)
	if _body == null or box == Vector2.ZERO:
		return
	var shape := RectangleShape2D.new()
	shape.size = box
	_body.shape = shape
	# Grown upward from the feet, which sit on the node origin.
	_body.position = Vector2(0.0, -box.y * 0.5)

## THE LADDER, and why "hold Up" needs no new key.
##
## Up and W are already `jump`. That is not a conflict to work around, it is the
## whole reason this reads well: a child's instinct at the bottom of a ladder is
## the same key they use to go up everywhere else. So on a ladder, the jump key
## climbs. `climb_down` (Down, S) is the one new binding, because nothing else in
## this game has ever meant "down".
##
## LETTING GO IS WALKING OFF. Deliberately not "press jump to release", which is
## the other common scheme and is impossible here -- jump is the key that climbs.
## Pressing left or right steps off the ladder and hands the crow back to
## gravity, which is what a child tries anyway, and reaching the top simply walks
## you onto whatever is there.
##
## Returns whether the crow is climbing, in which case the caller skips the
## motion model entirely.
const CLIMB_SPEED := 110.0

var _ladder: Ladder = null

func _climb(input: Dictionary, _delta: float) -> bool:
	var here := _ladder_here()
	if here == null:
		_ladder = null
		return false

	var up: bool = input.get("jump_held", false)
	var down: bool = Input.is_action_pressed("climb_down")
	var sideways: bool = input.get("left", false) or input.get("right", false)

	if _ladder == null:
		# Not climbing yet: only a deliberate press starts it. Standing on a
		# ladder's tile must not glue a child to it.
		if not (up or down):
			return false
		_ladder = here

	# Stepping off is a sideways press, and it hands the crow straight back to
	# gravity with the speed it had -- no launch, no pause.
	if sideways:
		_ladder = null
		return false

	# Dead centre of the rungs rather than clinging to one rail. Snapped rather
	# than tweened: a lerp here reads as the ladder pulling the crow around.
	global_position.x = here.centre_x()
	var vy := 0.0
	if up and not down:
		vy = -CLIMB_SPEED
	elif down and not up:
		vy = CLIMB_SPEED
	# Climbing past the top is just walking off it.
	if vy < 0.0 and global_position.y <= here.top_y():
		_ladder = null
		return false
	velocity = Vector2(0.0, vy)
	# The motion model is not running, so its state has to be told what happened
	# or the first frame after the ladder would resume the old fall.
	_state["vx"] = 0.0
	_state["vy"] = vy
	_state["is_jumping"] = false
	_state["coyote_ms"] = float(_tuning.get("coyoteMs", 80.0))
	return true

## The ladder the crow is standing on, or null. Asked of the physics server each
## tick rather than tracked with body_entered/exited: a ladder is scenery the
## crow queries, and an enter/exit pair can be missed when a level reloads under
## a climbing player.
func _ladder_here() -> Ladder:
	for area in get_tree().get_nodes_in_group("ladder"):
		var ladder := area as Ladder
		if ladder == null or not is_instance_valid(ladder):
			continue
		if absf(global_position.x - ladder.centre_x()) > Ladder.TILE * Ladder.CATCH_WIDTH * 0.5:
			continue
		if global_position.y < ladder.top_y() or global_position.y > ladder.bottom_y():
			continue
		return ladder
	return null

## Whether the crow is on a ladder right now, for the level guards and the tests.
func is_climbing() -> bool:
	return _ladder != null


func _build_animations() -> void:
	if _sprite == null:
		return
	var frames := SpriteSheet.frames(WALK_SPRITE_KEY)
	frames.add_animation("idle")
	frames.set_animation_loop("idle", false)
	var idle_tex := SpriteSheet.texture(IDLE_SPRITE_KEY)
	if idle_tex != null:
		frames.add_frame("idle", idle_tex)
	
	# has_art, not has_sprite. `has_sprite` has never existed on SpriteSheet -- the
	# method is has_art, and every other caller in the tree uses it. GDScript
	# resolves a static call at PARSE time, so this one typo did not degrade the
	# jump animation, it stopped player.gd compiling at all: no player node, no
	# landing, no coin pickup, no shooting. It reached main.
	if SpriteSheet.has_art(JUMP_SPRITE_KEY):
		var jump_frames := SpriteSheet.frames(JUMP_SPRITE_KEY)
		if jump_frames != null and jump_frames.has_animation("jump"):
			frames.add_animation("jump")
			frames.set_animation_loop("jump", false)
			frames.set_animation_speed("jump", 8.0)
			for i in range(jump_frames.get_frame_count("jump")):
				frames.add_frame("jump", jump_frames.get_frame_texture("jump", i))
	
	_sprite.sprite_frames = frames
	# Anchor derived from the registry, never a literal — see SpriteSheet.anchor_offset.
	_sprite.offset = SpriteSheet.anchor_offset(WALK_SPRITE_KEY, SpriteSheet.grounding_sink())
	_sprite.play("idle")

func _physics_process(delta: float) -> void:
	var input := {
		"left": Input.is_action_pressed("move_left"),
		"right": Input.is_action_pressed("move_right"),
		"jump_just_pressed": Input.is_action_just_pressed("jump"),
		"jump_held": Input.is_action_pressed("jump"),
		"sprint": Config.flag("input/space_is_sprint", true) and Input.is_action_pressed("sprint"),
	}
	var was_on_floor := is_on_floor()
	# CLIMBING RUNS INSTEAD OF THE MOTION MODEL, NOT INSIDE IT.
	#
	# PlayerMotion.compute_velocity is parity-locked: tools/golden/
	# gen_motion_fixtures.ts implements the same integration in TypeScript and
	# test_motion_parity.gd checks this port reproduces it tick for tick. A climb
	# state added inside that function would have to be added to the TS reference
	# too, and would put a ladder -- a level feature -- inside the model of how a
	# crow falls. So the ladder is handled here, around the call, and the feel
	# model never learns that ladders exist.
	if _climb(input, delta):
		move_and_slide()
		_update_animation()
		_update_shape(delta)
		return
	# The model says when a jump starts; nothing else can. Waiting for
	# `is_jumping` to rise missed every jump from the ground, because the model
	# clears that flag again in the same call while the crow is still on the
	# floor. Announced BEFORE the move, so the dust is left where the feet were.
	if PlayerMotion.compute_velocity(_state, input, was_on_floor, _tuning, delta):
		_on_jumped()
	velocity = Vector2(float(_state["vx"]), float(_state["vy"]))
	var fall_speed := velocity.y
	move_and_slide()
	_state["vx"] = velocity.x
	_state["vy"] = velocity.y

	if not was_on_floor and is_on_floor() \
			and fall_speed >= float(Config.fx("land_min_fall_speed", 220.0)):
		AudioManager.play_event("land")

	_update_footsteps(delta)

	if input["left"]:
		_facing = -1
	elif input["right"]:
		_facing = 1

	_update_animation()

	var on_floor := is_on_floor()
	if on_floor and not _was_on_floor:
		_land_squash()
	_was_on_floor = on_floor
	_update_shape(delta)

	_shoot_cooldown = maxf(0.0, _shoot_cooldown - delta)
	if Input.is_action_just_pressed("shoot") and _shoot_cooldown <= 0.0:
		_shoot()

func _update_animation() -> void:
	if _sprite == null:
		return
	_sprite.flip_h = _facing < 0
	if not is_on_floor():
		if _sprite.sprite_frames != null and _sprite.sprite_frames.has_animation("jump"):
			if _sprite.animation != "jump":
				_sprite.play("jump")
		elif _sprite.animation != "idle":
			_sprite.play("idle")
	elif absf(velocity.x) > WALK_SPEED_THRESHOLD:
		if _sprite.animation != "walk":
			_sprite.play("walk")
	elif _sprite.animation != "idle":
		_sprite.play("idle")

## The state's resting shape, from vertical velocity.
##
## Rise is tall and narrow, fall is the same idea softened, and apex is round --
## which is the whole trick: the crow visibly stops stretching for a moment at
## the top, and that moment is what reads as float. The threshold is the doc's
## own |vy| < 60.
func _update_shape(delta: float) -> void:
	if _sprite == null or _feel.is_empty():
		return
	var apex_vy := float(_feel.get("apexVy", 60.0))
	if is_on_floor():
		_shape_target = Vector2.ONE
	elif absf(velocity.y) < apex_vy:
		_shape_target = Vector2.ONE
	elif velocity.y < 0.0:
		_shape_target = Vector2(float(_feel.get("riseScaleX", 0.92)), float(_feel.get("riseScaleY", 1.12)))
	else:
		_shape_target = Vector2(float(_feel.get("fallScaleX", 0.95)), float(_feel.get("fallScaleY", 1.08)))

	# A landing tween owns the shape while it runs; easing underneath it would
	# fight it and flatten the overshoot into nothing.
	if _land_tween != null and _land_tween.is_running():
		return
	var rate: float = float(_feel.get("shapeLerp", 18.0)) * delta
	_shape = _shape.lerp(_shape_target, clampf(rate, 0.0, 1.0))
	_sprite.scale = _shape

## Squash, overshoot, settle -- the three beats §2.4 names, in its own timings.
func _land_squash() -> void:
	if _sprite == null or _feel.is_empty():
		return
	if _land_tween != null and _land_tween.is_valid():
		_land_tween.kill()
	var squash := Vector2(float(_feel.get("landSquashX", 1.18)), float(_feel.get("landSquashY", 0.82)))
	var overshoot := Vector2(float(_feel.get("landOvershootX", 0.96)), float(_feel.get("landOvershootY", 1.06)))
	var squash_s := float(_feel.get("landSquashMs", 80)) / 1000.0
	var settle_s := float(_feel.get("landSettleMs", 120)) / 1000.0
	_sprite.scale = squash
	_shape = squash
	_land_tween = create_tween()
	_land_tween.tween_property(_sprite, "scale", overshoot, squash_s).set_ease(Tween.EASE_OUT)
	_land_tween.tween_property(_sprite, "scale", Vector2.ONE, settle_s).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	_land_tween.tween_callback(func(): _shape = Vector2.ONE)

## One step per STEP_DISTANCE of ground covered.
##
## The crow used to move in silence, which is why the world felt like a diorama
## rather than a place: nothing acknowledged the child's own input between the
## jump and the landing. The travel counter resets in the air so stepping off a
## ledge and back on does not fire a step it has not earned.
func _update_footsteps(delta: float) -> void:
	if not is_on_floor() or absf(velocity.x) <= WALK_SPEED_THRESHOLD:
		_step_travel = 0.0
		return
	_step_travel += absf(velocity.x) * delta
	if _step_travel < STEP_DISTANCE:
		return
	_step_travel = 0.0
	AudioManager.play_event("step")


func _on_jumped() -> void:
	AudioManager.play_event("jump")
	var dust := ThemeManager.get_color_value("dust")
	dust.a = Config.fx("dust_alpha", 0.8)
	DopamineFX.burst(get_parent(), global_position + Vector2(0, -4), dust, int(Config.fx("burst/jump_dust", 8)))

func _shoot() -> void:
	_shoot_cooldown = _laser_cooldown
	var proj := PROJECTILE_SCENE.instantiate()
	proj.global_position = global_position + Vector2(_facing * 20.0, -40.0)
	proj.setup(_facing, _laser_speed)
	get_parent().add_child(proj)
	AudioManager.play_event("shoot")
	# Muzzle screen-flash (GameScene.ts shoot feedback) — color from theme.
	var game := _find_game()
	if game != null:
		var muzzle := ThemeManager.get_color_value("muzzle")
		muzzle.a = Config.fx("muzzle_flash_alpha", 0.25)
		game.flash_screen(muzzle, Config.fx("muzzle_flash_duration", 0.05))

## Hold the crow on the frame it is showing, or let it move again.
##
## The crow's half of the hitstop (BRAND 9.3). The Game holds it for exactly as
## long as a DeathBeat has the world -- physics is already off then, so no input
## is being taken that this could eat -- and without it the crow went on running
## on the spot under the beat that says "the world freezes".
func hold_pose(held: bool) -> void:
	if held == _pose_held:
		return
	_pose_held = held
	if held:
		_pose_was_playing = _sprite.is_playing()
		_sprite.pause()
	elif _pose_was_playing:
		_sprite.play()

func _find_game() -> Node:
	var n := get_parent()
	while n != null:
		if n.has_method("flash_screen"):
			return n
		n = n.get_parent()
	return null

## Test/feel hooks ----------------------------------------------------------
func get_motion_state() -> Dictionary:
	return _state

