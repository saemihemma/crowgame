extends TestCase
## Nothing a player has to read or press may fall off the screen.
##
## This exists because it did. `stretch/aspect=expand` guarantees the viewport is
## never SMALLER than the base 960x540 - which is true, and which is why nobody
## checked the other half: expand grows the roomier axis and leaves the other at
## the base, so on any display at 16:9 or wider the viewport is exactly 540 tall.
## Every menu here is a centred column of Gate-B3 rows (88px floor) under a large
## title, and those columns are taller than that. The pause menu lost its Quit
## row, the main menu lost the top of HÖRMANN and its last button, and the game
## shipped that way, because the one device it was played on daily is an iPad -
## 4:3, 720 tall, room to spare.
##
## The gate is the tightest viewport, not the comfortable one.

## 960x540 is the floor in both axes and cannot be undercut; the others are the
## real shapes that reach it from different directions.
const VIEWPORTS := [
	{"name": "16:9 desktop", "size": Vector2(960, 540)},
	{"name": "21:9 ultrawide", "size": Vector2(1290, 540)},
	{"name": "iPad 4:3 landscape", "size": Vector2(960, 720)},
]

## Screens made of a fixed, known column. A list that GROWS with content is a
## different contract and lives in test_scrolling_lists.gd: login and level
## select scroll, because a family can add children and a registry can add
## worlds, and shrinking a list to fit is the wrong answer to that.
## `boot` is here for two reasons. Its column carries a 96px wordmark, so it is a
## fit case like the others — and mounting it is the only headless thing that
## loads boot.gd at all. A parse error in it used to reach a browser before
## anything noticed, because no test had ever instantiated the title screen.
## `cloud_panel` used to be the third. Its scene is gone -- signing in IS the
## login screen now, so there is no separate enrolment surface -- and `login` is
## deliberately NOT its replacement: it scrolls, for the reason stated two
## paragraphs up, and is covered by test_scrolling_lists.gd instead.
const ROUTES := ["boot", "main_menu"]

const PAUSE_SCENE := preload("res://scenes/Pause.tscn")


func _fitters(node: Node, out: Array) -> Array:
	if node is FitBox:
		out.append(node)
	for child in node.get_children():
		_fitters(child, out)
	return out


## Mount a screen, lay every fitter in it out against `view`, and report the
## worst overflow in pixels. Zero means everything is on screen.
func _worst_overflow(root: Node, view: Vector2) -> Dictionary:
	var fitters: Array = _fitters(root, [])
	if fitters.is_empty():
		return {"overflow": -1.0, "where": "no FitBox", "scale": 1.0}
	var worst := 0.0
	var where := ""
	var tightest := 1.0
	for fitter: FitBox in fitters:
		fitter.fit_for(view)
		var rect := fitter.card_rect()
		var over := maxf(
			maxf(-rect.position.x, -rect.position.y),
			maxf(rect.end.x - view.x, rect.end.y - view.y))
		tightest = minf(tightest, fitter.fit_scale())
		if over > worst:
			worst = over
			where = str(rect.position) + ".." + str(rect.end)
	return {"overflow": worst, "where": where, "scale": tightest}


## Headless, the main menu draws its shortest possible column: no save, no
## profile, not the web build, so PLAY is the only row. That column fits 540
## with room to spare, which means asserting on it as-mounted proves nothing -
## it passed with the fitter deliberately returning 1.0 for everything.
##
## So the menu is GROWN first. Every row this screen can show is conditional on
## player state, and the shape that reached the owner had all of them; adding
## rows until the column is taller than any viewport tests the mechanism rather
## than today's state.
const GROWN_ROWS := 6

