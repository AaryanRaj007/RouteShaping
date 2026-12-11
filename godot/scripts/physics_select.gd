## Which truck physics this game runs: "classic" (scenes/truck_tuning.tres, every champion up
## to mountain_v7) or "pro_v1" (scenes/truck_tuning_pro.tres). Chosen once per game with
## --physics=classic|pro (after "--" on the command line); training passes --physics=pro_v1.
## Every truck picks its tuning here (truck.gd), and records, ghosts, replays, data files and
## checkpoints store the version. Files without one are classic. Changelog: docs/physics.md.
extends RefCounted

const CLASSIC := "classic"
const PRO := "pro_v1"
const VERSIONS := [CLASSIC, PRO]
const TUNING := {CLASSIC: "res://scenes/truck_tuning.tres", PRO: "res://scenes/truck_tuning_pro.tres"}

static var _version := ""


## The version chosen for this game.
static func version() -> String:
	if _version == "":
		_version = CLASSIC
		for a in OS.get_cmdline_user_args() + OS.get_cmdline_args():
			if a.begins_with("--physics="):
				_version = normalize(a.get_slice("=", 1))
	return _version


## Tests and tools: choose it in code.
static func set_version(v: String) -> void:
	_version = normalize(v)


## "pro" and "pro_v1" are pro_v1; empty or unknown is classic.
static func normalize(v) -> String:
	var s := str(v).strip_edges().to_lower()
	if s == "pro" or s == PRO:
		return PRO
	return CLASSIC


## The tuning a truck should use: the chosen version's, unless it was given another on purpose
## (a tuning resource that is not one of the two presets, e.g. a test's duplicate).
static func tuning_for(current: Resource) -> Resource:
	if current != null and current.resource_path not in TUNING.values():
		return current
	return load(TUNING[version()])


## Suffix for per-version files: "" for classic (old file names stay), "_pro_v1" for pro.
static func suffix(v := "") -> String:
	var ver := version() if v == "" else normalize(v)
	return "" if ver == CLASSIC else "_" + ver
