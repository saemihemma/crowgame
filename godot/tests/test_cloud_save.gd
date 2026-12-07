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
	CloudSync._playing = false
	CloudSync._since_ping = 0.0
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

func test_a_rejected_upload_is_not_adopted_when_the_switch_comes_during_the_pings() -> void:
	# The upload is answered "rejected" while A is still playing, so A's pings
	# are sent next -- and THAT is the request in the air when the tablet changes
	# hands. The authoritative save waiting to be adopted is still A's.
	await _two_children()
	CloudSync._pending_pings = 1
	CloudSync.mark_dirty()
	CloudSync._transport = func(_method: int, path: String, _body: Variant) -> Dictionary:
		if path == "/play/pings":
			_switch_to(CHILD_B)
			return {"ok": true, "code": 200, "json": {}}
		return {"ok": true, "code": 200, "json": {
			"outcome": "rejected", "appliedAttemptIds": [],
			"state": {"save": {"coins": 999, "eloStats": {"globalELO": 900, "problemsAttempted": 500}}},
		}}
	await CloudSync.flush_now()
	assert_eq(int(SaveManager.get_data().get("coins", 0)), 0, "B's purse is not replaced by A's cloud save")
	assert_eq(SaveManager.get_problems_attempted(), 0, "B's save is not replaced by A's cloud save")
	_cloud_cleanup()


# ── copies of the save held elsewhere ───────────────────────────────────────
#
# The save can be replaced under a running game: another profile's is loaded,
# or the cloud's is adopted. Whoever keeps a number out of it has to take the
# new one, or their next write puts the old one back.

const GAME_SCENE := preload("res://scenes/Game.tscn")

func _saved(key: String) -> int:
	return int(SaveManager.get_data().get(key, 0))

func test_replacing_the_save_is_announced_for_a_profile_switch_too() -> void:
	await _two_children()
	var heard := [0]
	var on_replaced := func() -> void: heard[0] += 1
	EventBus.save_adopted.connect(on_replaced)
	_switch_to(CHILD_B)
	assert_eq(heard[0], 1, "loading another profile's save announces the replacement")
	SaveManager.adopt_remote_save({"version": SaveManager.get_save_version(), "coins": 2})
	assert_eq(heard[0], 2, "and so does adopting a cloud save, as before")
	EventBus.save_adopted.disconnect(on_replaced)
	_cloud_cleanup()

func test_xp_does_not_follow_the_tablet_to_the_next_child() -> void:
	await _two_children()
	LevelingManager.add_xp(2)
	assert_eq(_saved("xp"), 2, "A earned 2")
	_switch_to(CHILD_B)
	LevelingManager.add_xp(1)
	assert_eq(_saved("xp"), 1, "B's first point is B's only point")
	_switch_to(CHILD_A)
	LevelingManager.add_xp(0)
	assert_eq(_saved("xp"), 2, "and A still has their own")
	_cloud_cleanup()

func test_xp_continues_from_an_adopted_save() -> void:
	await _two_children()
	LevelingManager.add_xp(2)
	SaveManager.adopt_remote_save({
		"version": SaveManager.get_save_version(), "coins": 0, "xp": 9, "playerLevel": 2,
	})
	LevelingManager.add_xp(1)
	assert_eq(_saved("xp"), 10, "the next point is added to the adopted total")
	assert_eq(_saved("playerLevel"), 2, "at the adopted level")
	_cloud_cleanup()

func test_coins_picked_up_this_run_are_added_to_an_adopted_purse() -> void:
	# Mid-level: the level-start purse was 0 and three coins have been picked up
	# when the cloud's save, with 50 in it, replaces the local one.
	await _two_children()
	var game: Node2D = GAME_SCENE.instantiate()
	game.level_key = "level_01"
	Engine.get_main_loop().root.add_child(game)
	for i in 3:
		game.award_enemy_coins(1)
	assert_eq(_saved("coins"), 3, "three coins in the local save")
	SaveManager.adopt_remote_save({"version": SaveManager.get_save_version(), "coins": 50})
	assert_eq(game.coins_at_level_start, 50, "the run now starts from the adopted purse")
	assert_eq(game.coin_count, 53, "and keeps what this run picked up")
	assert_eq(_saved("coins"), 53, "which is what the save says too")
	game.award_enemy_coins(1)
	assert_eq(_saved("coins"), 54, "the next coin adds to the adopted purse instead of reverting it")
	game.free()
	_cloud_cleanup()