func test_menu_screens_fit_the_tightest_viewport() -> void:
	for route in ROUTES:
		var path := SceneRouter.path_of(String(route))
		assert_true(path != "", "route '%s' resolves to a scene" % route)
		if path == "":
			continue
		var root: Node = (load(path) as PackedScene).instantiate()
		Engine.get_main_loop().root.add_child(root)

		var fitters: Array = _fitters(root, [])
		assert_true(fitters.size() > 0,
			"'%s' has no FitBox — its content is centred, so it is cut when it outgrows the viewport" % route)

		for fitter: FitBox in fitters:
			var card := fitter.get_child(0) as Control
			if card == null:
				continue
			for i in GROWN_ROWS:
				card.add_child(BrandButton.make("row", BrandButton.Role.SECONDARY, Callable()))

		for viewport in VIEWPORTS:
			var result := _worst_overflow(root, viewport["size"])
			assert_true(float(result["overflow"]) == 0.0,
				"[%s @ %s] the menu overflows by %.0fpx (%s)"
					% [route, str(viewport["size"]), float(result["overflow"]), result["where"]])
			assert_true(float(result["scale"]) < 1.0,
				"[%s @ %s] a column of %d extra rows was not scaled at all — the fitter is not doing anything"
					% [route, str(viewport["size"]), GROWN_ROWS])
		root.queue_free()


## The pause card is not a route - it is instantiated over a running level - so
## it needs its own mount. It is also the screen the owner actually caught: five
## rows and a 44px title is 596 tall against a 540 viewport.
func test_the_pause_card_fits_the_tightest_viewport() -> void:
	var pause: CanvasLayer = PAUSE_SCENE.instantiate()
	Engine.get_main_loop().root.add_child(pause)
	for viewport in VIEWPORTS:
		var result := _worst_overflow(pause, viewport["size"])
		assert_true(float(result["overflow"]) == 0.0,
			"[pause @ %s] the pause card overflows by %.0fpx (%s)"
				% [str(viewport["size"]), float(result["overflow"]), result["where"]])
	pause.queue_free()


## The locked-door card is the one overlay a child will meet by accident, over
## and over, and it is the tallest thing the FX layer ever mounts: a 112px owl, a
## pip row, an 80px numeral and a line of text. It also renders in no test that
## looks at a screen, which is exactly the shape of the boot.gd bug - a Control
## nobody had ever instantiated, broken in a browser and green here.
func test_the_locked_door_card_fits_the_tightest_viewport() -> void:
	var layer := CanvasLayer.new()
	Engine.get_main_loop().root.add_child(layer)
	# Eight owls, none freed: the widest pip row the card will draw.
	LockedDoorCard.present(layer, 0, LockedDoorCard.PIPS_MAX)
	var fitters: Array = _fitters(layer, [])
	assert_true(fitters.size() == 1,
		"the card mounts through exactly one FitBox (got %d)" % fitters.size())
	for viewport in VIEWPORTS:
		var result := _worst_overflow(layer, viewport["size"])
		assert_true(float(result["overflow"]) == 0.0,
			"[locked door @ %s] the card overflows by %.0fpx (%s)"
				% [str(viewport["size"]), float(result["overflow"]), result["where"]])
	layer.queue_free()


## The completion screen is the biggest moment in the game and, until it had a
## script of its own, the one full-screen surface no test had ever mounted: a
## 62px title, two medals and two Gate-B3 rows is 500 of the 540 a 16:9 display
## leaves.
func test_the_completion_screen_fits_the_tightest_viewport() -> void:
	var host := Node.new()
	Engine.get_main_loop().root.add_child(host)
	var screen := CompletionScreen.present(host, 110)
	var fitters: Array = _fitters(screen, [])
	assert_true(fitters.size() == 1,
		"the celebration mounts through exactly one FitBox (got %d)" % fitters.size())
	for viewport in VIEWPORTS:
		var result := _worst_overflow(screen, viewport["size"])
		assert_true(float(result["overflow"]) == 0.0,
			"[completion @ %s] the celebration overflows by %.0fpx (%s)"
				% [str(viewport["size"]), float(result["overflow"]), result["where"]])
	host.queue_free()


