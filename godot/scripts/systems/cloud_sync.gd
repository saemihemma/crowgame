extends Node
## CloudSync — cloud save over the Crow API. Autoload.
##
## Contract: ARCHITECTURE.md, "The wire contract". The parts that matter here:
##
##  * The API base is the RELATIVE string "/api/v1". Not configurable. Caddy
##    proxies it to a private API service per environment, which is what keeps
##    staging and prod apart even though promotion ships byte-identical files.
##  * The credential is an HttpOnly cookie the browser attaches automatically.
##    This script never sees, stores, or sends a token — it cannot, and that is
##    the point: the web export has no secure storage.
##  * The sync unit is the whole save blob, arbitrated server-side by
##    eloStats.problemsAttempted. When the server says "rejected" it hands back
##    the authoritative save, and we adopt it.
##
## What this does NOT do: change SaveManager's local save cadence. Saving locally
## on every coin pickup is correct. Uploading on every coin pickup is not, so the
## upload has its own debounce.

signal state_changed(enrolled: bool)
signal sync_finished(ok: bool)

## The API path. Relative by design — see ARCHITECTURE.md — but Godot's
## HTTPRequest requires an ABSOLUTE url and rejects "/api/v1/...", so the page
## origin is resolved once at startup and prefixed. The design property is
## preserved: nothing is configured, and whichever environment served the page is
## the environment we talk to.
const API_PATH := "/api/v1"

var _origin := ""

## Set on the profile record so a device-local childId can be mapped to the
## server's id without renaming any existing storage key.
const REMOTE_CHILD_KEY := "remoteChildId"

@onready var FLUSH_DEBOUNCE: float = Config.ui("cloud/flush_debounce_seconds", 20.0)
@onready var REQUEST_TIMEOUT: float = Config.ui("cloud/request_timeout_seconds", 15.0)
@onready var MAX_BATCH: int = int(Config.ui("cloud/max_attempts_per_batch", 100))
## How long a child has to be in a level before it counts as a ping, and how
## many unsent pings we are willing to hold.
##
## A ping is the only evidence the analytics have that a child was playing at
## all: sessions used to be a gap-split over ATTEMPTS, so running, jumping and
## collecting coins without meeting an owl left no trace, and "median session
## minutes" meant "median minutes spent on maths".
##
## One every two minutes is enough to close a thirty-minute gap-split without
## being chatty, and the cap is what stops a long offline stretch turning into
## one enormous request.
@onready var PING_INTERVAL: float = Config.ui("cloud/play_ping_seconds", 120.0)
@onready var MAX_PING_BATCH: int = int(Config.ui("cloud/max_pings_per_batch", 60))

var _enrolled := false
## Whether the API answered at all. NOT the same thing as `_enrolled`, and the
## menu needs the difference: an unenrolled device behind a working server should
## be offered cloud save, while a build with no backend wired up should say
## nothing rather than offer a door that opens onto nothing.
var _server_reachable := false
var _dirty := false
var _since_dirty := 0.0
var _in_flight := false
## Uploads that have failed in a row, and how long the debounce's retry still
## has to wait because of them. See _note_failure.
var _failed_in_a_row := 0
var _retry_wait := 0.0
var _remote_child_id := ""
## The profile `_remote_child_id` belongs to. Every request that is answered
## later is checked against this AND against who is active now: two children
## share one device, and an answer for one must never land on the other.
var _bound_user := ""
## Test seam: stands in for the network when set. Called with (method, path,
## body) and returns what _request returns.
var _transport := Callable()
## Pings earned but not yet accepted by the server. Kept as a COUNT, not as
## timestamps: the server stamps its own received_at (a tablet with a wrong date
## would otherwise move the owner's dashboard), so the only thing worth carrying
## is how many intervals of play happened.
var _pending_pings := 0
var _since_ping := 0.0
var _playing := false

