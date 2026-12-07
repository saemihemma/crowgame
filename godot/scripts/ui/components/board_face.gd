class_name BoardFace
extends RefCounted
## The maths board's surface, when there is art for it.
##
## One place, because two boards wear it: the question (math_challenge.gd) and
## the lesson that leads into it (math_tutorial.gd). A child meets the lesson
## first, so a frame only the question wore would be a frame most first visits
## to an owl never showed.
##
## Three sources, most specific first:
##
##   1. `math_challenge/board_texture` in ui_tuning.json, a path override
##   2. the active world's own `mathBoard.frameSprite` (theme_*.json)
##   3. the registry's shared `board_panel` slot
##
## The theme slot is what makes Emberwood and Geyserworks different MATERIALS
## rather than the same rounded rectangle in two browns, which is what
## brand/BRAND_SYSTEM.md §8.3 asks for. tools/gen_boards.mjs draws the five.

## A nine-slice of the board art padded by `content_margin`, or null when no
## source has a file - the caller then draws its own flat panel.
##
## The edges TILE rather than stretch. The board measures its content and grows,
## and a stretched edge can only ever be a flat band: bark grain, candy stripes
## and rivets would smear into streaks. Tiled, every pixel of the frame is drawn
## 1:1 at any board size, and the art's corners end in a joint the cut run meets.
static func textured(content_margin: int) -> StyleBoxTexture:
	var panel := _texture()
	if panel == null:
		return null
	var nine := StyleBoxTexture.new()
	nine.texture = panel
	nine.set_texture_margin_all(int(Config.ui("math_challenge/board_texture_inset", 24)))
	nine.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	nine.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	nine.set_content_margin_all(content_margin)
	return nine

static func _texture() -> Texture2D:
	var texture_path := String(Config.ui("math_challenge/board_texture", ""))
	if texture_path != "" and ResourceLoader.exists(texture_path):
		return load(texture_path)
	var themed := String((ThemeManager.get_theme().get("mathBoard", {}) as Dictionary).get("frameSprite", ""))
	if themed != "" and SpriteSheet.has_art(themed):
		return SpriteSheet.texture(themed)
	if SpriteSheet.has_art("board_panel"):
		return SpriteSheet.texture("board_panel")
	return null
