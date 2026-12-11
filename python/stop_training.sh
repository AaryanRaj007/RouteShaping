#!/bin/zsh
# Stop a training run cleanly: it saves a checkpoint, then exits. Resume with start_training.sh.
#   python/stop_training.sh <name>
cd "${0:A:h}/.." || exit 1
PID_FILE="runs/$1/train.pid"
[[ -n "$1" && -f "$PID_FILE" ]] || { echo "no running training called '$1' (no $PID_FILE)"; exit 1; }
PID=$(cat "$PID_FILE")
kill -INT "$PID" 2>/dev/null || { echo "pid $PID is not running"; rm -f "$PID_FILE"; exit 1; }
echo "stopping $1 (pid $PID), saving a checkpoint..."
for i in {1..120}; do
  kill -0 "$PID" 2>/dev/null || { tail -n 2 "runs/$1/train.log"; exit 0; }
  sleep 1
done
echo "still running after 2 minutes; force it with: kill -9 $PID"
exit 1