func _ready() -> void:
	set_process(false)
	# Cloud sync is a web-export feature: on desktop there is no cookie jar and
	# no same-origin proxy, so it stays off rather than failing every request.
	if not OS.has_feature("web"):
		return
	_origin = _resolve_origin()
	if _origin.is_empty():
		push_warning("[CloudSync] could not resolve the page origin; cloud save stays off")
		return
	EventBus.math_challenge_complete.connect(_on_challenge_complete)
	EventBus.level_owls.connect(_on_level_started)
	EventBus.level_complete.connect(_on_level_ended)
	EventBus.level_exited.connect(_on_level_exited)
	await _refresh_session()
	# A relaunch with a child already logged in: ProfileSession.resume() ran
	# before the server had said whether this device is enrolled, so its bind was
	# a no-op. Now that it has answered, bind -- otherwise a resumed session has
	# no server child, mark_dirty() does nothing, and a whole sitting is neither
	# uploaded nor pulled.
	if _enrolled and ProfileManager.get_active_user() != null:
		bind_active_profile()

## A level just built itself, which is the earliest reliable "a child is playing"
## signal the event bus carries -- level_owls is emitted once per load with the
## owl count. The first ping is immediate rather than after the interval, so a
## session that ends before two minutes still exists in the numbers.
func _on_level_started(_owls: int) -> void:
	_playing = true
	_since_ping = 0.0
	_earn_ping()
	_update_processing()

func _on_level_ended(_payload: Dictionary) -> void:
	_playing = false
	_earn_ping()
	_update_processing()

## The level scene went away without being finished: the pause menu's quit, or
## the completion screen closing long after level_complete. No ping of its own
## -- leaving is not an interval of play -- but the clock has to stop, or the
## menu and the map would be counted as time in a level.
func _on_level_exited() -> void:
	_playing = false
	_update_processing()

## _process drives two clocks, and it has to run while EITHER has work.
##
## It used to be switched on only by an upload becoming pending and switched off
## by every upload, so the ping clock ran for the twenty seconds after a level
## start or an answer and then froze. Ten minutes of running, jumping and coins
## without meeting an owl produced the one level-start ping: exactly the play
## the pings exist to count.
func _update_processing() -> void:
	set_process(_playing or _dirty)

## One interval of play. Coalesced rather than sent immediately: pings ride along
## with the next save flush, so ordinary play makes no extra requests at all.
func _earn_ping() -> void:
	if not _enrolled or _remote_child_id == "":
		return
	_pending_pings = mini(MAX_PING_BATCH, _pending_pings + 1)
	mark_dirty()

## True when this device has a family credential.
func is_enrolled() -> bool:
	return _enrolled

func has_server() -> bool:
	return _server_reachable

# ── enrollment ──────────────────────────────────────────────────────────────

func _refresh_session() -> void:
	var res := await _request(HTTPClient.METHOD_GET, "/auth/session", {})
	var was := _enrolled
	var was_reachable := _server_reachable
	_server_reachable = bool(res["ok"])
	_enrolled = _server_reachable and res["json"] is Dictionary and bool(res["json"].get("enrolled", false))
	if was != _enrolled or was_reachable != _server_reachable:
		state_changed.emit(_enrolled)

## SIGN IN WITH THE NAME AND PIN THE CHILD ALREADY USES.
##
## The whole of the owner's requirement, in one sentence: "I wanna log into my
## progress at work tomorrow." Before this, a machine that had never seen a child
## had no way to reach them -- profiles were device-local, and cloud enrolment
## was a separate thing you opted into by email from a menu row nobody pressed.
## So the login screen IS the sign-in now, and there is nothing else to turn on.
##
## Returns {"ok": bool, "error": String, "childId": String}. `error` is a string
## table KEY rather than a sentence, like ProfileManager.create_profile, so the
## screen decides how to say it and the translator has one place to look.
##
## What a 4-digit PIN is and is not worth is stated once, at the fence that
## actually protects it: server/migrations/007_username_pin_accounts.sql.
func sign_in(username: String, pin: String) -> Dictionary:
	return await _account_call("/auth/signin", username, pin)

