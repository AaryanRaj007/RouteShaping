# Local change to this plugin

This folder is the Godot RL Agents plugin (https://github.com/edbeeching/godot_rl_agents_plugin,
MIT, see LICENSE), with one change: two lines added to `sync.gd`, in `handle_message()`.

```gdscript
	var message = _get_dict_json_message()
	if message == null:  # Python went away; the game is already quitting
		return false
```

Without them the game crashed on a null message when Python closed the connection at
shutdown. Nothing else in the plugin is changed.
