#!/bin/sh
# LupoUsbDriver - integration test in an emulated Amiga (FS-UAE + AROS ROM).
#
# Boots an A1200 with the AROS Kickstart replacement built into FS-UAE (no
# copyrighted ROM needed) from a host directory used as hard disk, runs
#   mousepos; lupousbd UNIT=1 TIMEOUT=n; mousepos
# and prints the log. Unit 1 of lupovirt.device moves the virtual mouse, so
# the pointer position must change if USB events reach input.device.
#
# Needs: fs-uae, xvfb-run, and the Amiga binaries (make docker-amiga).
# usage: [KICKSTART=rom] tests/emu/run.sh [seconds of emulation]
# KICKSTART: a Kickstart ROM image to use instead of the AROS ROM built into
# FS-UAE (e.g. third_party/rom/kick31-a1200.rom, not redistributable).
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
EMU=$ROOT/build/emu
HD=$EMU/hd
SECS=${1:-90}

rm -rf "$EMU"
mkdir -p "$HD/C" "$HD/Devs" "$HD/S"
cp "$ROOT/build/amiga/Devs/lupovirt.device" "$HD/Devs/"
cp "$ROOT/build/amiga/C/lupousbd" "$ROOT/build/amiga/C/mousepos" "$HD/C/"
# CI artifacts lose the x bit; the directory hard disk maps it to the
# Amiga 'e' protection flag
chmod +x "$HD/C/"* "$HD/Devs/"*

# The first line writes to the console: Kickstart 3.x opens the boot CLI
# window (and so the Workbench screen, which Intuition needs to move the
# pointer) only at the first output. AROS opens it at boot anyway.
cat > "$HD/S/Startup-Sequence" <<'EOF'
C:mousepos boot
C:mousepos before >SYS:emu.log
C:lupousbd UNIT=0 TIMEOUT=5 NOINPUT VERBOSE LOG=SYS:emu-1-idle.log
C:lupousbd UNIT=1 TIMEOUT=5 NOINPUT VERBOSE LOG=SYS:emu-2-demo.log
C:lupousbd UNIT=1 TIMEOUT=8 VERBOSE LOG=SYS:emu-3-input.log
C:mousepos after >>SYS:emu.log
EOF

cat > "$EMU/test.fs-uae" <<EOF
[fs-uae]
amiga_model = A1200
fast_memory = 8192
hard_drive_0 = $HD
hard_drive_0_label = LupoTest
fullscreen = 0
automatic_input_grab = 0
initial_input_grab = 0
video_sync = 0
accuracy = 1
uae_cpu_speed = real
uae_cpu_cycle_exact = true
serial_port = $EMU/ttyAmiga
log_autoscale = 0
EOF
if [ -n "$KICKSTART" ]; then
    [ -f "$KICKSTART" ] || { echo "no such Kickstart ROM: $KICKSTART"; exit 1; }
    echo "kickstart_file = $(cd "$(dirname "$KICKSTART")" && pwd)/$(basename "$KICKSTART")" >> "$EMU/test.fs-uae"
    echo "using Kickstart ROM $KICKSTART"
fi

cd "$EMU"
# Amiga serial port -> pseudo terminal -> serial.log (debug output of the
# device: KPutStr). FS-UAE needs a tty, not a plain file.
socat -u pty,raw,echo=0,link="$EMU/ttyAmiga" "OPEN:$EMU/serial.log,creat,append" &
SOCAT=$!
sleep 1
# The emulator never exits by itself: stop it when the last command of the
# Startup-Sequence has written its line, or after SECS seconds.
HOME=$EMU xvfb-run -a fs-uae "$EMU/test.fs-uae" >"$EMU/fs-uae.out" 2>&1 &
EMUPID=$!
t=0
while [ $t -lt "$SECS" ] && ! grep -q "mousepos after" "$HD/emu.log" 2>/dev/null; do
    sleep 2; t=$((t + 2))
done
sleep 2
pkill -f "fs-uae $EMU/test.fs-uae" 2>/dev/null || true
wait $EMUPID 2>/dev/null || true
kill $SOCAT 2>/dev/null || true
echo "emulator stopped after ${t}s"

[ -f "$HD/emu.log" ] || { echo "no log: the test did not run"; tail -20 "$EMU/fs-uae.out"; exit 1; }
for f in "$HD"/emu*.log; do
    echo "=== $(basename "$f") (Amiga side) ==="
    cat "$f"
done
echo "=== serial (device debug output, after boot) ==="
tr -d '\r' < "$EMU/serial.log" 2>/dev/null | sed -n '/lupousb/,$p' | grep -v TaskRes | head -60 || true

# ---------------------------------------------------------------- verdict
fail=0
check() { if eval "$2"; then echo "PASS: $1"; else echo "FAIL: $1"; fail=1; fi; }
for run in 1-idle 2-demo 3-input; do
    f="$HD/emu-$run.log"
    n=$(grep -c 'bound to' "$f" 2>/dev/null || true)
    check "$run: 5 devices enumerated and bound (found ${n:-0})" "[ '${n:-0}' -eq 5 ]"
    check "$run: clean shutdown" "grep -q 'device addr 1 removed' '$f' 2>/dev/null"
done
before=$(sed -n 's/^mousepos before: //p' "$HD/emu.log")
after=$(sed -n 's/^mousepos after: //p' "$HD/emu.log")
check "USB mouse moved the Intuition pointer ($before -> $after)" \
    "[ -n '$after' ] && [ '$before' != '$after' ]"
exit $fail