## Claim a name on the server, so the child can reach this save from anywhere.
##
## Separate from sign_in on purpose, all the way down to the route. A single
## "log in or create" call cannot tell a typo from a new child: type "Saemj"
## instead of "Saemi" and it hands back a brand-new empty account with the
## progress nowhere in sight, which is the exact failure this feature exists to
## prevent.
func sign_up(username: String, pin: String) -> Dictionary:
	return await _account_call("/auth/signup", username, pin)

func _account_call(path: String, username: String, pin: String) -> Dictionary:
	var res := await _request(HTTPClient.METHOD_POST, path, {"username": username, "pin": pin})
	if res["ok"]:
		# The device cookie came back on that response, so this device is signed
		# in from here on and everything else in this file starts working.
		_enrolled = true
		_server_reachable = true
		state_changed.emit(true)
		var child := ""
		if res["json"] is Dictionary:
			child = String((res["json"] as Dictionary).get("childId", ""))
		return {"ok": true, "error": "", "childId": child}
	# A code of 0 is "nothing answered": no network, no API wired up, offline on a
	# train. That is not a rejection and must not be reported as one -- the game
	# is offline-first and playing locally is the correct outcome.
	var code := int(res["code"])
	var key := "login.offline"
	if code == 401:
		key = "login.wrong_name_or_pin"
	elif code == 409:
		key = "login.name_taken"
	elif code == 429:
		key = "login.too_many_tries"
	elif code >= 400:
		key = "login.sign_in_failed"
	return {"ok": false, "error": key, "childId": ""}

## Ask the server to email a sign-in link. The link must be opened on THIS
## device, because clicking it is the top-level navigation that sets the cookie.
##
## Returns the server's `delivery` state: "configured" when mail actually goes
## out, "unavailable" when no provider is set up. That distinction matters because
## the endpoint deliberately answers the same way for known and unknown addresses
## — so without it, a parent trying to protect their child's progress would be
## told "check your email" when nothing was ever sent.
func request_login_link(email: String) -> String:
	var res := await _request(HTTPClient.METHOD_POST, "/auth/request-link", {"email": email})
	if not res["ok"]:
		return "error"
	if res["json"] is Dictionary:
		return String((res["json"] as Dictionary).get("delivery", "configured"))
	return "configured"

## Ask for a code to type into a second device.
func request_pairing_code() -> String:
	var res := await _request(HTTPClient.METHOD_POST, "/auth/pair", {})
	if res["ok"] and res["json"] is Dictionary:
		return String(res["json"].get("code", ""))
	return ""

## Redeem a code produced by an already-enrolled device.
func redeem_pairing_code(code: String) -> bool:
	var res := await _request(HTTPClient.METHOD_POST, "/auth/redeem", {"code": code})
	if res["ok"]:
		await _refresh_session()
	return res["ok"]


# ── child mapping ───────────────────────────────────────────────────────────

## Bind the active local profile to a server child, then pull the cloud save.
##
## The mapping is why a second device does not create a duplicate child: the
## client mints childId per device ("child-<ms>-<rand>"), so the server is told
## the local id and returns the one true child for it.
##
## Whatever was bound before is dropped FIRST, on every path out of here. The
## id used to be assigned on success and never cleared, so a bind that could
## not complete -- not enrolled, no profile, the request failed -- left the
## previous child's id in place, and the next upload put the child now playing
## onto the child who had just handed the tablet over.
func bind_active_profile() -> void:
	var profile: Variant = ProfileManager.get_active_profile()
	var username := String(profile.get("username", "")) if profile is Dictionary else ""
	# The same child binding again (login, then the startup session check landing
	# late) keeps what it has; anybody else starts from nothing.
	if not _enrolled or username == "" or username != _bound_user:
		unbind()
	if not _enrolled or username == "":
		return
	_bound_user = username

	var cached := String(profile.get(REMOTE_CHILD_KEY, ""))
	if cached != "":
		_remote_child_id = cached
	else:
		var body := {
			"displayName": username,
			"legacyChildId": String(profile.get("childId", "")),
		}
		# The server fills a missing birth year but never erases one, so sending
		# it on every first bind from any device is safe.
		var birth_year := int(profile.get("birthYear", 0))
		if birth_year > 0:
			body["birthYear"] = birth_year
		var res := await _request(HTTPClient.METHOD_POST, "/family/children", body)
		# The id in this answer is `username`'s. If somebody else is playing by
		# now it is neither the live binding nor theirs to have stored.
		if not _is_serving(username):
			return
		if not (res["ok"] and res["json"] is Dictionary):
			return
		_remote_child_id = String(res["json"].get("remoteChildId", ""))
		if _remote_child_id != "":
			ProfileManager.set_profile_field(username, REMOTE_CHILD_KEY, _remote_child_id)

	if _remote_child_id != "":
		await pull_save()