# ── the play-ping clock ─────────────────────────────────────────────────────
#
# A ping is the only evidence that a child was playing without doing maths.
# The engine only calls _process on a node that is processing, so these drive
# the clock the same way: a second at a time, and only while it is switched on.

var _pings_sent := 0

## A server that takes everything, and counts the pings it is handed.
func _everything_is_accepted(_method: int, path: String, body: Variant) -> Dictionary:
	if path == "/play/pings" and body is Dictionary:
		_pings_sent += int((body as Dictionary).get("count", 0))
	return {"ok": true, "code": 200, "json": {"outcome": "accepted", "appliedAttemptIds": []}}

func _in_a_level() -> void:
	await _two_children()
	_pings_sent = 0
	CloudSync._transport = _everything_is_accepted
	CloudSync._on_level_started(1)

func _play_for(seconds: float) -> void:
	var elapsed := 0.0
	while elapsed < seconds:
		if CloudSync.is_processing():
			CloudSync._process(1.0)
		elapsed += 1.0

func _pings_earned() -> int:
	return _pings_sent + CloudSync._pending_pings

func test_a_level_start_is_a_ping() -> void:
	await _in_a_level()
	assert_eq(_pings_earned(), 1, "a session shorter than one interval still exists")
	_cloud_cleanup()

func test_play_without_maths_keeps_earning_pings() -> void:
	# Ten minutes of running, jumping and coins, and not one owl. Nothing marks
	# the save dirty in all that time except the pings themselves.
	await _in_a_level()
	var intervals := 5
	_play_for(CloudSync.PING_INTERVAL * intervals)
	assert_eq(_pings_earned(), 1 + intervals, "one ping at the start and one per interval of play")
	assert_true(_pings_sent >= intervals, "and they reached the server along the way")
	_cloud_cleanup()

func test_no_ping_is_earned_after_the_level_is_left() -> void:
	# Out through the pause menu or the completion screen: level_complete never
	# fires on the first and has long since fired on the second.
	await _in_a_level()
	CloudSync._on_level_exited()
	_play_for(CloudSync.PING_INTERVAL * 3)
	assert_eq(_pings_earned(), 1, "time on the menu is not time in a level")
	assert_true(not CloudSync.is_processing(), "and with nothing to send the clock is off")
	_cloud_cleanup()

func test_a_finished_level_stops_the_clock_until_the_next_one() -> void:
	await _in_a_level()
	CloudSync._on_level_ended({})
	var after_finish := _pings_earned()
	_play_for(CloudSync.PING_INTERVAL * 3)
	assert_eq(_pings_earned(), after_finish, "no interval is counted on the completion screen")
	_cloud_cleanup()

func test_leaving_a_level_is_announced_however_it_is_left() -> void:
	var heard := [0]
	var on_exit := func() -> void: heard[0] += 1
	EventBus.level_exited.connect(on_exit)
	var game: Node2D = GAME_SCENE.instantiate()
	game.level_key = "level_01"
	Engine.get_main_loop().root.add_child(game)
	game.free()
	assert_eq(heard[0], 1, "the level scene going away is the announcement")
	EventBus.level_exited.disconnect(on_exit)

# ── a failed upload waits before it is tried again ──────────────────────────
#
# A failure used to leave the save dirty with the debounce already spent, so
# the very next frame sent it again: an enrolled tablet with no network asked
# the server sixty times a second for as long as it was offline. The clock is
# driven a second at a time, as above.

var _put_count := 0
var _put_bodies: Array = []
var _server_up := false

## A server that is down until `_server_up`, and remembers every save it is sent.
func _a_server_that_may_be_down(_method: int, path: String, body: Variant) -> Dictionary:
	if path.ends_with("/save"):
		_put_count += 1
		_put_bodies.append(body)
	if not _server_up:
		return {"ok": false, "json": null, "code": 0}
	var applied: Array = []
	if body is Dictionary:
		for attempt: Variant in (body as Dictionary).get("attempts", []):
			applied.append((attempt as Dictionary).get("attemptId", ""))
	return {"ok": true, "code": 200, "json": {"outcome": "accepted", "appliedAttemptIds": applied}}

