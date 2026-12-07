extends Node
## Persistence — a localStorage-equivalent key/value store over `user://`.
##
## The TS game persists everything in browser localStorage under named keys
## (crow_save_<username>, crow_profiles, crow_learner_snapshot_<childId>, ...).
## To keep that contract byte-for-byte, all managers read/write through this
## autoload instead of touching files directly. Backed by a single JSON file so
## the whole key space round-trips like localStorage does.

const STORE_PATH := "user://crow_localstorage.json"
const FLUSH_DEBOUNCE := 0.5
## A write goes to `<store>.tmp` and is renamed over the store when it is whole.
const TEMP_SUFFIX := ".tmp"
## A store that cannot be read is moved aside as `<name>.corrupt.<ext>`.
const CORRUPT_TAG := "corrupt"

## Which file this is. Always STORE_PATH in the game; a test points its own
## instance somewhere else.
var _path := STORE_PATH
## Test seam: stands in for the disk when set. Called with (path, bytes) in
## place of the real write, so a test can cut one short the way a full device
## does. Unset in the game.
var _put := Callable()
var _store: Dictionary = {}
var _dirty := false
var _since_write := 0.0

func _ready() -> void:
	_load()
	# Idle until something changes -- unless the load itself left something to
	# write (a store recovered from its temp file goes back under its own name).
	set_process(_dirty)

func get_item(key: String) -> Variant:
	# Returns the stored string, or null when absent (mirrors localStorage).
	return _store.get(key, null)

func set_item(key: String, value: String) -> void:
	_store[key] = value
	_mark_dirty()

func remove_item(key: String) -> void:
	if _store.has(key):
		_store.erase(key)
		_mark_dirty()

func has_item(key: String) -> bool:
	return _store.has(key)


## Debounced disk writes: reads always hit the in-memory store, so persistence
## semantics are unchanged, but rapid auto-saves (every coin pickup) coalesce
## into one file write — important on the Web export where user:// I/O is
## emulated. Flushes after FLUSH_DEBOUNCE idle and on quit/background.
func _mark_dirty() -> void:
	_dirty = true
	_since_write = 0.0
	set_process(true)

func _process(delta: float) -> void:
	_since_write += delta
	if _dirty and _since_write >= FLUSH_DEBOUNCE:
		flush_now()

func flush_now() -> void:
	# Still dirty after a write that failed: the store in memory is the only
	# good copy then, and the next change or the quit-time flush tries again.
	if _dirty and _flush():
		_dirty = false
	set_process(false)

func _notification(what: int) -> void:
	match what:
		NOTIFICATION_WM_CLOSE_REQUEST, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_EXIT_TREE:
			flush_now()

## Read the store, and never mistake a damaged one for a new device.
##
## Every profile, every child's save and every pending-attempt queue on the
## device is this one file. It used to be read with "does not parse" meaning
## "no data", silently, and the first autoload to write anything then flushed
## an empty store over it: every child on the device gone, with nothing in the
## log. A file that is there and cannot be read is now MOVED ASIDE, reported,
## and left alone for good.
func _load() -> void:
	var temp := _path + TEMP_SUFFIX
	if FileAccess.file_exists(_path):
		var parsed: Variant = _read_store(_path)
		if parsed is Dictionary:
			_store = parsed
			# A temp file beside a readable store is a write that never finished.
			if FileAccess.file_exists(temp):
				DirAccess.remove_absolute(temp)
			return
		var kept := _set_aside(_path)
		push_error("[Persistence] %s is damaged and could not be read. %s" % [_path,
			("It was kept as %s." % kept) if kept != "" else "It could NOT be set aside."])
	# No readable store. A whole temp file is the last write that completed:
	# either the rename never happened, or the store was damaged after it.
	if FileAccess.file_exists(temp):
		var recovered: Variant = _read_store(temp)
		if recovered is Dictionary:
			_store = recovered
			push_warning("[Persistence] recovered the store from %s" % temp)
			# Put it back under its real name at the next flush.
			_mark_dirty()

## The parsed document, or null when the file is not one whole JSON object.
## JSON.parse rather than parse_string: a damaged file is an expected input
## here and gets one deliberate report, not an engine error as well.
func _read_store(path: String) -> Variant:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var raw := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(raw) != OK:
		return null
	return json.data if json.data is Dictionary else null

## Move a file that cannot be read out of the way, under a name nothing else
## writes to. Returns where it went, or "" if it could not be moved or copied.
##
## Moved rather than copied first: a rename needs no free space, and the usual
## reason a store is cut short is that there was none. Never over an earlier
## copy -- the first damaged file is the one most likely to hold months of a
## child's progress.
func _set_aside(path: String) -> String:
	var stem := "%s.%s" % [path.get_basename(), CORRUPT_TAG]
	var extension := path.get_extension()
	var target := "%s.%s" % [stem, extension]
	var copy_number := 1
	while FileAccess.file_exists(target):
		copy_number += 1
		target = "%s.%d.%s" % [stem, copy_number, extension]
	if DirAccess.rename_absolute(path, target) == OK:
		return target
	if DirAccess.copy_absolute(path, target) == OK:
		return target
	return ""

## Write the whole store, so that the file on disk is always either the previous
## complete document or the new complete one.
##
## Opening the store itself for writing truncates it first, and a write cut
## short after that -- the tab killed, the storage full -- left half a document
## where every child's progress had been. So the document is written beside the
## store and renamed over it only once it is whole.
func _flush() -> bool:
	var text := JSON.stringify(_store)
	var temp := _path + TEMP_SUFFIX
	var temp_is_whole := _write_whole(temp, text)
	if temp_is_whole and DirAccess.rename_absolute(temp, _path) == OK:
		return true
	if not temp_is_whole and FileAccess.file_exists(temp):
		# The temp file was started and came out short: there is no room. The
		# store on disk is still the last complete document, and writing in place
		# would truncate it to make the same attempt in the same space. So
		# nothing is replaced, and the caller stays dirty and tries again.
		DirAccess.remove_absolute(temp)
		push_warning("[Persistence] %s came out short; %s was left as it was" % [temp, _path])
		return false
	# The temp file could not be created at all, or could not be renamed.
	# Writing in place is what this always did, so it is the fallback rather
	# than nothing. A whole temp file is left where it is until the in-place
	# write is done: if THAT is the one cut short, _load recovers from the temp
	# file.
	push_warning("[Persistence] could not replace %s through %s; writing in place" % [_path, temp])
	if not _write_whole(_path, text):
		push_warning("[Persistence] could not write %s" % _path)
		return false
	if FileAccess.file_exists(temp):
		DirAccess.remove_absolute(temp)
	return true

## True only when `path` now holds all of `text`.
##
## Measured, not taken on trust: a write that runs out of room is not reported
## to the script. store_string and store_buffer return nothing, get_error()
## stays OK, and the engine prints an error and carries on -- so a document cut
## short by a full device used to be called written, and was then renamed over
## the last good store.
func _write_whole(path: String, text: String) -> bool:
	var bytes := text.to_utf8_buffer()
	if _put.is_valid():
		_put.call(path, bytes)
	else:
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			return false
		f.store_buffer(bytes)
		f.close()
	var written := FileAccess.open(path, FileAccess.READ)
	if written == null:
		return false
	var whole := written.get_length() == bytes.size()
	written.close()
	return whole
