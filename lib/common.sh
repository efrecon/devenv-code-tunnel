#!/bin/sh

# Note: This is a library, not a standalone script. It is meant to be sourced
# from other scripts.


# Source an environment file. Re-initialise the logging system in case the
# variables controlling logging (level and output) would have been changed.
read_envfile() {
  if [ -f "$1" ]; then
    debug "Reading environment file: %s" "$1"
    # shellcheck source=/dev/null
    . "$1"
    log_init "${2:-}"
  fi
}


# shellcheck disable=SC2120 # Take none or one argument
to_lower() {
  if [ -z "${1:-}" ]; then
    tr '[:upper:]' '[:lower:]'
  else
    printf %s\\n "$1" | to_lower
  fi
}

# shellcheck disable=SC2120 # Take none or one argument
to_upper() {
  if [ -z "${1:-}" ]; then
    tr '[:lower:]' '[:upper:]'
  else
    printf %s\\n "$1" | to_upper
  fi
}

# Check if the argument is a true value. The following are considered true: 1,
# true, yes, y, on, t (case insensitive).
is_true() {
  case "$(to_lower "${1:-}")" in
    1 | true | yes | y | on | t) return 0;;
    *) return 1;;
  esac
}


# Print the first symbolic link found in the path $1 or its parents, walking up
# until the directory $2, included, or the root directory. Return 1 when there
# is none. Stops at / and . as well, in case $2 is not a canonical path.
path_link() {
  _pl_path=$1
  while true; do
    if [ -L "$_pl_path" ]; then
      printf '%s\n' "$_pl_path"
      unset _pl_path
      return 0
    fi
    case "$_pl_path" in
      "${2:-/}" | / | .) break;;
    esac
    _pl_path=$(dirname "$_pl_path")
  done
  unset _pl_path
  return 1
}


# Find the executable passed as an argument in the PATH variable and print it if
# it is not the second argument, typically $0. This will not work if there is a
# directory containing a line break in the PATH (but... why?!)
find_exec() {
  [ -z "$1" ] && error "find_exec: no command given"
  if command -v "$1" >/dev/null; then
    if [ -z "${2:-}" ]; then
      # shellcheck disable=SC2046 # We want to expand the command
      command -v "$1"
    elif [ "$(command -v "$1")" != "$2" ]; then
      command -v "$1"
    fi
  fi
}


# Download the URL passed as first argument to the file passed as second.
# Defaults to stdout if no file. curl cannot rewind stdout between retries, so
# stdout downloads go through a temporary file, printed once complete.
download() {
  [ -z "$1" ] && error "download: no url given"
  debug "Downloading %s" "$1"
  if [ -n "${2:-}" ] && [ "$2" != "-" ]; then
    ${INSTALL_OPTIMIZE:-} curl -fsSL "$1" --retry 5 --retry-all-errors --output "$2"
    return
  fi
  _dl_tmp=$(mktemp)
  if ${INSTALL_OPTIMIZE:-} curl -fsSL "$1" --retry 5 --retry-all-errors --output "$_dl_tmp"; then
    cat "$_dl_tmp"
    rm -f "$_dl_tmp"
    unset _dl_tmp
  else
    _dl_ret=$?
    rm -f "$_dl_tmp"
    unset _dl_tmp
    return "$_dl_ret"
  fi
}


assert_version() {
  if printf %s\\n "${1:-}" | grep -qE '^[0-9]+(\.[0-9]+){0,}$'; then
    return 0
  else
    error "Version ${1:-} is not a valid version number"
  fi
}


# Print $1 (default 16) random characters from the tr set at $2 (default
# alphanumerical). Read bounded chunks of random bytes: with tr reading all of
# /dev/urandom, head would close the pipe early, and tr would be killed by
# SIGPIPE, failing callers using pipefail.
generate_random() {
  _gr=
  while [ "${#_gr}" -lt "${1:-16}" ]; do
    _gr=${_gr}$(head -c 64 /dev/urandom | LC_ALL=C tr -dc "${2:-"a-zA-Z0-9"}")
  done
  printf %s "$_gr" | cut -c "1-${1:-16}" | tr -d '\n'
  unset _gr
}


find_inpath() {
  [ -z "$1" ] && error "find_inpath: no bin given"
  _prg=$1; shift
  if command -v "$_prg" >/dev/null; then
    command -v "$_prg"
    return 0
  else
    while [ "$#" != 0 ]; do
      trace "Checking ${1%/}/bin/${_prg}"
      if [ -x "${1%/}/bin/${_prg}" ]; then
        printf "%s\n" "${1%/}/bin/${_prg}"
        return 0
      fi
      shift
    done
  fi
  warn "Cannot find %s in PATH: %s or standard locations" "$_prg" "$PATH"
}


# Export all variables that start with a prefix so that they are available
# to subprocesses
export_varset() {
  [ -z "$1" ] && error "export_varset: no var prefix given"
  while IFS= read -r varname; do
    # No variable with that prefix gives an empty line.
    [ -z "$varname" ] && continue
    # shellcheck disable=SC2163 # We want to export the name of the variable
    export "$varname"
  done <<EOF
$(_varset_names "$1")
EOF
}

unset_varset() {
  [ -z "$1" ] && error "unset_varset: no var prefix given"
  while IFS= read -r varname; do
    [ -z "$varname" ] && continue
    # shellcheck disable=SC2163 # We want to unset the name of the variable
    unset "$varname"
  done <<EOF
$(_varset_names "$1")
EOF
}

# Print the names of the variables starting with the prefix passed as an
# argument, followed by an underscore.
_varset_names() {
  set | sed -n -E "s/^(${1}_[A-Za-z0-9_]*)=.*/\\1/p"
}


check_int() {
  [ -z "${1:-}" ] && error "check_int: No integer argument given"
  while [ "$#" -gt 0 ]; do
    if ! printf %s\\n "$1" | grep -qE '^-?[0-9]+$'; then
      error "check_int: %s is not a valid integer" "$1"
    fi
    shift
  done
}

retry() {
  OPTIND=1
  _max_retries=5
  _wait_time=2
  while getopts "m:w:" opt; do
    case $opt in
      m) _max_retries="$OPTARG";;
      w) _wait_time="$OPTARG";;
      *) error "Invalid option: -$OPTARG";;
    esac
  done
  shift $((OPTIND - 1))
  [ "$#" -eq 0 ] && error "retry: No command given to retry"

  _count=0
  while [ "$_count" -lt "$_max_retries" ]; do
    if "$@"; then
      return 0
    fi
    _count=$((_count + 1))
    debug "Command failed, retrying (%d/%d) in %d seconds..." "$_count" "$_max_retries" "$_wait_time"
    sleep "$_wait_time"
  done

  error "Command '%s' failed after %d retries" "$*" "$_max_retries"
}
