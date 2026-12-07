extends CanvasLayer
class_name CompletionScreen
## Full-screen celebration when all levels are completed.
##
## What this replaced: a flat `primary` green fill, a 64px "Congratulations!",
## one 26px line reading "Owls saved: 19   Coins: 110", and two grey slabs. The
## single biggest reward moment in the game was a receipt on a coloured page.
##
## The numbers a child earned are now the largest thing on the screen and they
## roll up rather than appearing, because this screen exists to make the run feel
## like it was worth something (§10).
##
## ITS OWN SCENE SCRIPT, like DeathBeat and LockedDoorCard. It used to be five
## functions inside game.gd, which is the level; the level's job ends at "the
## run is over, here is the coin count". Layout numbers are in ui_tuning.json
## under `completion`, the burst count and size in fx_tuning.json.

var _coins := 0
var _root: Control

## Show the screen over `host`. The caller says how many coins the run ended
## with; owls come from the save, where the lifetime total lives.
static func present(host: Node, coins: int) -> CompletionScreen:
	var screen := CompletionScreen.new()
	screen.name = "Completion"
	screen._coins = coins
	host.add_child(screen)
	return screen

func _ready() -> void:
	layer = int(Config.ui("completion/layer", 15))
	AudioManager.play_event("level_complete")

	_root = Control.new()
	BrandTheme.apply(_root)
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_root)
	_root.add_child(ScreenBackdrop.new())

	# Scrim over the backdrop: the medals and the title need a floor that does
	# not change with whichever world the run ended in.
	var scrim := ColorRect.new()
	scrim.color = Color(ThemeManager.get_color_value("ink"), float(Config.ui("completion/scrim_alpha", 0.35)))
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	scrim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(scrim)

	# Fitted, not centred — a 62px title, two counted-up medals and two Gate-B3
	# buttons is close enough to the 540 a 16:9 display leaves that one more
	# medal would push the second button off the biggest moment in the game.
	var col := VBoxContainer.new()
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", int(Config.ui("completion/column_gap", 18)))
	_root.add_child(FitBox.around(col))

	var title := Label.new()
	title.text = TextManager.t("game.congratulations_title")
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", int(Config.ui("completion/title_font_size", 62)))
	title.add_theme_color_override("font_color", ThemeManager.get_color_value("coin"))
	title.add_theme_color_override("font_shadow_color", ThemeManager.get_color_value("ink"))
	title.add_theme_constant_override("shadow_offset_x", int(Config.ui("completion/title_shadow_x", 4)))
	title.add_theme_constant_override("shadow_offset_y", int(Config.ui("completion/title_shadow_y", 5)))
	col.add_child(title)

	col.add_child(_medals())

	var button_w := float(Config.ui("completion/button_min_w", 320))
	var again := BrandButton.make(TextManager.t("game.play_again"), BrandButton.Role.PRIMARY,
		func(): SceneRouter.goto("level_select"))
	again.custom_minimum_size.x = button_w
	again.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	col.add_child(again)

	var menu := BrandButton.make(TextManager.t("game.back_to_menu"), BrandButton.Role.GHOST,
		func(): SceneRouter.goto("main_menu"))
	menu.custom_minimum_size.x = button_w
	menu.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	col.add_child(menu)
	again.grab_focus.call_deferred()

	# Celebration bursts, staggered like the TS version.
	var first := float(Config.ui("completion/burst_first_delay", 0.3))
	var interval := float(Config.ui("completion/burst_interval", 0.3))
	for i in int(Config.fx("completion_burst_count", 3)):
		get_tree().create_timer(first + i * interval).timeout.connect(_burst.bind(i), CONNECT_ONE_SHOT)

## Owls and coins as two counted-up medals rather than one line of small text.
func _medals() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", int(Config.ui("completion/medal_gap", 22)))
	var save := SaveManager.get_data()
	row.add_child(StatMedal.make(OwlRing.load_icon(), int(save.get("owlsSaved", 0)),
		TextManager.t("game.stat_owls"), "owl"))
	row.add_child(StatMedal.make(_coin_icon(), _coins,
		TextManager.t("game.stat_coins"), "coin"))
	return row

## The first frame of the coin's spin sheet; the whole sheet in one box is gold
## noise. The frame's size comes from the sprite registry, not from here.
func _coin_icon() -> Texture2D:
	var coin_texture := SpriteSheet.texture("coin")
	if coin_texture == null:
		return null
	var frame := AtlasTexture.new()
	frame.atlas = coin_texture
	frame.region = Rect2(Vector2.ZERO, Vector2(SpriteSheet.frame_size("coin")))
	return frame

## Where the celebration bursts go on a screen of `view` logical pixels: a row
## centred on the screen, a little above its middle, where the medals are.
##
## Measured from the centre because the column is centred. The bursts used to
## be at 330, 480 and 630 across and 160 down whatever the screen was, which is
## the middle of a 960x540 viewport and left of it, and too high, on anything
## wider or taller.
static func burst_positions(view: Vector2) -> Array[Vector2]:
	var count := int(Config.fx("completion_burst_count", 3))
	var spacing := float(Config.ui("completion/burst_spacing", 150))
	var rise := float(Config.ui("completion/burst_rise", 110))
	var half := 0.5
	var out: Array[Vector2] = []
	for i in count:
		out.append(Vector2(view.x * half + (i - (count - 1) * half) * spacing, view.y * half - rise))
	return out

func _burst(index: int) -> void:
	if not is_instance_valid(_root):
		return
	var positions := burst_positions(get_viewport().get_visible_rect().size)
	if index < positions.size():
		DopamineFX.burst(_root, positions[index], ThemeManager.get_color_value("coin"),
			int(Config.fx("burst/completion", 24)))
