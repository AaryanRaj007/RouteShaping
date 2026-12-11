#!/bin/zsh
# Start, or resume from its newest checkpoint, a training run in the background.
# It keeps running after you close the terminal or Claude Code (caffeinate keeps the Mac awake).
#   python/start_training.sh <name> [total_steps] [more train.py options, e.g. --init ... --lr 1e-4 3e-5]
cd "${0:A:h}/.." || exit 1
[[ -n "$1" ]] || { echo "usage: python/start_training.sh <name> [total_steps] [train.py options]"; exit 1; }
args=(--name "$1" --background)
shift
[[ "$1" == <-> ]] && { args+=(--steps "$1"); shift; }
exec python/.venv/bin/python python/train.py "${args[@]}" "$@"
