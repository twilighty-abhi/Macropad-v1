#!/bin/sh
# Precompile the firmware's library modules to .mpy (CircuitPython 10.x).
# code.py is compiled on the pad at every boot and must stay small; the
# screensavers, boot animation and profile loader ship as bytecode instead.
#
#   ./build_mpy.sh /path/to/mpy-cross        or   MPY_CROSS=/path/to/mpy-cross ./build_mpy.sh
#
# mpy-cross must match the pad's CircuitPython major version (10.x); Adafruit
# publishes builds at https://adafruit-circuit-python.s3.amazonaws.com/index.html?prefix=bin/mpy-cross/
# Copy the resulting *.mpy files to CIRCUITPY/lib/.
set -eu
MPY_CROSS="${1:-${MPY_CROSS:-}}"
if [ -z "$MPY_CROSS" ]; then
    echo "usage: $0 /path/to/mpy-cross   (or set MPY_CROSS)" >&2
    exit 2
fi
case "$("$MPY_CROSS" --version 2>&1)" in
    *"CircuitPython 10."*) ;;
    *) echo "warning: $MPY_CROSS is not a CircuitPython 10.x mpy-cross: $("$MPY_CROSS" --version 2>&1)" >&2 ;;
esac
cd "$(dirname "$0")"
for m in screensaver profile_loader padfs; do
    # run from this folder with a bare file name so no local path is stored in the .mpy
    "$MPY_CROSS" -O1 -s "$m.py" "$m.py" -o "$m.mpy"
    echo "$m.mpy $(wc -c < "$m.mpy" | tr -d ' ') bytes"
done
