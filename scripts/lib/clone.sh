# What "this directory holds the Particle Garden clone" means to enter and leave.
#
# shellcheck shell=bash
# shellcheck disable=SC2329

function is_clone() {
  local dir="$1"
  git -C "${dir}" rev-parse --git-dir >/dev/null 2>&1 \
    && [ -f "${dir}/particle_garden.nimble" ] \
    && [ -f "${dir}/justfile" ]
}

# vim: ft=bash ts=2 sw=2 sts=2 et
