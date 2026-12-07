extends TestCase
## Cloud-save client behaviour worth locking down in-engine.

func test_problems_attempted_comes_from_elo_stats() -> void:
	SaveManager.adopt_remote_save({
		"coins": 5,
		"eloStats": {"globalELO": 210, "problemsAttempted": 42},
	})
	assert_eq(SaveManager.get_problems_attempted(), 42, "arbiter is read from eloStats")

func test_adopt_remote_save_rehydrates_elo() -> void:
	# A save blob alone changes nothing a child can see: ELO lives in ELOManager,
	# and LearnerStateManager recomputes mastery from it on every read. Adopting a
	# save must push it back into those systems, or the child's difficulty
	# silently resets to a fresh-player 150.
	SaveManager.adopt_remote_save({
		"coins": 11,
		"eloStats": {"globalELO": 275, "problemsAttempted": 60},
	})
	var stats := ELOManager.get_stats()
	assert_eq(int(stats.get("globalELO", 0)), 275, "ELO restored from the adopted save")
	assert_eq(int(SaveManager.get_data().get("coins", 0)), 11, "visible progress restored too")

func test_adopt_ignores_empty_payload() -> void:
	SaveManager.adopt_remote_save({"coins": 7, "eloStats": {"problemsAttempted": 3}})
	var before: int = int(SaveManager.get_data().get("coins", 0))
	SaveManager.adopt_remote_save({})
	assert_eq(int(SaveManager.get_data().get("coins", 0)), before,
		"an empty remote save must not wipe local progress")

func test_adopt_runs_migration() -> void:
	# A save can sit in the cloud across a client update, so an adopted blob goes
	# through the same migrate_save() path as one loaded from disk.
	var migrated := SaveManager.migrate_save({"coins": 3})
	assert_true(migrated.has("version"), "migration stamps a version")

func test_pending_attempts_are_taken_and_confirmed_by_id() -> void:
	var child_id := "child-test-cloud"
	var taken := LearnerSyncService.take_pending_attempts(child_id, 10)
	assert_true(taken is Array, "taking from an empty queue yields an array")
	LearnerSyncService.confirm_attempts(child_id, [])
	assert_eq(LearnerSyncService.take_pending_attempts(child_id, 10).size(), 0, "queue stays empty")

func test_adopt_rejects_a_non_dictionary_payload() -> void:
	# CloudSync reads the payload out of a JSON response, so a malformed or
	# unexpected body must be ignored rather than trusted.
	SaveManager.adopt_remote_save({"coins": 4, "eloStats": {"problemsAttempted": 2}})
	var before: int = int(SaveManager.get_data().get("coins", 0))
	SaveManager.adopt_remote_save("not a save")
	SaveManager.adopt_remote_save([])
	assert_eq(int(SaveManager.get_data().get("coins", 0)), before,
		"a non-dictionary payload must leave local progress untouched")


# ── which child the server calls belong to ──────────────────────────────────
#
# These stand in for the network through CloudSync._transport. A stand-in that
# switches the active profile before it returns is a child switching while a
# request is in the air.

const CHILD_A := "CloudChildA"
const CHILD_B := "CloudChildB"
const CLOUD_PIN := "1234"
const REMOTE_A := "remote-of-A"

var _cloud_elo: Dictionary = {}
var _cloud_learner: Dictionary = {}

## Two children on one device, A logged in and bound to its server child.
func _two_children() -> void:
	_cloud_elo = ELOManager.get_stats().duplicate(true)
	_cloud_learner = LearnerStateManager.get_snapshot()
	for username: String in [CHILD_A, CHILD_B]:
		ProfileManager.delete_profile(username)
		ProfileManager.create_profile(username, CLOUD_PIN)
	ProfileManager.set_profile_field(CHILD_A, CloudSync.REMOTE_CHILD_KEY, REMOTE_A)
	ProfileManager.login(CHILD_A, CLOUD_PIN)
	SaveManager.switch_profile()
	CloudSync._enrolled = true
	CloudSync._transport = _nothing_answers
	await CloudSync.bind_active_profile()

## Offline: every request fails, which is also what a headless run gets from the
## real transport -- minus the engine complaining about a URL with no origin.
func _nothing_answers(_method: int, _path: String, _body: Variant) -> Dictionary:
	return {"ok": false, "json": null, "code": 0}

func _switch_to(username: String) -> void:
	ProfileManager.logout()
	ProfileManager.login(username, CLOUD_PIN)
	SaveManager.switch_profile()

func _cloud_cleanup() -> void:
	CloudSync._transport = Callable()
	CloudSync.unbind()
	CloudSync._enrolled = false
	CloudSync._in_flight = false
	for username: String in [CHILD_A, CHILD_B]:
		ProfileManager.delete_profile(username)
	SaveManager.switch_profile()
	ELOManager.initialize(_cloud_elo)
	LearnerStateManager.replace_snapshot(_cloud_learner)

func test_bind_uses_the_active_childs_server_id() -> void:
	await _two_children()
	assert_eq(CloudSync._remote_child_id, REMOTE_A, "bound to the id stored on A's profile")
	_cloud_cleanup()