## Forget which server child this device is talking for, and everything queued
## for them. Called when the child playing stops being the child playing.
##
## Nothing is lost by dropping the queue: the local save is authoritative on
## this device and unconfirmed attempts stay in the child's own pending queue,
## so the next bind and the next answer send them. Pings are droppable.
func unbind() -> void:
	_remote_child_id = ""
	_bound_user = ""
	_dirty = false
	_pending_pings = 0
	# The wait belonged to what was queued for that child, and it is gone.
	_note_success()
	_update_processing()

## Is `username` both the child this is bound to and the child who is active?
## Asked after every await, before anything in the answer is used.
func _is_serving(username: String) -> bool:
	if username == "" or username != _bound_user:
		return false
	var active: Variant = ProfileManager.get_active_user()
	return active != null and String(active) == username

## The parent report: the server's lifetime, cross-device rollup for one child
## (per domain and per problem kind). Empty when this device is not enrolled or
## the profile was never bound to a server child — the ParentReport scene then
## falls back to what this device has seen locally.
func fetch_child_report(profile: Dictionary) -> Dictionary:
	if not _enrolled:
		return {}
	var remote := String(profile.get(REMOTE_CHILD_KEY, ""))
	if remote == "":
		return {}
	var res := await _request(HTTPClient.METHOD_GET, "/family/children/%s/report" % remote, {})
	if res["ok"] and res["json"] is Dictionary:
		return res["json"]
	return {}

## Backfill a birth year onto an already-bound server child (the parent report
## offers this for children created before the field existed). Also stores it
## on the local profile so the next bind from this device agrees.
func push_birth_year(profile: Dictionary, birth_year: int) -> bool:
	ProfileManager.set_profile_field(
		String(profile.get("username", "")), "birthYear", birth_year)
	if not _enrolled:
		return false
	var remote := String(profile.get(REMOTE_CHILD_KEY, ""))
	if remote == "":
		return false
	var res := await _request(HTTPClient.METHOD_PUT,
		"/family/children/%s/birth-year" % remote, { "birthYear": birth_year })
	return bool(res["ok"])

## Fetch the authoritative save and adopt it when the server is ahead.
func pull_save() -> void:
	if _remote_child_id == "" or not _is_serving(_bound_user):
		return
	var user := _bound_user
	var res := await _request(HTTPClient.METHOD_GET, "/children/%s/save" % _remote_child_id, {})
	# This is `user`'s cloud save. Adopting it replaces the ACTIVE profile's
	# save, so it is only adopted while `user` is still that profile.
	if not _is_serving(user):
		return
	if not (res["ok"] and res["json"] is Dictionary):
		return  # 404 simply means this child has no cloud save yet.
	var remote: Dictionary = res["json"]
	var remote_attempted := int(remote.get("problemsAttempted", 0))
	if remote_attempted > SaveManager.get_problems_attempted():
		SaveManager.adopt_remote_save(remote.get("save", {}))

# ── upload ──────────────────────────────────────────────────────────────────

func mark_dirty() -> void:
	if not _enrolled or _remote_child_id == "":
		return
	_dirty = true
	_since_dirty = 0.0
	set_process(true)

