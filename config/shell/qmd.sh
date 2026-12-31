# shellcheck shell=bash
# qmd: route the CLI's index upkeep through the persistent qmd-serve daemon so
# heavy models stay warm across invocations instead of cold-loading per call.
# Linux only: no other host runs a daemon or holds an index.
#
# Low-vram mode disposes and reloads heavy models one at a time (peak ~2.6 GB
# vs ~5.4 GB).
if [ "$(uname)" = "Linux" ]; then
  export QMD_REMOTE_URL=http://127.0.0.1:7832
  export QMD_LOW_VRAM=1
fi