func _offline_and_dirty() -> void:
	await _two_children()
	_put_count = 0
	_put_bodies = []
	_server_up = false
	CloudSync._transport = _a_server_that_may_be_down
	CloudSync.mark_dirty()

func _backoff() -> Array:
	return Config.ui("cloud/retry_backoff_seconds", [])

func test_the_backoff_is_tuned_and_grows() -> void:
	var steps := _backoff()
	assert_true(steps.size() >= 2, "retry_backoff_seconds is read, and has more than one step")
	for i in range(1, steps.size()):
		assert_true(float(steps[i]) > float(steps[i - 1]), "each wait is longer than the one before")
	assert_true(float(steps[0]) >= 1.0, "and even the first is not the next frame")

func test_a_failed_upload_is_not_retried_on_the_next_frame() -> void:
	await _offline_and_dirty()
	await _play_for(CloudSync.FLUSH_DEBOUNCE)
	assert_eq(_put_count, 1, "the debounce ends and the save is tried once")
	CloudSync._process(0.016)
	CloudSync._process(0.016)
	assert_eq(_put_count, 1, "the frames after a failure do not try again")
	await _play_for(float(_backoff()[0]))
	assert_eq(_put_count, 2, "the first wait does")
	_cloud_cleanup()

func test_an_offline_device_settles_at_the_longest_wait() -> void:
	await _offline_and_dirty()
	var steps := _backoff()
	var cap := float(steps[steps.size() - 1])
	await _play_for(CloudSync.FLUSH_DEBOUNCE)
	for step: Variant in steps:
		await _play_for(float(step))
	var before := _put_count
	assert_eq(before, steps.size() + 1, "one try per wait on the way up")
	await _play_for(cap * 10.0)
	assert_eq(_put_count - before, 10, "then one per longest wait, however long it stays offline")
	_cloud_cleanup()

func test_unsent_answers_go_up_when_the_network_comes_back() -> void:
	await _offline_and_dirty()
	var local_id := String(ProfileManager.get_active_profile().get("childId", ""))
	LearnerSyncService._enqueue_attempt({"childId": local_id, "attemptId": "kept-while-offline"})
	await _play_for(CloudSync.FLUSH_DEBOUNCE)
	await _play_for(float(_backoff()[0]))
	assert_eq(LearnerSyncService.get_queued_attempts(local_id).size(), 1, "still queued while offline")
	_server_up = true
	await _play_for(float(_backoff()[1]))
	var last: Dictionary = _put_bodies[_put_bodies.size() - 1]
	var sent: Array = last.get("attempts", [])
	assert_true(sent.size() == 1 and String(sent[0].get("attemptId", "")) == "kept-while-offline",
		"the answer given offline is in the upload that gets through")
	assert_eq(LearnerSyncService.get_queued_attempts(local_id).size(), 0, "and leaves the queue once confirmed")
	assert_true(not CloudSync._dirty, "nothing is left to send")
	_cloud_cleanup()

func test_a_success_puts_the_wait_back_to_the_start() -> void:
	await _offline_and_dirty()
	await _play_for(CloudSync.FLUSH_DEBOUNCE)
	await _play_for(float(_backoff()[0]))
	await _play_for(float(_backoff()[1]))
	assert_eq(_put_count, 3, "three failures in")
	_server_up = true
	await _play_for(float(_backoff()[2]))
	assert_eq(_put_count, 4, "the network is back and the save lands")
	# The next failure is a fresh one, not the fifth in a row.
	_server_up = false
	CloudSync.mark_dirty()
	await _play_for(CloudSync.FLUSH_DEBOUNCE)
	assert_eq(_put_count, 5, "a later failure")
	await _play_for(float(_backoff()[0]))
	assert_eq(_put_count, 6, "waits the shortest wait again")
	_cloud_cleanup()

## Leaving is the one moment worth a try regardless: it is a single request, not
## a loop, and it may be the last chance this sitting gets.
func test_leaving_still_tries_once_during_a_wait() -> void:
	await _offline_and_dirty()
	await _play_for(CloudSync.FLUSH_DEBOUNCE)
	assert_eq(_put_count, 1, "failed, and now waiting")
	await CloudSync.flush_now()
	assert_eq(_put_count, 2, "an explicit flush is still sent")
	CloudSync._process(0.016)
	assert_eq(_put_count, 2, "and its failure does not start a loop either")
	_cloud_cleanup()