func _process(delta: float) -> void:
	_since_dirty += delta
	_retry_wait = maxf(0.0, _retry_wait - delta)
	if _playing:
		_since_ping += delta
		if _since_ping >= PING_INTERVAL:
			_since_ping = 0.0
			_earn_ping()
	if _dirty and not _in_flight and _since_dirty >= FLUSH_DEBOUNCE and _retry_wait <= 0.0:
		flush_now()

## A failed upload waits before the debounce tries it again.
##
## A failure leaves the save dirty with the debounce already spent, so without
## this the very next frame sent it again -- and the one after: a tablet with no
## network asked the server sixty times a second for as long as it was offline,
## and a server that was struggling got every enrolled device at once.
##
## The waits are cloud/retry_backoff_seconds, one step per failure in a row and
## then the last step for as long as it goes on. Nothing is dropped while it
## waits: the save stays dirty and the attempts stay queued, so what a child
## answered offline goes up with the first upload that gets through.
##
## Only the debounce waits. flush_now() itself does not: leaving the game is one
## request rather than a loop, and it may be this sitting's last chance.
func _note_failure() -> void:
	var steps: Variant = Config.ui("cloud/retry_backoff_seconds", [])
	if steps is Array and not (steps as Array).is_empty():
		var list: Array = steps
		_retry_wait = float(list[mini(_failed_in_a_row, list.size() - 1)])
	else:
		# No steps tuned: fall back to the debounce, which is at least not a loop.
		_retry_wait = FLUSH_DEBOUNCE
	_failed_in_a_row += 1

func _note_success() -> void:
	_failed_in_a_row = 0
	_retry_wait = 0.0

func _notification(what: int) -> void:
	# APPLICATION_PAUSED is the reliable "the player is leaving" signal on a
	# mobile browser. Page-unload is not dependable on the web, so it is not
	# relied on here.
	match what:
		NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_CLOSE_REQUEST:
			flush_now()

func flush_now() -> void:
	if not _enrolled or _remote_child_id == "" or _in_flight or not _dirty:
		return
	# The save about to be sent is the ACTIVE profile's. If that is not the child
	# this is bound to, it would be uploaded under somebody else's id.
	if not _is_serving(_bound_user):
		return
	var user := _bound_user
	_in_flight = true
	_dirty = false
	_update_processing()

	var save_data: Dictionary = SaveManager.get_data()
	# The pending queue is keyed by the DEVICE-LOCAL childId, which is what the
	# existing storage key uses. The server is addressed by the remote id. Both
	# ids are in play on purpose — see ARCHITECTURE.md.
	var local_child_id := _local_child_id()
	var pending: Array = LearnerSyncService.take_pending_attempts(local_child_id, MAX_BATCH)
	var res := await _request(HTTPClient.METHOD_PUT, "/children/%s/save" % _remote_child_id, {
		"save": save_data,
		"saveVersion": SaveManager.get_save_version(),
		"clientTimestamp": int(save_data.get("timestamp", 0)),
		"attempts": pending,
	})
	_in_flight = false

	# Everything below acts on whoever is active NOW, and the request was sent
	# for `user`. If the tablet changed hands while it was in the air, only the
	# part that is keyed by the sender's own id may still run.
	var same_child := _is_serving(user)

	if not (res["ok"] and res["json"] is Dictionary):
		# Nothing is lost: the local save is authoritative on this device and the
		# attempts stay queued. Mark dirty again so the next debounce retries --
		# for the child who sent it, never for whoever is playing now.
		_note_failure()
		if same_child:
			_dirty = true
			set_process(true)
		sync_finished.emit(false)
		return

	var body: Dictionary = res["json"]
	# Clear ONLY the attempts the server confirmed durable. Safe after a switch:
	# the queue is keyed by the sender's local id, captured before the request.
	LearnerSyncService.confirm_attempts(local_child_id, body.get("appliedAttemptIds", []))
	if not same_child:
		_note_success()
		sync_finished.emit(true)
		return

	# Pings ride along AFTER the save, on the same flush, so ordinary play costs
	# no extra request cadence -- and if this one fails they stay pending, which
	# is the same contract the attempt queue has.
	# The flush only counts as through if they went too: a ping that fails
	# marks the save dirty again, and that retry has to wait like any other.
	if await _flush_pings():
		_note_success()
	else:
		_note_failure()

	# That was another wait, and the tablet can change hands during it as well:
	# the save in this answer is still `user`'s, so it is asked again.
	if String(body.get("outcome", "")) == "rejected" and _is_serving(user):
		# Another device has seen more of this child's answers. Adopt its save;
		# our attempts are already recorded server-side either way.
		var state: Variant = body.get("state", {})
		if state is Dictionary:
			SaveManager.adopt_remote_save(state.get("save", {}))
	sync_finished.emit(true)

