#!/bin/sh

# Shell sanity. Stop on errors, undefined variables and pipeline errors.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Absolute location of the script where this script is located.
INSTALL_ROOTDIR=$( cd -P -- "$(dirname -- "$(command -v -- "$(realpath "$0")")")" && pwd -P )

# Hurry up and find the libraries
for lib in log common install system; do
  for d in ../../lib ../lib lib; do
    if [ -d "${INSTALL_ROOTDIR}/$d" ] && [ -f "${INSTALL_ROOTDIR}/$d/${lib}.sh" ]; then
      # shellcheck disable=SC1090
      . "${INSTALL_ROOTDIR}/$d/${lib}.sh"
      break
    fi
  done
done


# All following vars have defaults here, but will be set and inherited from
# calling install.sh script in the normal case.
: "${INSTALL_VERBOSE:=0}"
: "${INSTALL_LOG:=2}"
: "${INSTALL_PREFIX:="/usr/local"}"
: "${INSTALL_USER_PREFIX:="${HOME}/.local"}"
: "${INSTALL_TARGET:="user"}"
: "${INSTALL_USER:="coder"}"

: "${INSTALL_KUBECTL_VERSION:="1.37.3"}"
: "${INSTALL_KUBECTL_URL:="https://dl.k8s.io/release/v${INSTALL_KUBECTL_VERSION}/bin/$(get_os)/$(get_golang_arch)/kubectl"}"
: "${INSTALL_KUBECTL_SUMS:="${INSTALL_KUBECTL_URL}.sha256"}"

# k9s names its releases with a capitalised OS.
: "${INSTALL_K9S_VERSION:="0.51.0"}"
: "${INSTALL_K9S_URL:="https://github.com/derailed/k9s/releases/download/v${INSTALL_K9S_VERSION}/k9s_$(uname)_$(get_golang_arch armv7l armv7).tar.gz"}"
: "${INSTALL_K9S_SUMS:="https://github.com/derailed/k9s/releases/download/v${INSTALL_K9S_VERSION}/checksums.sha256"}"

: "${INSTALL_HELM_VERSION:="4.3.2"}"
: "${INSTALL_HELM_URL:="https://get.helm.sh/helm-v${INSTALL_HELM_VERSION}-$(get_os)-$(get_golang_arch).tar.gz"}"
: "${INSTALL_HELM_SUMS:="${INSTALL_HELM_URL}.sha256sum"}"

: "${INSTALL_KIND_VERSION:="0.33.0"}"
: "${INSTALL_KIND_URL:="https://github.com/kubernetes-sigs/kind/releases/download/v${INSTALL_KIND_VERSION}/kind-$(get_os)-$(get_golang_arch)"}"
: "${INSTALL_KIND_SUMS:="${INSTALL_KIND_URL}.sha256sum"}"

# krew is per user, empty root means krew's default: ~/.krew of INSTALL_USER.
: "${INSTALL_KREW_VERSION:="0.5.0"}"
: "${INSTALL_KREW_URL:="https://github.com/kubernetes-sigs/krew/releases/download/v${INSTALL_KREW_VERSION}/krew-$(get_os)_$(get_golang_arch).tar.gz"}"
: "${INSTALL_KREW_SUMS:="${INSTALL_KREW_URL}.sha256"}"
: "${INSTALL_KREW_ROOT:=""}"

log_init INSTALL


# Print the checksum at URL $1, a file holding the bare hash without a file
# name. Fail when empty, as an empty checksum would skip verification.
bare_checksum() {
  _bc_sum=$(download "$1")
  [ -z "$_bc_sum" ] && error "No checksum found at %s" "$1"
  printf %s\\n "$_bc_sum"
  unset _bc_sum
}


# Decide target directory for the installations, based on the INSTALL_TARGET
# preference.
[ "$INSTALL_TARGET" = "user" ] \
  && BINDIR="${INSTALL_USER_PREFIX}/bin" \
  || BINDIR="${INSTALL_PREFIX}/bin"

debug "Installing kubectl in %s..." "$BINDIR"
sum=$(bare_checksum "$INSTALL_KUBECTL_SUMS")
bin=$(internet_bin_installer "$INSTALL_KUBECTL_URL" "$BINDIR" kubectl "$sum")
verbose "Installed kubectl %s" "$("$bin" version --client | head -n 1)"

debug "Installing k9s in %s..." "$BINDIR"
bin=$(internet_bintgz_installer "$INSTALL_K9S_URL" "$BINDIR" k9s "$INSTALL_K9S_SUMS")
verbose "Installed k9s %s" "$("$bin" version --short | head -n 1)"

debug "Installing helm in %s..." "$BINDIR"
bin=$(internet_bintgz_installer "$INSTALL_HELM_URL" "$BINDIR" helm "$INSTALL_HELM_SUMS")
verbose "Installed helm %s" "$("$bin" version --short)"

debug "Installing kind in %s..." "$BINDIR"
bin=$(internet_bin_installer "$INSTALL_KIND_URL" "$BINDIR" kind "$INSTALL_KIND_SUMS")
verbose "Installed kind %s" "$("$bin" version)"

# The release only bootstraps krew, which then installs itself under the root of
# the user, as plugins are per user. krew fetches its plugin index with git.
if [ "$INSTALL_TARGET" != "user" ] || [ -z "$INSTALL_USER" ]; then
  warn "krew is per user, not installed for target %s" "$INSTALL_TARGET"
elif ! command_present git; then
  warn "git command not found, krew not installed"
else
  USR=$(printf %s\\n "$INSTALL_USER" | cut -d: -f1)
  [ -z "$INSTALL_KREW_ROOT" ] && INSTALL_KREW_ROOT="$(home_dir "$USR")/.krew"
  debug "Installing krew in %s for %s..." "$INSTALL_KREW_ROOT" "$USR"
  sum=$(bare_checksum "$INSTALL_KREW_SUMS")
  # The bootstrap runs as the user, out of a directory that root may own.
  tmpd=$(mktemp -d -t krew.XXXXXX)
  chmod a+rx "$tmpd"
  bin=$(internet_bintgz_installer "$INSTALL_KREW_URL" "$tmpd" krew "$sum" 'krew-*')
  as_user "$USR" env KREW_ROOT="$INSTALL_KREW_ROOT" "$bin" install krew
  rm -rf "$tmpd"
  verbose "Installed krew %s" \
    "$(as_user "$USR" env KREW_ROOT="$INSTALL_KREW_ROOT" "${INSTALL_KREW_ROOT}/bin/kubectl-krew" version |
        grep GitTag)"
fi
