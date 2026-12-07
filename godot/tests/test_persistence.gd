extends TestCase
## The one file every child on a device lives in.
##
## Each test builds its own Persistence over a scratch file under user://, never
## added to the tree, so the real store and the autoload are not involved.

const SCRIPT := preload("res://scripts/autoload/persistence.gd")
const DIR := "user://test_persistence"
const STORE := DIR + "/store.json"
const GARBAGE := "{\"crow_profiles\": \"[{\\\"username\\\": \\\"Sae"

var _store: Node = null

func _reset() -> void:
	if _store != null:
		_store.free()
		_store = null
	DirAccess.make_dir_recursive_absolute(DIR)
	var dir := DirAccess.open(DIR)
	for file in dir.get_files():
		dir.remove(file)

## A Persistence reading `STORE` as a new process would.
func _open() -> Node:
	if _store != null:
		_store.free()
	_store = SCRIPT.new()
	_store._path = STORE
	_store._load()
	return _store

func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()

func _read(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""

func _corrupt_copies() -> Array:
	var out: Array = []
	for file in DirAccess.open(DIR).get_files():
		if file.contains(".corrupt"):
			out.append(file)
	return out

func test_the_real_store_keeps_its_name() -> void:
	# roadmap, "Settled": an installed child's progress is found by this path.
	assert_eq(SCRIPT.STORE_PATH, "user://crow_localstorage.json", "store path")
	var fresh: Node = SCRIPT.new()
	assert_eq(String(fresh._path), SCRIPT.STORE_PATH, "a Persistence reads the real store unless told otherwise")
	fresh.free()

func test_what_is_written_is_read_back_by_the_next_process() -> void:
	var first := _open()
	first.set_item("crow_active_user", "Saemi")
	first.set_item("crow_save_Saemi", "{\"coins\":7}")
	first.flush_now()
	var second := _open()
	assert_eq(second.get_item("crow_active_user"), "Saemi", "a key round-trips")
	assert_eq(second.get_item("crow_save_Saemi"), "{\"coins\":7}", "a save blob round-trips byte for byte")

func test_a_write_goes_through_a_temp_file_that_does_not_outlive_it() -> void:
	var store := _open()
	store.set_item("k", "v")
	store.flush_now()
	assert_true(FileAccess.file_exists(STORE), "the store is on disk")
	assert_true(not FileAccess.file_exists(STORE + ".tmp"), "the temp file was renamed over the store, not left behind")
	assert_true(JSON.parse_string(_read(STORE)) is Dictionary, "the store on disk is one whole JSON document")

func test_a_damaged_store_is_kept_not_overwritten() -> void:
	_write(STORE, GARBAGE)
	var store := _open()
	assert_eq(store.get_item("crow_profiles"), null, "nothing can be read from a damaged store")
	var kept := _corrupt_copies()
	assert_eq(kept.size(), 1, "the damaged file is set aside")
	assert_eq(_read(DIR + "/" + String(kept[0])), GARBAGE, "byte for byte, so it can still be recovered by hand")
	# The first autoload to write is what used to finish the job: an empty store
	# flushed over the damaged file.
	store.set_item("crow_family_id", "family-1")
	store.flush_now()
	assert_eq(_read(DIR + "/" + String(kept[0])), GARBAGE, "and it survives the next write")

func test_a_second_damaged_store_does_not_replace_the_first_copy() -> void:
	_write(STORE, GARBAGE)
	_open()
	_write(STORE, "not json at all")
	_open()
	var texts: Array = []
	for file in _corrupt_copies():
		texts.append(_read(DIR + "/" + String(file)))
	assert_eq(texts.size(), 2, "both damaged files are kept")
	assert_true(texts.has(GARBAGE) and texts.has("not json at all"), "each with its own contents")

func test_an_empty_file_counts_as_damaged() -> void:
	# What a write cut off between truncate and the first byte leaves behind.
	_write(STORE, "")
	_open()
	assert_eq(_corrupt_copies().size(), 1, "an empty store file is set aside, not taken for a new device")

func test_a_complete_temp_file_is_recovered_when_the_store_is_damaged() -> void:
	_write(STORE, GARBAGE)
	_write(STORE + ".tmp", JSON.stringify({"crow_active_user": "Saemi"}))
	var store := _open()
	assert_eq(store.get_item("crow_active_user"), "Saemi", "the last complete write is used")
	store.flush_now()
	assert_eq(_open().get_item("crow_active_user"), "Saemi", "and it becomes the store again")
	assert_eq(_corrupt_copies().size(), 1, "the damaged file is still set aside")

func test_a_complete_temp_file_is_recovered_when_the_store_is_missing() -> void:
	# Where replacing a file is remove-then-rename, a crash between the two
	# leaves only the temp file.
	_write(STORE + ".tmp", JSON.stringify({"crow_active_user": "Saemi"}))
	assert_eq(_open().get_item("crow_active_user"), "Saemi", "the temp file is the store")

func test_a_damaged_temp_file_is_ignored() -> void:
	_write(STORE, JSON.stringify({"k": "good"}))
	_write(STORE + ".tmp", GARBAGE)
	var store := _open()
	assert_eq(store.get_item("k"), "good", "a readable store wins over a half-written temp file")
	assert_eq(_corrupt_copies().size(), 0, "and nothing is reported damaged")

## What a full device does to a write: the file is made, and takes half of it.
## Nothing reports it -- the engine prints an error and carries on.
func _half_of_it(path: String, bytes: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	@warning_ignore("integer_division")
	f.store_buffer(bytes.slice(0, bytes.size() / 2))
	f.close()

func test_a_write_that_comes_out_short_does_not_replace_the_store() -> void:
	var store := _open()
	store.set_item("crow_save_Saemi", "{\"coins\":7}")
	store.flush_now()
	var before := _read(STORE)
	store._put = _half_of_it
	store.set_item("crow_save_Saemi", "{\"coins\":8}")
	store.flush_now()
	assert_eq(_read(STORE), before, "the last complete store is still on disk, byte for byte")
	assert_true(not FileAccess.file_exists(STORE + ".tmp"), "the short temp file is not left behind")
	assert_true(store._dirty, "the write is still owed")
	# Room again: what was being held in memory is written by the next flush.
	store._put = Callable()
	store.flush_now()
	assert_true(not store._dirty, "and paid once it fits")
	assert_eq(_open().get_item("crow_save_Saemi"), "{\"coins\":8}", "the next launch reads it")
	assert_eq(_corrupt_copies().size(), 0, "nothing was ever damaged")

func test_no_store_at_all_is_a_new_device_not_an_error() -> void:
	var store := _open()
	assert_eq(store.get_item("anything"), null, "empty")
	assert_eq(_corrupt_copies().size(), 0, "nothing set aside")

func test_zz_leaves_nothing_behind() -> void:
	# Last by name: the scratch files and the scratch instance go with the suite.
	_reset()
	assert_eq(DirAccess.open(DIR).get_files().size(), 0, "scratch directory is empty")