## Hand the accrued play intervals to the server. Returns whether the server
## took them (or there were none to take).
##
## A count, not timestamps: received_at is the server's clock for every other
## analytics column and there is no reason for this to be the exception. A batch
## of six pings is six intervals of play, wherever the device thought it was.
func _flush_pings() -> bool:
	if _pending_pings <= 0 or _remote_child_id == "":
		return true
	var sending := _pending_pings
	var user := _bound_user
	var res := await _request(HTTPClient.METHOD_POST, "/play/pings", {
		"childId": _remote_child_id,
		"count": sending,
	})
	# The count below is the current child's. An answer about the previous
	# child's pings must not be subtracted from it, or re-queued against it.
	if not _is_serving(user):
		return bool(res["ok"])
	if res["ok"]:
		_pending_pings = maxi(0, _pending_pings - sending)
		return true
	# Left pending, and the next flush retries. Pings are droppable in a way
	# attempts are not, so a full queue quietly stops growing rather than
	# displacing anything that matters.
	_dirty = true
	set_process(true)
	return false

func _on_challenge_complete(_payload: Dictionary) -> void:
	mark_dirty()

## The origin of the page that served this build. Read from the browser rather
## than configured, which is what keeps staging and prod apart even though
## promotion ships byte-identical files to both.
func _resolve_origin() -> String:
	if not OS.has_feature("web"):
		return ""
	var value: Variant = JavaScriptBridge.eval("window.location.origin", true)
	return String(value) if value != null else ""

func _local_child_id() -> String:
	var profile: Variant = ProfileManager.get_active_profile()
	return String(profile.get("childId", "")) if profile is Dictionary else ""

# ── transport ───────────────────────────────────────────────────────────────

## Minimal JSON helper. Cookies are attached by the browser, so there is no
## Authorization header to build and no token to leak.
func _request(method: int, path: String, body: Variant) -> Dictionary:
	if _transport.is_valid():
		@warning_ignore("redundant_await")
		return await _transport.call(method, path, body)
	var http := HTTPRequest.new()
	http.timeout = REQUEST_TIMEOUT
	add_child(http)
	var headers := PackedStringArray(["Content-Type: application/json"])
	var payload := "" if (body is Dictionary and (body as Dictionary).is_empty()) else JSON.stringify(body)
	var err := http.request(_origin + API_PATH + path, headers, method, payload)
	if err != OK:
		http.queue_free()
		return {"ok": false, "json": null, "code": 0}
	var result: Array = await http.request_completed
	http.queue_free()
	var code := int(result[1])
	# Only parse a body that is actually JSON. A 404 or a 503 from the edge is
	# HTML, and handing that to JSON.parse_string logs a parse error for something
	# that is not an error at all — the game runs local-only when no API is
	# reachable, which is the intended degraded state.
	var text := (result[3] as PackedByteArray).get_string_from_utf8().strip_edges()
	var parsed: Variant = null
	if text.begins_with("{") or text.begins_with("["):
		parsed = JSON.parse_string(text)
	return {"ok": code >= 200 and code < 300, "json": parsed, "code": code}
