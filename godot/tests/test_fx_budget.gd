extends TestCase
## What an effect is allowed to cost.
##
## A burst is a GPUParticles2D and a material. On the web a particle material's
## shader is linked on the main thread the first time it is used and again every
## time it comes back after its last user was freed, so "a new material per
## burst" was a frozen frame on the first coin and on every shot fired after a
## pause. These pin the two things that stop that: the material is one object
## for the whole session, and the number of emitters alive at once has a
## ceiling. Neither can be seen in a screenshot, which is why they are here.

const PROJECTILE_SCENE := preload("res://scenes/Projectile.tscn")

func _host() -> Node2D:
	var host := Node2D.new()
	Engine.get_main_loop().root.add_child(host)
	return host

func _emitters(host: Node) -> Array[GPUParticles2D]:
	var found: Array[GPUParticles2D] = []
	for child in host.find_children("*", "GPUParticles2D", true, false):
		if not child.is_queued_for_deletion():
			found.append(child as GPUParticles2D)
	return found

func test_every_burst_shares_one_material_and_carries_its_own_tint() -> void:
	var host := _host()
	var coin := ThemeManager.get_color_value("coin")
	var dust := ThemeManager.get_color_value("dust")
	DopamineFX.burst(host, Vector2.ZERO, coin, 20)
	DopamineFX.burst(host, Vector2.ZERO, dust, 8)
	var emitters := _emitters(host)
	assert_eq(emitters.size(), 2, "two bursts, two emitters")
	assert_true(emitters[0].process_material == emitters[1].process_material,
		"both drawn with the same material object")
	assert_true(emitters[0].process_material == DopamineFX.burst_material(),
		"which is the one kept for the session")
	assert_eq(emitters[0].modulate, coin, "the first is tinted by its own emitter")
	assert_eq(emitters[1].modulate, dust, "and so is the second")
	assert_eq((DopamineFX.burst_material() as ParticleProcessMaterial).color, Color.WHITE,
		"so the shared material itself stays white")
	assert_eq(emitters[0].amount, 20, "each keeps its own particle count")
	assert_eq(emitters[1].amount, 8, "whatever the other asked for")
	host.free()

## The material has to outlive every emitter that used it, or the shader goes
## with it and the next burst pays for it again.
func test_the_burst_material_survives_its_last_emitter() -> void:
	var host := _host()
	DopamineFX.burst(host, Vector2.ZERO, Color.WHITE, 4)
	var before: int = DopamineFX.burst_material().get_instance_id()
	host.free()
	var again := _host()
	DopamineFX.burst(again, Vector2.ZERO, Color.WHITE, 4)
	assert_eq(_emitters(again)[0].process_material.get_instance_id(), before,
		"a burst after every emitter is gone reuses the same material")
	again.free()

func test_live_bursts_never_pass_the_ceiling() -> void:
	var host := _host()
	var cap := int(Config.fx("burst/max_live", 0))
	assert_true(cap >= 3, "the ceiling leaves room for a completion's three bursts")
	var worst := 0
	for i in 100:
		DopamineFX.burst(host, Vector2.ZERO, Color.WHITE, 4)
		worst = maxi(worst, _emitters(host).size())
	assert_eq(worst, cap, "a hundred bursts in one frame leave exactly the ceiling alive")
	host.free()

func test_laser_trails_share_a_material_per_direction() -> void:
	var host := _host()
	var shots: Array[Node] = []
	for dir in [1, 1, -1]:
		var shot := PROJECTILE_SCENE.instantiate()
		shot.setup(dir, 400.0)
		host.add_child(shot)
		shots.append(shot)
	var trails := _emitters(host)
	assert_eq(trails.size(), 3, "one trail per beam")
	assert_true(trails[0].process_material == trails[1].process_material,
		"two beams going the same way share a material")
	assert_true(trails[0].process_material != trails[2].process_material,
		"a beam going the other way streams the other way")
	assert_almost_eq(trails[0].modulate.a, float(Config.fx("laser_alpha", 0.0)), 0.001,
		"and the laser's tint is the emitter's own")
	host.free()
