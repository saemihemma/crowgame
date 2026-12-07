extends RefCounted
class_name DopamineFX
## Kid-friendly juice (port of DopamineFX) implemented with Godot-native nodes
## (GPUParticles2D + Tween) rather than transliterated Phaser tweens — Tier-2:
## reproduce the feel, optimized for Godot.

## ONE MATERIAL PER EFFECT, ALIVE FOR THE WHOLE SESSION.
##
## Every burst and every laser trail used to build its own
## ParticleProcessMaterial and free it with the emitter. The engine compiles a
## particle material's shader on first use and throws it away when the last
## material using it goes, and on the web a shader link is synchronous on the
## main thread: the reviewers measured the first coin burst and the first shot
## at two links and about three quarters of a second each, and then one more
## link on every shot fired after the previous beam had expired, for ever.
##
## So the material is built once and never released, and what differed per call
## -- the colour -- is the emitter's own modulate. A particle's colour is the
## material colour times the node's modulate, so white times the tint is the
## same picture as the tint baked into a private material.
static var _burst_material: ParticleProcessMaterial
static var _trail_materials: Dictionary = {}
## Burst emitters still alive, oldest first. See _make_room.
static var _live_bursts: Array[GPUParticles2D] = []

static func burst_material() -> ParticleProcessMaterial:
	if _burst_material == null:
		var mat := ParticleProcessMaterial.new()
		mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		mat.emission_sphere_radius = 6.0
		mat.direction = Vector3(0, -1, 0)
		mat.spread = 180.0
		mat.initial_velocity_min = 60.0
		mat.initial_velocity_max = 160.0
		mat.gravity = Vector3(0, 400, 0)
		mat.scale_min = 1.0
		mat.scale_max = 2.5
		_burst_material = mat
	return _burst_material

## The laser's trail, streaming away behind a beam travelling in `dir` (1 or -1).
## Two materials, one per direction, and one shader between them: the direction
## is a parameter, not a different program.
static func trail_material(dir: int) -> ParticleProcessMaterial:
	if not _trail_materials.has(dir):
		var mat := ParticleProcessMaterial.new()
		mat.direction = Vector3(-dir, 0, 0)
		mat.spread = 12.0
		mat.initial_velocity_min = 20.0
		mat.initial_velocity_max = 60.0
		mat.gravity = Vector3.ZERO
		mat.scale_min = 1.0
		mat.scale_max = 2.0
		_trail_materials[dir] = mat
	return _trail_materials[dir]

## Hitstop, on the VICTIM only (BRAND 9.3): hold `sprite` on the frame it was hit
## on for `seconds`, then run `then` -- the pop, the burst, the fade.
##
## Deliberately not Engine.time_scale. Slowing the clock would hold the crow and
## swallow whatever the child pressed in those frames, would stall every tween
## on screen, and would outlive a scene change if anything interrupted it. Here
## only the thing that was hit stops; the tween belongs to the victim, so it
## waits with it when the world is held for a board and dies with it if the
## level is torn down.
static func hitstop(victim: Node, sprite: Node, seconds: float, then: Callable) -> void:
	if seconds <= 0.0 or not victim.is_inside_tree():
		then.call()
		return
	if sprite is AnimatedSprite2D:
		(sprite as AnimatedSprite2D).pause()
	var tw := victim.create_tween()
	tw.tween_interval(seconds)
	tw.tween_callback(then)

## How long a defeated enemy is held before it pops, from fx_tuning.
static func enemy_hitstop_seconds() -> float:
	return maxf(0.0, float(Config.fx("hitstop/enemy_defeat_ms", 60.0)) / 1000.0)

## A short burst of colored particles at a world position (e.g. coin pickup).
static func burst(parent: Node, pos: Vector2, color: Color = Color.WHITE, amount := 14) -> void:
	if parent == null or not parent.is_inside_tree():
		return
	var p := GPUParticles2D.new()
	# Effects are animated per rendered frame, wherever they are parented.
	p.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	p.position = pos
	p.amount = amount
	p.one_shot = true
	p.explosiveness = 1.0
	p.lifetime = 0.5
	p.emitting = true
	p.process_material = burst_material()
	p.modulate = color
	_make_room()
	parent.add_child(p)
	_live_bursts.append(p)
	# Free after the burst finishes.
	parent.get_tree().create_timer(p.lifetime + 0.2).timeout.connect(p.queue_free, CONNECT_ONE_SHOT)

## A hard ceiling on bursts alive at once (fx_tuning burst/max_live).
##
## Nothing in normal play comes near it -- a completion is three, a freed owl
## with a full chain is a handful -- so it changes no picture a child has seen.
## It is there so that whatever does one day fire bursts in a loop costs a fixed
## number of emitters rather than however many it asked for: the oldest, which
## is the one nearest its end, makes way for the newest.
static func _make_room() -> void:
	var alive: Array[GPUParticles2D] = []
	for emitter in _live_bursts:
		if is_instance_valid(emitter) and not emitter.is_queued_for_deletion():
			alive.append(emitter)
	_live_bursts = alive
	var cap := maxi(1, int(Config.fx("burst/max_live", 12)))
	while _live_bursts.size() >= cap:
		var oldest: GPUParticles2D = _live_bursts.pop_front()
		oldest.queue_free()

## Pay for both particle shaders now, behind the loading bar.
##
## Keeping the materials alive stops the shader being rebuilt; it does not stop
## it being built the first time, and the first time was the first coin a child
## ever picked up. One particle of each effect, drawn once at an alpha nobody
## can see, moves that cost to the title screen where a long frame is a loading
## bar pausing rather than a game freezing. It has to be DRAWN to count: the
## engine does not process particles for an emitter that is not on screen.
static func warm(host: Node) -> void:
	if host == null or not host.is_inside_tree():
		return
	var faint := Color.WHITE
	faint.a = float(Config.fx("burst/warm_alpha", 0.01))
	var centre: Vector2 = host.get_viewport().get_visible_rect().size * 0.5
	burst(host, centre, faint, 1)
	for dir: int in [1, -1]:
		var trail := GPUParticles2D.new()
		trail.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		trail.position = centre
		trail.amount = 1
		trail.process_material = trail_material(dir)
		trail.modulate = faint
		host.add_child(trail)
		host.get_tree().create_timer(trail.lifetime).timeout.connect(trail.queue_free, CONNECT_ONE_SHOT)

## A celebratory "number fly-up" label (e.g. "+2") at a world position.
static func number_fly_up(parent: Node, pos: Vector2, text: String, color: Color = Color.WHITE) -> void:
	if parent == null or not parent.is_inside_tree():
		return
	var l := Label.new()
	l.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	l.text = text
	l.position = pos
	l.add_theme_font_size_override("font_size", 28)
	l.add_theme_color_override("font_color", color)
	l.add_theme_color_override("font_shadow_color", Color.BLACK)
	parent.add_child(l)
	var tw := l.create_tween().set_parallel(true)
	tw.tween_property(l, "position:y", pos.y - 36.0, 0.6).set_trans(Tween.TRANS_QUAD)
	tw.tween_property(l, "modulate:a", 0.0, 0.6)
	tw.chain().tween_callback(l.queue_free)
