extends Node
## Two-process probe: a child's learner state has to survive closing the game.
##
## Every other probe starts from an empty store, which is exactly why none of
## them could see this: the relaunch path is only reachable from a store a
## PREVIOUS process wrote. So this one runs twice, and run_tests.sh must not
## reset the store in between.
##
##   RESUME_PROBE_STAGE=1  log in as a new child and answer some addition.
##   RESUME_PROBE_STAGE=2  a new process on the same store. Nothing here logs
##                         in: an active user is already persisted, which is
##                         the state boot.gd sends straight to the menu.
##
## Stage 2 compares the LIVE learner state against the save blob stage 1 left
## on disk, read raw before any getter can touch it, then answers once more and
## checks the save still describes the same child one attempt further on.
##
## Run: RESUME_PROBE_STAGE=1 godot --headless --path godot res://tests/integration/ResumeProbe.tscn
##      RESUME_PROBE_STAGE=2 godot --headless --path godot res://tests/integration/ResumeProbe.tscn

const STAGE_ENV := "RESUME_PROBE_STAGE"
const USERNAME := "ResumeProbe"
const PIN := "1234"
const DOMAIN := "addition"
const STAGE_ONE_ANSWERS := 14

func _ready() -> void:
	var stage := OS.get_environment(STAGE_ENV)
	if stage == "1":
		_stage_one()
	elif stage == "2":
		_stage_two()
	else:
		_finish(false, "%s must be 1 or 2 (got '%s')" % [STAGE_ENV, stage])

func _stage_one() -> void:
	if ProfileManager.get_active_user() != null:
		_finish(false, "stage 1 needs an empty store; an active user was already persisted")
		return
	var created: Variant = ProfileManager.create_profile(USERNAME, PIN)
	if not (created is bool and created) or not ProfileManager.login(USERNAME, PIN):
		_finish(false, "could not create and log in the probe profile (%s)" % str(created))
		return
	ProfileSession.activate()
	for i in STAGE_ONE_ANSWERS:
		if not _answer_one():
			_finish(false, "no %s problem to answer (answer %d)" % [DOMAIN, i + 1])
			return
	var saved := _saved_learner_state()
	var attempts := _attempts_of(saved)
	if attempts != STAGE_ONE_ANSWERS:
		_finish(false, "stage 1 saved %d attempts, expected %d" % [attempts, STAGE_ONE_ANSWERS])
		return
	Persistence.flush_now()
	_finish(true, "stage 1 left %s step %d after %d attempts" % [DOMAIN, _step_of(saved), attempts])

func _stage_two() -> void:
	# Read the disk copy FIRST. Any LearnerStateManager getter lazily builds a
	# default snapshot, and that default is the bug this probe exists to catch.
	var before := _saved_learner_state()
	var profile: Variant = ProfileManager.get_active_profile()
	if not (profile is Dictionary) or before.is_empty():
		_finish(false, "stage 2 found no active profile or no saved learner state; did stage 1 run, and was the store kept?")
		return
	var child_id := String(profile.get("childId", ""))
	var saved_step := _step_of(before)
	var saved_attempts := _attempts_of(before)
	var problems: Array = []
	if saved_attempts < STAGE_ONE_ANSWERS:
		problems.append("the store holds %d attempts, stage 1 wrote %d" % [saved_attempts, STAGE_ONE_ANSWERS])
	if not LearnerStateManager.is_initialized():
		problems.append("LearnerStateManager was never initialized on relaunch")
	var live: Dictionary = LearnerStateManager.get_snapshot()
	if String(live.get("childId", "")) != child_id:
		problems.append("live childId is '%s', the profile's is '%s'" % [String(live.get("childId", "")), child_id])
	if LearnerStateManager.get_current_step(DOMAIN) != saved_step:
		problems.append("live %s step is %d, the save says %d" % [DOMAIN, LearnerStateManager.get_current_step(DOMAIN), saved_step])
	if LearnerStateManager.get_lifetime_attempt_count() != saved_attempts:
		problems.append("live lifetime attempts are %d, the save says %d" % [LearnerStateManager.get_lifetime_attempt_count(), saved_attempts])
	# One more answer, which is the moment the save is rewritten from live state.
	if not _answer_one():
		problems.append("no %s problem to answer after relaunch" % DOMAIN)
	var after := _saved_learner_state()
	if String(after.get("childId", "")) != child_id:
		problems.append("after one answer the save's childId is '%s', not '%s'" % [String(after.get("childId", "")), child_id])
	if _attempts_of(after) != saved_attempts + 1:
		problems.append("after one answer the save holds %d attempts, expected %d" % [_attempts_of(after), saved_attempts + 1])
	if _step_of(after) < saved_step:
		problems.append("after one first-try win the save's %s step fell from %d to %d" % [DOMAIN, saved_step, _step_of(after)])
	if problems.is_empty():
		_finish(true, "relaunch kept %s step %d and %d attempts for %s" % [DOMAIN, saved_step, saved_attempts, child_id])
	else:
		_finish(false, "; ".join(problems))

## One first-try win, through the same two events a real maths board emits.
func _answer_one() -> bool:
	var problem: Variant = MathProblemManager.get_next_problem_elo_aware(DOMAIN)
	if not (problem is Dictionary):
		return false
	EventBus.math_problem_presented.emit(problem)
	EventBus.math_challenge_complete.emit({
		"problemId": String((problem as Dictionary).get("id", "")),
		"correct": true, "firstAttempt": true, "hintsUsed": 0, "responseMs": 1000,
	})
	return true

## The learnerState inside the save blob as Persistence holds it, parsed raw.
func _saved_learner_state() -> Dictionary:
	var raw: Variant = Persistence.get_item(ProfileManager.get_active_save_key())
	if raw == null:
		return {}
	var parsed: Variant = JSON.parse_string(String(raw))
	if not (parsed is Dictionary):
		return {}
	var learner: Variant = (parsed as Dictionary).get("learnerState", {})
	return learner if learner is Dictionary else {}

func _progress_of(learner: Dictionary) -> Dictionary:
	var all: Variant = learner.get("curriculumProgress", {})
	var one: Variant = (all as Dictionary).get(DOMAIN, {}) if all is Dictionary else {}
	return one if one is Dictionary else {}

func _step_of(learner: Dictionary) -> int:
	return int(_progress_of(learner).get("currentStep", -1))

func _attempts_of(learner: Dictionary) -> int:
	return int(_progress_of(learner).get("totalAttempts", 0))

func _finish(ok: bool, detail: String) -> void:
	print("[%s] resume_probe: %s" % ["pass" if ok else "FAIL", detail])
	Persistence.flush_now()
	get_tree().quit(0 if ok else 1)