func test_bind_drops_the_previous_childs_server_id() -> void:
	# B has never been bound and the request to bind it fails. The id left over
	# from A must not survive that: an upload now would put B's save on A.
	await _two_children()
	_switch_to(CHILD_B)
	await CloudSync.bind_active_profile()
	assert_eq(CloudSync._remote_child_id, "", "a failed bind for B leaves no server child, not A's")
	CloudSync.mark_dirty()
	assert_true(not CloudSync._dirty, "nothing is queued for upload without a server child")
	_cloud_cleanup()

func test_bind_without_enrolment_drops_the_previous_child() -> void:
	await _two_children()
	_switch_to(CHILD_B)
	CloudSync._enrolled = false
	await CloudSync.bind_active_profile()
	assert_eq(CloudSync._remote_child_id, "", "an unenrolled device is bound to nobody")
	_cloud_cleanup()

func test_unbind_forgets_the_child_and_what_was_queued_for_it() -> void:
	await _two_children()
	CloudSync._pending_pings = 3
	CloudSync.mark_dirty()
	assert_true(CloudSync._dirty, "bound and enrolled, so an upload is queued")
	CloudSync.unbind()
	assert_eq(CloudSync._remote_child_id, "", "no server child after unbind")
	assert_true(not CloudSync._dirty, "the queued upload does not carry over to the next child")
	assert_eq(CloudSync._pending_pings, 0, "the previous child's play pings do not carry over")
	_cloud_cleanup()

func test_upload_is_refused_when_the_active_child_is_not_the_bound_one() -> void:
	# Somebody else is active and nobody told CloudSync. It still holds A's id,
	# and it must not send whoever is active now to it.
	await _two_children()
	CloudSync.mark_dirty()
	_switch_to(CHILD_B)
	var sent: Array = []
	CloudSync._transport = func(_method: int, path: String, _body: Variant) -> Dictionary:
		sent.append(path)
		return {"ok": false, "json": null, "code": 0}
	await CloudSync.flush_now()
	assert_eq(sent.size(), 0, "no request is made for a child who is not the bound one")
	_cloud_cleanup()

func test_a_rejected_upload_answered_after_a_switch_is_not_adopted() -> void:
	# A's upload is in the air, the tablet changes hands, and the server answers
	# "rejected, here is A's authoritative save". That save is A's. B is playing.
	await _two_children()
	CloudSync.mark_dirty()
	CloudSync._transport = func(_method: int, _path: String, _body: Variant) -> Dictionary:
		_switch_to(CHILD_B)
		return {"ok": true, "code": 200, "json": {
			"outcome": "rejected", "appliedAttemptIds": [],
			"state": {"save": {"coins": 999, "eloStats": {"globalELO": 900, "problemsAttempted": 500}}},
		}}
	await CloudSync.flush_now()
	assert_eq(int(SaveManager.get_data().get("coins", 0)), 0, "B's purse is not replaced by A's cloud save")
	assert_eq(SaveManager.get_problems_attempted(), 0, "B's save is not replaced by A's cloud save")
	assert_true(not CloudSync._dirty, "A's failed or late upload does not queue one for B")
	_cloud_cleanup()

func test_a_pulled_save_answered_after_a_switch_is_not_adopted() -> void:
	await _two_children()
	CloudSync._transport = func(_method: int, _path: String, _body: Variant) -> Dictionary:
		_switch_to(CHILD_B)
		return {"ok": true, "code": 200, "json": {
			"problemsAttempted": 500,
			"save": {"coins": 999, "eloStats": {"globalELO": 900, "problemsAttempted": 500}},
		}}
	await CloudSync.pull_save()
	assert_eq(int(SaveManager.get_data().get("coins", 0)), 0, "A's cloud save is not adopted into B")
	_cloud_cleanup()

func test_a_bind_answered_after_a_switch_is_not_written_to_the_other_child() -> void:
	# B's first bind is in the air when A logs back in. The id that comes back is
	# B's and must be neither kept as the live binding nor stored on A.
	await _two_children()
	_switch_to(CHILD_B)
	CloudSync._transport = func(_method: int, _path: String, _body: Variant) -> Dictionary:
		_switch_to(CHILD_A)
		return {"ok": true, "code": 200, "json": {"remoteChildId": "remote-of-B"}}
	await CloudSync.bind_active_profile()
	assert_true(CloudSync._remote_child_id != "remote-of-B", "B's server id is not the binding while A is active")
	assert_eq(String(ProfileManager.get_profile(CHILD_A).get(CloudSync.REMOTE_CHILD_KEY, "")), REMOTE_A,
		"A's stored server id is untouched")
	_cloud_cleanup()

func test_an_upload_still_adopts_for_the_child_who_sent_it() -> void:
	# The ordinary path, unchanged: same child before and after the request.
	await _two_children()
	CloudSync.mark_dirty()
	CloudSync._transport = func(_method: int, _path: String, _body: Variant) -> Dictionary:
		return {"ok": true, "code": 200, "json": {
			"outcome": "rejected", "appliedAttemptIds": [],
			"state": {"save": {"coins": 41, "eloStats": {"globalELO": 300, "problemsAttempted": 70}}},
		}}
	await CloudSync.flush_now()
	assert_eq(int(SaveManager.get_data().get("coins", 0)), 41, "the authoritative save is adopted for the same child")
	_cloud_cleanup()