## The bursts sit over the medals on every screen, not only the base one.
##
## They were placed at 330, 480 and 630 across and 160 down: right on a 960x540
## viewport and nowhere else, since `expand` makes a wider or a taller one and
## the column they decorate is centred in it.
func test_the_completion_bursts_are_centred_on_the_screen() -> void:
	var base := CompletionScreen.burst_positions(Vector2(960, 540))
	assert_eq(base, [Vector2(330, 160), Vector2(480, 160), Vector2(630, 160)] as Array[Vector2],
		"at 960x540 they are exactly where they have always been")
	for viewport in VIEWPORTS:
		var view: Vector2 = viewport["size"]
		var spots := CompletionScreen.burst_positions(view)
		var mean := Vector2.ZERO
		for spot in spots:
			mean += spot / float(spots.size())
		assert_almost_eq(mean.x, view.x * 0.5, 0.01,
			"[%s] the row of bursts is centred across the screen" % viewport["name"])
		assert_almost_eq(view.y * 0.5 - mean.y, 540.0 * 0.5 - 160.0, 0.01,
			"[%s] and as far above the middle as it is at 540 tall" % viewport["name"])


## Showing an owl beside a number must not cost a node.
##
## `OwlRing.new()._load_icon()` built a Control to call one method on it and
## dropped it: not in the tree, not freed, one per maths board with an owl in
## its header and one per completion screen, for the life of the session.
func test_showing_the_owl_icon_leaves_no_orphan_node() -> void:
	var before := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	assert_true(OwlRing.load_icon() != null, "the owl icon loads without an OwlRing")
	var host := Node.new()
	Engine.get_main_loop().root.add_child(host)
	CompletionScreen.present(host, 3)
	host.free()
	assert_eq(int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)), before,
		"and neither it nor a whole completion screen leaves a node behind")


## And prove the arithmetic itself, at sizes the project does not ship - the same
## reason SpriteSheet.compute_anchor_offset is tested apart from the registry. A
## fitter that returned 1.0 for everything would pass every assertion above on a
## screen that happens to fit today.
func test_the_fit_arithmetic() -> void:
	var view := Vector2(960, 540)
	var room := view - Vector2(FitBox.MARGIN, FitBox.MARGIN) * 2.0

	assert_eq(FitBox.scale_for(Vector2(100, 100), view), 1.0,
		"a card that fits is never scaled")
	assert_eq(FitBox.scale_for(room, view), 1.0,
		"a card exactly filling the room inside the margin is not scaled")
	assert_true(is_equal_approx(FitBox.scale_for(Vector2(room.x, room.y * 2.0), view), 0.5),
		"a card twice as tall as the room halves")
	assert_true(is_equal_approx(FitBox.scale_for(Vector2(room.x * 4.0, room.y), view), 0.25),
		"the tighter axis decides")
	assert_eq(FitBox.scale_for(Vector2.ZERO, view), 1.0,
		"a card with no size does not divide by zero")

	# The shape that shipped: the pause card, roughly, against the viewport a
	# 16:9 display gives it.
	var pause_card := Vector2(352, 596)
	assert_true(FitBox.scale_for(pause_card, view) < 1.0,
		"the pause card does not fit 960x540 unscaled - if this ever passes, the card shrank")


# --- the plumbing, not the arithmetic ---------------------------------------
#
# Every test above calls fitter.fit_for(view) BY HAND. That proves FitBox can do
# the sum. It cannot prove the sum is ever performed on a real screen -- that the
# fitter is actually handed the viewport's size at runtime -- and those are two
# different failures with the same symptom: a card that is not where it should
# be. A playtester reported the pause menu being off-centre while every test in
# this file was green.
#
# So this one mounts the screen, lets it lay itself out, and touches nothing.

## How far off-centre a card may sit before it reads as a mistake. One pixel of
## rounding is fine; anything a child would notice is not.
const CENTRE_SLACK := 2.0

func _mounted(path: String) -> Node:
	var root: Node = (load(path) as PackedScene).instantiate()
	Engine.get_main_loop().root.add_child(root)
	return root

