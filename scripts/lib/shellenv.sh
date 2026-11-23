# The Homebrew shellenv block's location and the fence ./enter writes so ./leave
# can excise exactly it.
#
# shellcheck shell=bash
# shellcheck disable=SC2329

# shellcheck disable=SC2034
ZPROFILE_MARK_START='# >>> particle-garden enter >>>'
# shellcheck disable=SC2034
ZPROFILE_MARK_END='# <<< particle-garden enter <<<'

# ENTER_ZPROFILE overrides it (test seam).
function zprofile_path() {
  printf '%s\n' "${ENTER_ZPROFILE:-${HOME}/.zprofile}"
}

# vim: ft=bash ts=2 sw=2 sts=2 et
