extends Node
class_name LevelBackdrop
## Everything behind a level: the sky, the three ranges and the valley floor.
##
## ONE NODE OWNS ALL THREE, and that is the point of this file. They used to be
## painted straight onto the Game scene by game.gd, a fresh set on every level
## load, and only the sky's TextureRect was ever freed. Every door and every
## last-life death therefore left one more ParallaxBackground, one more valley
## fill and one more empty sky layer drawing under the new ones for the rest of
## the session: ten deaths was about twenty-seven extra full-screen blended
## layers per frame, and after a change of world the previous world's ridges
## were still standing behind the new world's.
##
## game.gd now holds one of these, frees it and makes a new one per load. A
## plain Node rather than a CanvasLayer on purpose: its children ARE canvas
## layers (ParallaxBackground is one), and Godot does not draw a CanvasLayer
## nested inside another.
##
## The numbers are in data/tuning/fx_tuning.json under `backdrop`.
## brand/BRAND_SYSTEM.md section 5.4 owns the layer stack.

## Far to near. Only the scroll rate differs: each strip already carries its own
## ridge height inside the texture - far is drawn high in the image, near is
## drawn low - so all three share one horizon and the art does the layering.
const BANDS: Array[String] = ["far", "mid", "near"]

func _ready() -> void:
	_add_sky()
	if _add_ranges():
		_add_valley()

## The themed two-stop sky gradient, top to bottom.
##
## Static so the title screen is lit by the same texture the first level is,
## rather than by a second copy of this builder that can drift from it.
static func sky_texture() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, ThemeManager.get_color_value("sky_top"))
	gradient.set_color(1, ThemeManager.get_color_value("sky_bottom"))
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill_from = Vector2(0, 0)
	texture.fill_to = Vector2(0, 1)
	# The gradient is vertical, so the width can be tiny.
	texture.width = int(Config.fx("backdrop/sky_texture_width", 8))
	texture.height = int(Config.fx("backdrop/sky_texture_height", 256))
	return texture

## The sky is the largest region of every frame, so a hardcoded colour makes
## every world look like world 1 - which is exactly what the first capture of
## this build showed. This is the `sky` layer, scroll factor 0.
func _add_sky() -> void:
	var sky := TextureRect.new()
	sky.name = "Sky"
	sky.texture = sky_texture()
	sky.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	sky.stretch_mode = TextureRect.STRETCH_SCALE
	sky.set_anchors_preset(Control.PRESET_FULL_RECT)
	sky.mouse_filter = Control.MOUSE_FILTER_IGNORE

	# Its own CanvasLayer below everything, so it neither scrolls with the world
	# nor needs every other node to declare a z_index.
	var layer := CanvasLayer.new()
	layer.name = "SkyLayer"
	layer.layer = int(Config.fx("backdrop/sky_layer", -100))
	layer.add_child(sky)
	add_child(layer)

## Three mountain ranges behind the world, in this world's own palette.
##
## The sky was a two-stop gradient and nothing else, so every level was a
## coloured void with platforms floating in it. The `far`, `mid` and `deep`
## palette roles have existed since the themes were written and nothing had ever
## read them (brand/ASSET_MANIFEST.md Priority 1).
##
## The three scroll at different rates, which is the whole trick: the far range
## barely moves, the near one nearly keeps up with the world, and the difference
## between them is what the eye reads as depth.
##
## Missing art is not an error: a world with no strips simply keeps the gradient
## it had before, which is what every world looked like until now. Returns
## whether any range was hung, because the valley only makes sense under one.
func _add_ranges() -> bool:
	var world := ThemeManager.get_theme_id()
	# A sibling of the sky, not a child of it: ParallaxBackground *is* a
	# CanvasLayer, and Godot does not allow one nested inside another - the whole
	# node simply never drew.
	var parallax := ParallaxBackground.new()
	parallax.name = "Parallax"
	parallax.layer = _ranges_layer()
	var strip_height := float(Config.fx("backdrop/strip_height", 576.0))
	var any := false

	for band in BANDS:
		# By key, never by path: tools/gen_parallax.mjs registers every strip it
		# writes, so a world's ranges exist for the same reason any other sprite
		# does (ARCHITECTURE.md rule 7).
		var texture := SpriteSheet.texture("parallax_%s_%s" % [world, band])
		if texture == null:
			continue
		var strip := ParallaxLayer.new()
		strip.motion_scale = Vector2(float(Config.fx("backdrop/scroll/%s" % band, 0.0)), 0.0)
		strip.motion_mirroring = Vector2(texture.get_width(), 0.0)

		var art := Sprite2D.new()
		art.texture = texture
		art.centered = false
		# The strip hangs *upward* from the horizon: position is its top-left, so
		# subtracting its full height puts its base on the horizon line. Placing
		# the top there instead dropped the whole range below the screen, leaving
		# one peak visible through a pit.
		art.position = Vector2(0, _horizon_y() - strip_height)
		strip.add_child(art)
		parallax.add_child(strip)
		any = true

	if not any:
		parallax.free()
		return false
	add_child(parallax)
	return true

## What a pit opens onto.
##
## The ranges hang *above* the horizon, so anywhere the level floor has a gap
## the sky gradient showed straight through it - a bright blue hole punched in
## the bottom of a mountain range, which read as a rendering bug rather than as
## a drop. This fills everything below the horizon with the near range's own
## base tone, so a pit reads as the valley floor continuing away from the
## camera.
##
## The colour is sampled from the bottom row of the near strip rather than
## recomputed here: that pixel already went through the generator's haze and
## lightness ramp, and deriving it twice is how the two drift apart.
func _add_valley() -> void:
	var near := SpriteSheet.texture("parallax_%s_near" % ThemeManager.get_theme_id())
	if near == null:
		return
	var image: Image = near.get_image()
	if image == null:
		return
	var layer := CanvasLayer.new()
	layer.name = "Valley"
	# Behind the ranges, in front of the sky. They do not overlap - the ranges
	# stop at the horizon and this starts there - but the order has to be
	# defined or a rounding difference shows a one-pixel seam of sky.
	layer.layer = _ranges_layer() - 1
	var fill := ColorRect.new()
	fill.color = image.get_pixel(0, image.get_height() - 1)
	fill.anchor_right = 1.0
	fill.anchor_bottom = 1.0
	fill.offset_top = _horizon_y()
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(fill)
	add_child(layer)

## Between the sky and the world (layer 0).
func _ranges_layer() -> int:
	return int(Config.fx("backdrop/ranges_layer", -90))

## Where the ranges' base sits, down the screen.
##
## Screen space, not world space: the layers do not scroll vertically, so the
## horizon stays put while the crow jumps. Just below the platform line, so the
## mountains read as behind the level rather than standing in it.
func _horizon_y() -> float:
	return float(get_viewport().get_visible_rect().size.y) * float(Config.fx("backdrop/horizon", 0.86))