func test_the_pause_card_centres_itself_with_nobody_helping() -> void:
	var pause := _mounted(SceneRouter.path_of("pause") if SceneRouter.path_of("pause") != "" else "res://scenes/Pause.tscn")
	# Two frames: one for the tree to size the Controls, one for the deferred
	# _fit FitBox schedules in _ready.
	for i in 4:
		await Engine.get_main_loop().process_frame

	var fitters: Array = _fitters(pause, [])
	assert_true(fitters.size() == 1, "the pause overlay has exactly one fitter (got %d)" % fitters.size())
	if fitters.is_empty():
		pause.queue_free()
		return

	var fitter: FitBox = fitters[0]
	var view := Vector2(Engine.get_main_loop().root.size)
	assert_true(fitter.size.x > 0.0 and fitter.size.y > 0.0,
		"the fitter has a size to centre inside -- got %s, which means nothing " % str(fitter.size)
		+ "ever told it how big the screen is")

	var rect := fitter.card_rect()
	var left := rect.position.x
	var right := fitter.size.x - rect.end.x
	var top := rect.position.y
	var bottom := fitter.size.y - rect.end.y
	assert_true(absf(left - right) <= CENTRE_SLACK,
		"the card is centred horizontally: %.1fpx of room on the left, %.1f on the right" % [left, right])
	assert_true(absf(top - bottom) <= CENTRE_SLACK,
		"and vertically: %.1fpx above, %.1f below" % [top, bottom])
	pause.queue_free()


## EVERY ROW IN A COLUMN AGREES, or the column reads as misaligned.
##
## This is the bug the test above could not see. The pause card was centred
## correctly and one row inside it was not: the language row was set to
## HORIZONTAL_ALIGNMENT_LEFT with 52px of left content margin so its label
## cleared the flag. Four rows agreeing and one disagreeing is precisely what a
## centring mistake looks like from the sofa, and it was reported as one.
func test_every_row_in_the_pause_card_is_aligned_the_same_way() -> void:
	var pause := _mounted("res://scenes/Pause.tscn")
	await Engine.get_main_loop().process_frame

	var rows: Array = []
	_buttons(pause, rows)
	assert_true(rows.size() >= 4, "the pause card has its rows (%d)" % rows.size())

	var alignments := {}
	for row: Button in rows:
		alignments[int(row.alignment)] = true
	assert_eq(alignments.size(), 1,
		"every row is aligned the same way -- found %d different alignments, which " % alignments.size()
		+ "is a column that reads as off-centre even when the card is not")

	# And no row is indented past the others by a stylebox margin, which is the
	# other half of the same defect: alignment agreeing while the text does not.
	var margins := {}
	for row: Button in rows:
		var box: StyleBox = row.get_theme_stylebox("normal")
		margins[snappedf(box.content_margin_left if box != null else 0.0, 0.5)] = true
	assert_eq(margins.size(), 1,
		"and every row starts its text at the same inset (%s)" % str(margins.keys()))
	pause.queue_free()

func _buttons(node: Node, out: Array) -> void:
	if node is BrandButton:
		out.append(node)
	for child in node.get_children():
		_buttons(child, out)


## EVERY LOGIN SUB-STATE IS ON SCREEN.
##
## The login screen is two contracts in one scene and it used to apply the wrong
## one to four of its five states. The profile list GROWS with the family, so it
## scrolls and is tested next door in test_scrolling_lists.gd. The other four are
## fixed columns -- a title, two or three fields, two buttons -- and every one of
## them was in that same scroller, where content that does not fit is not shrunk,
## it is simply GONE until you find the wheel.
##
## What was gone, at 960x540, was the Create button on the first screen a new
## player ever sees: the form asked four questions under a title and above two
## buttons, and its last row sat below the fold with nothing on screen to say so.
## A parent setting the game up for a seven-year-old was left with a form and no
## visible way to submit it. Fitted instead of scrolled, the last button is
## always on screen whatever the viewport.
##
## WHY THERE IS NO "AND WITHOUT SHRINKING" ASSERTION HERE, which is the one you
## would want -- fitting by scaling to 0.8 takes an 88px button below the tap
## floor a seven-year-old needs. It cannot be asserted in this process:
## test_headless_text_is_not_a_layout_oracle below measures the built-in font
## reporting a line height of THREE TIMES the point size, so every label in these
## columns is ~2.3x taller here than in a browser and any scale floor would be
## gating on fiction. The real check on how much these columns shrink is the
## screenshot tour (godot/tools/web_screens.mjs), which renders the actual font.
func test_every_login_step_is_on_screen() -> void:
	var scene: PackedScene = load(SceneRouter.path_of("login"))
	# Named the way the sub-state is named in login.gd, so a failure says which
	# screen to go and look at.
	var steps := {
		"new player (name)": func(n): n._show_new_player(),
		"new player (PIN)": func(n): n._show_pick_pin(),
		"sign in": func(n): n._show_sign_in(),
		"PIN entry": func(n): n._show_pin_entry("Hormann"),
	}
	for label in steps:
		var root: Node = scene.instantiate()
		Engine.get_main_loop().root.add_child(root)
		(steps[label] as Callable).call(root)
		var fitters: Array = _fitters(root, [])
		assert_true(fitters.size() == 1,
			"login step '%s' is fitted, not scrolled: exactly one FitBox (got %d)"
				% [label, fitters.size()])
		if fitters.size() == 1:
			for viewport in VIEWPORTS:
				var result := _worst_overflow(root, viewport["size"])
				assert_true(float(result["overflow"]) == 0.0,
					"[login '%s' @ %s] overflows by %.0fpx (%s)"
						% [label, str(viewport["size"]), float(result["overflow"]), result["where"]])
		root.queue_free()


