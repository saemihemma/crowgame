extends Area2D
## Projectile (laser) — Godot port of Projectile.ts. Travels horizontally at
## combat_tuning.laser_speed, expires after crossing the screen, and kills the
## first enemy it overlaps. Detects enemies via collision mask (enemy layer 4).

var _speed := 400.0
var _dir := 1
var _life := 2.0

func setup(dir: int, speed: float) -> void:
	_dir = dir
	_speed = speed
	# Lifetime ~ time to cross the viewport (GAME_WIDTH / speed seconds).
	_life = 960.0 / maxf(1.0, speed)

## NEVER DRAWN BETWEEN TICKS, whatever it is parented to, because of the trail.
##
## The trail's particles are in world coordinates (local_coords = false). The
## renderer places them by undoing the emitter's transform as of the last tick,
## and then draws the emitter where interpolation says it is this frame, so
## under an interpolated beam every particle already in the air is dragged
## along by the difference: measured at 120 fps, the whole trail shuddering
## back and forth by half a tick of the beam's travel (3.3 px at laser_speed
## 400) on every frame. Stepping the beam on the tick, as it always has, costs
## nothing anyone can see on something that crosses the screen in two seconds.
func _init() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF

func _ready() -> void:
	body_entered.connect(_on_body_entered)
	area_entered.connect(_on_area_entered)
	_add_trail()

## Continuous trail behind the beam (Projectile.ts spawns trail dots every 30ms;
## here a single GPUParticles2D emitter rides along — Godot-native equivalent).
func _add_trail() -> void:
	var p := GPUParticles2D.new()
	p.amount = 16
	p.lifetime = 0.25
	p.local_coords = false
	# Shared and never freed, so a shot fired after the last beam expired does
	# not rebuild the particle shader (DopamineFX.burst_material has the story).
	# The colour is this emitter's own tint rather than the material's.
	p.process_material = DopamineFX.trail_material(_dir)
	var laser := ThemeManager.get_color_value("laser")
	laser.a = Config.fx("laser_alpha", 0.8)
	p.modulate = laser
	add_child(p)

func _physics_process(delta: float) -> void:
	position.x += _dir * _speed * delta
	_life -= delta
	if _life <= 0.0:
		queue_free()

func _on_body_entered(body: Node) -> void:
	_try_hit(body)

func _on_area_entered(area: Area2D) -> void:
	_try_hit(area.get_parent())

func _try_hit(node: Node) -> void:
	if node != null and node.is_in_group("enemy") and node.has_method("kill"):
		node.kill()
		queue_free()
