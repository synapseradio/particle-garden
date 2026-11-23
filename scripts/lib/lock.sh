# The single-instance lock ./enter and ./leave share.
#
# shellcheck shell=bash
# shellcheck disable=SC2329

# The lock this process holds; empty means none.
LOCK_DIR=''

# enter holds the lock across `just be`: a concurrent build corrupts the staticRead
# inputs, and leave would uninstall under a live install.
function acquire_lock() {
  if [ -n "${dry_run-}" ]; then
    return 0
  fi

  local lock
  lock="$(state_dir)/particle-garden.lock"

  if ! mkdir "${lock}" 2>/dev/null; then
    local pid
    pid="$(cat "${lock}/pid" 2>/dev/null || true)"
    if [ -n "${pid}" ] && kill -0 "${pid}" 2>/dev/null; then
      script_exit "A garden is being installed or is already running (process ${pid}). Finish or stop that one first." 5
    fi
    rm -rf "${lock}"
    if ! mkdir "${lock}" 2>/dev/null; then
      script_exit "Couldn't take the lock at ${lock}." 5
    fi
  fi

  printf '%s\n' "$$" > "${lock}/pid"
  # shellcheck disable=SC2034
  LOCK_DIR="${lock}"
}

# vim: ft=bash ts=2 sw=2 sts=2 et
