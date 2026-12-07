extends TestCase
## ProfileSession: "this child is the one playing now", in memory as well as on
## disk. The two-process half of this is tests/integration/resume_probe.gd; what
## is locked here is that one call restores everything from the active
## profile's save, and that the relaunch entry point is a no-op with nobody
## logged in.

const USERNAME := "SessionTest"
const PIN := "4321"
const SAVED_STEP := 9
const SAVED_ATTEMPTS := 21
const SAVED_ELO := 240

## What the autoloads held before a test, so the suites after this one see the
## same learner they would have seen without it.
var _elo_before: Dictionary = {}
var _learner_before: Dictionary = {}

func _enter() -> String:
	_elo_before = ELOManager.get_stats().duplicate(true)
	_learner_before = LearnerStateManager.get_snapshot()
	ProfileManager.delete_profile(USERNAME)
	ProfileManager.create_profile(USERNAME, PIN)
	ProfileManager.login(USERNAME, PIN)
	var child_id := String(ProfileManager.get_active_profile().get("childId", ""))
	# A save as a previous sitting would have left it.
	Persistence.set_item(ProfileManager.get_active_save_key(), JSON.stringify({
		"version": SaveManager.get_save_version(),
		"coins": 3,
		"eloStats": {"globalELO": SAVED_ELO, "problemsAttempted": SAVED_ATTEMPTS},
		"learnerState": {
			"childId": child_id,
			"curriculumProgress": {"addition": {
				"currentStep": SAVED_STEP, "winsAtCurrentStep": 1, "recentStepResults": [],
				"totalAttempts": SAVED_ATTEMPTS, "highestStep": SAVED_STEP,
			}},
		},
		"telemetry": {"answeredProblemIds": []},
	}))
	# A new process: nothing in memory knows this child yet.
	ELOManager.initialize(null)
	LearnerStateManager.initialize(null, null, ELOManager.get_stats())
	return child_id

func _leave() -> void:
	ProfileManager.delete_profile(USERNAME)
	SaveManager.switch_profile()
	ELOManager.initialize(_elo_before)
	LearnerStateManager.replace_snapshot(_learner_before)

func test_activate_restores_the_ladder_from_the_active_save() -> void:
	var child_id := _enter()
	ProfileSession.activate()
	var live: Dictionary = LearnerStateManager.get_snapshot()
	assert_eq(String(live.get("childId", "")), child_id, "learner state belongs to the active child")
	assert_eq(LearnerStateManager.get_current_step("addition"), SAVED_STEP, "ladder position restored")
	assert_eq(LearnerStateManager.get_lifetime_attempt_count(), SAVED_ATTEMPTS, "attempt history restored")
	assert_eq(int(ELOManager.get_stats().get("globalELO", 0)), SAVED_ELO, "ELO restored")
	assert_eq(int(SaveManager.get_data().get("coins", 0)), 3, "the active profile's save is the one loaded")
	assert_true(LearnerSyncService.get_cached_snapshot(child_id) != null, "snapshot cached under the child's own id")
	_leave()

func test_a_save_after_activate_keeps_the_ladder() -> void:
	# The damage was done by the NEXT save, which embeds whatever is live.
	var child_id := _enter()
	ProfileSession.activate()
	SaveManager.save()
	var saved: Dictionary = JSON.parse_string(String(Persistence.get_item(ProfileManager.get_active_save_key())))
	var learner: Dictionary = saved.get("learnerState", {})
	assert_eq(String(learner.get("childId", "")), child_id, "saved learner state is still this child's")
	assert_eq(int(learner["curriculumProgress"]["addition"]["currentStep"]), SAVED_STEP, "saved ladder position unchanged")
	_leave()

func test_resume_activates_whoever_was_logged_in() -> void:
	_enter()
	ProfileSession.resume()
	assert_eq(LearnerStateManager.get_current_step("addition"), SAVED_STEP, "a relaunch restores the active child")
	_leave()

func test_resume_is_a_no_op_with_nobody_logged_in() -> void:
	_enter()
	ProfileManager.logout()
	ProfileSession.resume()
	assert_eq(String(LearnerStateManager.get_snapshot().get("childId", "")), "local-child",
		"with nobody logged in there is nobody to activate")
	_leave()
