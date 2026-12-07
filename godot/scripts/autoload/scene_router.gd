extends Node
## SceneRouter — single place that maps logical scene names to scene files
## (data/registries/scenes.json) and performs transitions. Call
## SceneRouter.goto("main_menu"); never scatter res:// scene paths in scripts.

## NOTHING A SCENE SHOWS IS DRAWN BETWEEN TICKS UNLESS IT ASKS TO BE.
##
## Physics interpolation is on for the project (project.godot), and the engine's
## default is that every node inherits it. That is right for the crow and wrong
## for everything else: a node that is added and THEN placed, which is how every
## container lays out its children, is drawn sliding in from the corner of the
## screen for a tick, and anything tweened per frame picks up a tick of lag.
## So the root opts out, once, here, and the few bodies that move on the physics
## tick -- the crow and the patrols, each in its own _init -- opt back in. Not
## their container: a level's World also holds coins, owls, bursts and whatever
## is added next, and none of that should be interpolated by accident either.
func _ready() -> void:
	get_tree().root.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF

func path_of(name: String) -> String:
	return String(DataManager.get_dict("SCENES").get(name, ""))

func goto(name: String) -> void:
	var path := path_of(name)
	if path == "":
		push_error("[SceneRouter] unknown scene name: %s" % name)
		return
	get_tree().change_scene_to_file(path)

func has_scene(name: String) -> bool:
	return DataManager.get_dict("SCENES").has(name)