## The reason the test above stops where it does, stated as a measurement rather
## than a comment, so it cannot quietly stop being true.
##
## Godot's built-in font, in this headless process, reports get_height(n) == 3n.
## A real one is nearer 1.3n. So every Label in every column measured here is
## more than twice as tall as the one a child sees, and a "does it fit without
## shrinking" gate would fail screens that are fine and pass none that are not.
##
## If this assertion ever goes red, the metrics have become trustworthy: put the
## scale floor back into the login and menu fit tests, where it belongs.
func test_headless_text_is_not_a_layout_oracle() -> void:
	var probe := Label.new()
	Engine.get_main_loop().root.add_child(probe)
	var size := probe.get_theme_font_size("font_size")
	var ratio := probe.get_theme_font("font").get_height(size) / float(size)
	assert_true(ratio > 2.0,
		"headless line height is %.2fx the point size, not the ~3x this suite assumes; text-height assertions are trustworthy again"
			% ratio)
	probe.queue_free()


## NOTHING ON THE MAIN MENU IS PINNED TO A SCREEN EDGE THAT THE COLUMN NOW USES.
##
## The trophy shelf was: a badge row anchored to the bottom of the viewport, on
## the reasoning that the bottom band was empty. It was, until this menu became a
## FITTED column that uses the whole height -- after which the badges drew
## straight through the last button, a sprout and the word "Counting" sitting on
## top of "How is my child doing?".
##
## The fix is not a margin, because a margin is a guess about how tall the column
## will be next time a row is added to it. The shelf is IN the column, so FitBox
## measures it with everything else and it cannot overlap by construction. This
## asserts that structure rather than today's pixels.
func test_the_trophy_shelf_is_measured_with_the_menu_not_pinned_beside_it() -> void:
	# A child who has earned a badge, so there is a shelf at all. Headless, the
	# learner starts with no attempts anywhere and the shelf builds nothing --
	# which is exactly the state this bug hid behind.
	var before := LearnerStateManager.get_snapshot().duplicate(true)
	var seeded := LearnerStateManager.get_snapshot().duplicate(true)
	var tiers: Array = (DataManager.get_dict("MATH_TUNING").get("trophies", {}) as Dictionary) \
		.get("tierSteps", [])
	assert_true(not tiers.is_empty(), "the trophy tiers are configured")
	var domain := String(MathDomains.ALL[0])
	# Edited, not replaced: the progress record carries more fields than the shelf
	# reads (winsAtCurrentStep among them) and the manager rebuilds its summary
	# from all of them.
	var progress: Dictionary = seeded["curriculumProgress"][domain]
	progress["currentStep"] = int(tiers[0])
	progress["highestStep"] = int(tiers[0])
	progress["totalAttempts"] = 12
	LearnerStateManager.replace_snapshot(seeded)

	var scene: PackedScene = load(SceneRouter.path_of("main_menu"))
	var root: Node = scene.instantiate()
	Engine.get_main_loop().root.add_child(root)

	var badges: Array = []
	_badge_rows(root, badges)
	assert_true(badges.size() >= 1,
		"a child at step %d has earned a badge to place" % int(tiers[0]))
	for badge: Node in badges:
		var inside := false
		var walk: Node = badge
		while walk != null:
			if walk is FitBox:
				inside = true
				break
			walk = walk.get_parent()
		assert_true(inside,
			"the trophy shelf sits inside the fitted column, where FitBox measures it")

	# And the whole menu, badges included, is still on the tightest screen.
	for viewport in VIEWPORTS:
		var result := _worst_overflow(root, viewport["size"])
		assert_true(float(result["overflow"]) == 0.0,
			"[main menu with badges @ %s] overflows by %.0fpx (%s)"
				% [str(viewport["size"]), float(result["overflow"]), result["where"]])

	root.queue_free()
	LearnerStateManager.replace_snapshot(before)

