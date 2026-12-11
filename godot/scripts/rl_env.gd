## Root of scenes/mountain_rl.tscn: the mountain (instanced, unchanged) with `agents`
## AI trucks in one physics world, plus the Godot RL Agents Sync node.
## Trucks don't touch each other (they are on layer 2 and only collide with layer 1),
## so each truck is an independent PPO environment; a world costs ~105 us per step
## however many trucks it holds, so more trucks per world is cheaper.
##
## The training knobs that live in Godot are the exports below. The command line can
## override them (python/mtrl.py passes these): --agents=N --action_repeat=N
## --episode_seconds=S --env_seed=N, and from mountain_v5 on --pb=<dir> (the PB memory,
## python/pb.py) and --practice=<share> (mid-lap practice starts; 0 for evaluation);
## from mountain_v7 the record categories: --pb_standard=<dir> --pb_back_edge=<dir> (a PB each),
## --pb_reward_only=1 (no PB observations), --start_mix=a,b,c (shares of training-spread,
## back-edge and elsewhere spawns) and --practice_from=back_edge (whose PB gives practice starts),
## --fixed_starts=1 (evaluation: every reset gives each truck the same spawn)
extends Node3D

const TruckAI = preload("res://scripts/truck_ai.gd")
const LapManager = preload("res://scripts/lap_manager.gd")
const TruckScene = preload("res://scenes/truck.tscn")
const PBMemory = preload("res://scripts/pb_memory.gd")

@export var agents := 4
@export var action_repeat := 3       ## physics steps per decision (60 Hz physics: 20 decisions/s)
@export var episode_seconds := 180.0  ## episode time limit, counted from the reset
@export var spawn_jitter_m := 3.0    ## random start offset inside the spawn area, each way
@export var spawn_jitter_deg := 15.0  ## random start heading, each way

var ais: Array = []


func _ready() -> void:
	var args := {}
	for a in OS.get_cmdline_args() + OS.get_cmdline_user_args():
		var kv := a.lstrip("-").split("=", true, 1)
		if kv.size() == 2:
			args[kv[0]] = kv[1]
	agents = int(args.get("agents", agents))
	action_repeat = int(args.get("action_repeat", action_repeat))
	episode_seconds = float(args.get("episode_seconds", episode_seconds))
	var env_seed := int(args.get("env_seed", 1))
	PBMemory.dir = args.get("pb", PBMemory.dir)  # mountain_v5 on: the PB memory (59 observations)
	var practice := float(args.get("practice", 0.0))  # share of practice (mid-lap) starts
	var vary := float(args.get("vary", 0.0))  # mountain_v6: share of crest practice starts varied widely
	for cat in LapManager.CATEGORIES:  # mountain_v7: one PB per record category
		var key: String = "pb_" + cat.replace(" ", "_")
		if args.has(key):
			PBMemory.dirs[cat] = args[key]
	PBMemory.observe = args.get("pb_reward_only", "0") != "1"
	var start_mix := PackedFloat32Array()
	if args.has("start_mix"):
		for x in args.start_mix.split(","):
			start_mix.append(float(x))
	var practice_from: String = args.get("practice_from", "standard").replace("_", " ")
	if has_node("Sync"):  # tests run without it
		$Sync.action_repeat = action_repeat  # Sync also reads --action_repeat itself

	var mountain := $Mountain
	var first: RigidBody3D = mountain.get_node("Truck")
	var first_laps: LapManager = mountain.get_node("LapManager")
	var spawn_area: Area3D = mountain.get_node("SpawnArea")
	var summit: Vector3 = mountain.get_node("SummitArea").global_position
	var spawn := first.global_transform
	for i in agents:
		var truck := first
		var laps := first_laps
		if i > 0:
			truck = TruckScene.instantiate()
			truck.name = "Truck%d" % i
			mountain.add_child(truck)
			truck.global_transform = spawn
			laps = LapManager.new()
			laps.name = "LapManager%d" % i
			laps.truck = truck
			laps.spawn_area = spawn_area
			laps.goal_area = first_laps.goal_area
			laps.map_half_size = first_laps.map_half_size
			mountain.add_child(laps)
		truck.player_controlled = false
		laps.records_path = ""  # training never touches the player's records
		laps.time_limit = episode_seconds
		var ai := TruckAI.new()
		ai.name = "AI%d" % i
		ai.truck = truck
		ai.laps = laps
		ai.terrain = mountain.get_node("Terrain3D")
		ai.summit = summit
		ai.spawn = spawn
		ai.spawn_jitter_m = spawn_jitter_m
		ai.spawn_jitter_deg = spawn_jitter_deg
		ai.episode_seconds = episode_seconds
		ai.practice = practice
		ai.vary = vary
		ai.start_mix = start_mix
		ai.practice_from = practice_from
		ai.rng.seed = env_seed * 1000 + i
		if args.get("fixed_starts", "0") == "1":  # evaluation: the same spawns at every reset
			ai.fixed_seed = env_seed * 1000 + i
		add_child(ai)
		ai.setup()
		ais.append(ai)
