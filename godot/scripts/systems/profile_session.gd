class_name ProfileSession
extends RefCounted
## Everything that has to happen for "this child is the one playing now" to be
## true in memory as well as on disk.
##
## ONE function, and both ways into the game go through it: the login screen,
## and a relaunch on a device where a child was already logged in.
##
## It was the login screen's private method. boot.gd sends a device with a
## persisted active user straight to the menu, so on a relaunch none of it ran:
## LearnerStateManager built its default snapshot on the first getter -- child
## "local-child", addition back on step 2, every other domain locked again --
## and the next save wrote that default over the child's real ladder. Closing
## the tab cost a returning child their place.

## Bring the in-memory systems in line with the active profile's save.
##
## Local only, and synchronous: the save on this device is loaded and playable
## when this returns. The cloud pull is started here but never waited for.
static func activate() -> void:
	SaveManager.switch_profile()
	# Map this device's local childId to the server child and pull the cloud save
	# if this device is enrolled. A no-op otherwise, and never blocking: the local
	# save is already loaded and playable by this point.
	#
	# At startup the session check has not answered yet, so this is a no-op then
	# too; CloudSync binds for itself once it knows (CloudSync._ready).
	if CloudSync.is_enrolled():
		CloudSync.bind_active_profile()
	var save := SaveManager.get_data()
	ELOManager.initialize(save.get("eloStats", null))
	LearnerStateManager.initialize(ProfileManager.get_active_profile(), save.get("learnerState", null), ELOManager.get_stats())
	# Where this child STARTS, from the birth year already on the profile. Before
	# LearnerSyncService.init so the snapshot it caches is the seeded one, and
	# after initialize so there is a snapshot to seed. A no-op for a returning
	# child, for a leikskóli child and for a profile with no birth year on file
	# (MathPlacement.apply_seed).
	MathPlacement.apply_seed(ProfileManager.get_active_profile())
	LearnerSyncService.init(LearnerStateManager.get_snapshot())
	MathProblemManager.hydrate_recent_problems(save.get("telemetry", {}).get("answeredProblemIds", []))

## The relaunch half: activate whoever was playing when the game was last
## closed. Nothing to do on a device where nobody is logged in -- the login
## screen calls activate() itself once somebody is.
static func resume() -> void:
	if ProfileManager.get_active_user() != null:
		activate()