func _badge_rows(node: Node, out: Array) -> void:
	for child in node.get_children():
		if child is TrophyBadge:
			out.append(child)
		_badge_rows(child, out)


## ONE WAY TO START PLAYING, AND EVERY ROW THE SAME WIDTH.
##
## Both halves are owner rulings and both had been got wrong once. The menu
## carried PLAY *and* "Choose a world", which are two buttons for the same thing
## -- the complaint that produced the first fix, applied again to the fix. And
## `custom_minimum_size` is a floor rather than a width, so the longest label on
## the screen made its own button visibly wider than the rest, which reads as a
## mistake rather than as a list.
func test_the_menu_offers_one_way_in_and_rows_of_one_width() -> void:
	var scene: PackedScene = load(SceneRouter.path_of("main_menu"))
	var root: Node = scene.instantiate()
	Engine.get_main_loop().root.add_child(root)

	var rows: Array = []
	_menu_rows(root, rows)
	assert_true(rows.size() >= 1, "the menu has rows")

	var primaries := 0
	for row: BrandButton in rows:
		assert_eq(row.custom_minimum_size.x, root.ROW_WIDTH,
			"every row asks for the same width ('%s' asks for %.0f)"
				% [row.text, row.custom_minimum_size.x])
		if row.role == BrandButton.Role.PRIMARY:
			primaries += 1
	assert_eq(primaries, 1, "exactly one row is the thing you are meant to press")
	root.queue_free()


## The shrink itself, on labels rather than on today's font metrics.
##
## Asserted through the function and not through a rendered column on purpose:
## headless, the built-in font reports a line height three times its point size
## (see test_headless_text_is_not_a_layout_oracle), so what fits HERE says
## nothing about what fits in a browser. What is testable either way is the
## rule: too long shrinks, short is left alone, and nothing goes below the floor.
func test_a_label_too_long_for_its_row_is_made_smaller() -> void:
	var scene: PackedScene = load(SceneRouter.path_of("main_menu"))
	var root: Node = scene.instantiate()
	Engine.get_main_loop().root.add_child(root)

	var long := BrandButton.make(
		"Hvernig gengur barninu og hvad aetli thad se ad gera akkurat nuna",
		BrandButton.Role.GHOST, Callable())
	root.add_child(long)
	var before: int = long.get_theme_font_size("font_size")
	root._fit_label(long)
	var after: int = long.get_theme_font_size("font_size")
	assert_true(after < before,
		"a label wider than its row is made smaller (%d -> %d)" % [before, after])
	assert_true(after >= root.LABEL_MIN_SIZE,
		"but never below the floor (got %d, floor %d)" % [after, root.LABEL_MIN_SIZE])

	var short := BrandButton.make("Ok", BrandButton.Role.GHOST, Callable())
	root.add_child(short)
	var short_before: int = short.get_theme_font_size("font_size")
	root._fit_label(short)
	assert_eq(short.get_theme_font_size("font_size"), short_before,
		"a label that already fits is left alone")
	root.queue_free()

func _menu_rows(node: Node, out: Array) -> void:
	for child in node.get_children():
		if child is BrandButton:
			out.append(child)
		_menu_rows(child, out)
