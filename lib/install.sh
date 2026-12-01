#!/bin/sh


# Encode $1 as a URL-safe string, replacing special characters with % hex codes.
# $2 is the set of characters not to encode (default: A-Za-z0-9._~-)
url_encode() {
  _ue_str="$1"
  _ue_safe="${2:-"A-Za-z0-9._~-"}"
  _ue_encoded=""
  while [ -n "$_ue_str" ]; do
    _ue_char="${_ue_str%"${_ue_str#?}"}"
    _ue_str="${_ue_str#?}"
    # shellcheck disable=SC2254
    case "$_ue_char" in
      [${_ue_safe}]) _ue_encoded="${_ue_encoded}${_ue_char}" ;;
      *) _ue_encoded="${_ue_encoded}$(LC_ALL=C printf '%%%02X' "'${_ue_char}")" ;;
    esac
  done
  printf '%s' "$_ue_encoded"
  unset _ue_str _ue_safe _ue_encoded _ue_char || true
}


# Verify that file at $1 has sha512/sha256 checksum $2. When $3 is present, it
# is used to provide a description of the file. When $4 is present, it is the
# mode to use for the file (otherwise text mode is used, which should work in
# most cases). When no checksum is provided, a warning is issued.
checksum() {
  [ -z "$1" ] && error "checksum: no file given"
  if [ -n "${2:-}" ]; then
    if [ "$(printf %s "$2" | wc -c)" = "128" ]; then
      _sum=sha512
    elif [ "$(printf %s "$2" | wc -c)" = "64" ]; then
      _sum=sha256
    else
      error "checksum: invalid checksum length"
    fi
    if ! printf "%s %s%s\n" "$2" "${4:-" "}" "$1" | "${_sum}sum" -c - >/dev/null; then
      rm -f "$1"
      error "Checksum mismatch for ${3:-$1}"
    else
      trace "Checksum verified for ${3:-$1}"
    fi
  else
    warn "No checksum provided for ${3:-$1}. Skipping verification."
  fi
  unset _sum || true
}


# Print the uid:gid owning directory $1, or its closest existing parent.
dir_ownership() {
  [ -z "$1" ] && error "dir_ownership: no directory given"
  if [ -d "$1" ]; then
    stat -c %u:%g "$1"
  else
    dir_ownership "$(dirname "$1")"
  fi
}


# Print the extension of the file at the end of the URL passed as an argument,
# without the leading dot. Query strings and fragments are ignored. Prints
# nothing when there is no (sensible) extension.
url_extension() {
  _ue_base=$(basename "${1%%[?#]*}")
  case "$_ue_base" in
    *.*) printf %s\\n "${_ue_base##*.}" | grep -E '^[A-Za-z0-9]+$' || true;;
  esac
  unset _ue_base || true
}


# Print the name passed as an argument without its .tar.gz or .tgz extension.
tgz_stem() {
  _ts_name=${1%.tar.gz}
  printf %s\\n "${_ts_name%.tgz}"
  unset _ts_name || true
}


# $1 name of file at remote location
# $2 URL where to find checksums
# $3 local file to check (empty: same as $1)
# $4 nickname of the file for log output and info (empty: same as $3)
internet_checksum() {
  [ -z "$1" ] && error "internet_checksum: no remote file name given"
  [ -z "$2" ] && error "internet_checksum: no url given"
  debug "Verifying checksum for %s using %s" "$1" "$2"
  _tmp_sums=$(mktemp_ext checksums txt)
  # Remove non-printable characters to avoid issues with Windows line endings
  # and bogus content from some PowerShell hashes.
  download "$2" | LC_ALL=C tr -cd '\n\040-\176' > "$_tmp_sums"

  # Note we pick the first checksum we find and do not enforce it to be at the
  # beginning. This allows to support checksums that would be embedded in HTML
  # (release) notes, e.g. cloudflared.
  trace "Searching for checksum for %s in %s" "$1" "$_tmp_sums"
  _sum=$(grep -F "$1" "$_tmp_sums" | head -n 1 | grep -Eo '[0-9a-fA-F]{64}' || :)
  [ -z "$_sum" ] && _sum=$(grep -F "$1" "$_tmp_sums" | head -n 1 | grep -Eo '[0-9a-fA-F]{128}' || :)

  rm -f "$_tmp_sums"
  if [ -z "$_sum" ]; then
    error "Checksum not found for $1 in $2"
  fi

  checksum "${3:-$1}" "$_sum" "${4:-${3:-$1}}"
}


# Install a script from the internet. This is a convenience function that
# generates a log line to make this more apparent.
internet_script_installer() {
  [ -z "$1" ] && error "internet_script_installer: no url given"
  # Keep the extension of the script, if any, at the end of the temporary file.
  _script_ext=$(url_extension "$1")
  _tmp_script=${2:-"$(basename "${1%%[?#]*}")"}
  [ -n "$_script_ext" ] && _tmp_script=${_tmp_script%."$_script_ext"}
  _tmp_script=$(mktemp_ext "$_tmp_script" "$_script_ext")
  download "$1" "$_tmp_script" || error "Cannot download %s" "$1"
  if [ -n "${3:-}" ]; then
    checksum "$_tmp_script" "$3" "$2"
  fi
  verbose "Running script %s, downloaded from %s" "$_tmp_script" "$1"
  shift 3
  _ret=0
  if head -n 1 "$_tmp_script" | grep -qE '^#!'; then
    # If the script starts with a shebang, run it directly
    chmod a+rx "$_tmp_script"
    if ${INSTALL_OPTIMIZE:-} "$_tmp_script" "$@"; then
      trace "Script at %s executed successfully" "$_tmp_script"
    else
      _ret=$?
      warn "Script at %s failed to execute, returned %d" "$_tmp_script" "$_ret"
    fi
  else
    debug "Running downloaded script $_tmp_script with bash"
    if ${INSTALL_OPTIMIZE:-} bash -- "$_tmp_script" "$@"; then
      trace "Script at %s executed successfully" "$_tmp_script"
    else
      _ret=$?
      warn "Script at %s failed to execute, returned %d" "$_tmp_script" "$_ret"
    fi
  fi
  rm -f "$_tmp_script"
  return $_ret
}


# $1 is the URL to download from.
# $2 is the target directory. Ownership will be respected.
# $3 is the name of the target file. Empty->basename of the URL.
# $4 is the checksum (or URL to) to verify. Empty->no verification.
internet_bin_installer() {
  [ -z "$1" ] && error "internet_bin_installer: no url given"
  [ -z "$2" ] && error "internet_bin_installer: no target directory given"

  # declare shortcuts for the arguments and download the file
  _tgt_bin=${3:-"$(basename "$1")"}
  _ext=$(url_extension "$1")
  _tmp_bin=$(mktemp_ext "${_tgt_bin}" "$_ext")
  download "$1" "$_tmp_bin" || error "Cannot download %s" "$1"

  # Verify checksum if provided
  if [ -n "${4:-}" ]; then
    if printf %s\\n "$4" | grep -qE '^https?://'; then
      internet_checksum "$(basename "$1")" "$4" "$_tmp_bin" "$_tgt_bin"
    else
      checksum "$_tmp_bin" "$4" "$_tgt_bin"
    fi
  fi

  # Copy into destination directory, respecting ownership
  _own=$(dir_ownership "$2")
  if [ "${_own%%:*}" = "0" ]; then
    verbose "Installing %s to %s, as root" "$1" "${2%/}/$_tgt_bin"
    as_root mkdir -p "$2"
    if [ "$_ext" = "gz" ]; then
      as_root gunzip -c "$_tmp_bin" > "${2%/}/$_tgt_bin"
    else
      as_root cp -f "$_tmp_bin" "${2%/}/$_tgt_bin"
    fi
    as_root chmod a+rx "${2%/}/$_tgt_bin"
  else
    verbose "Installing %s to %s" "$1" "${2%/}/$_tgt_bin"
    mkdir -p "$2"
    if [ "$_ext" = "gz" ]; then
      gunzip -c "$_tmp_bin" > "${2%/}/$_tgt_bin"
    else
      cp -f "$_tmp_bin" "${2%/}/$_tgt_bin"
    fi
    chmod a+rx "${2%/}/$_tgt_bin"
  fi
  # When running as root, the binary would be owned by root: give it the owner
  # and group of the target directory instead.
  if [ "$(id -u)" = "0" ]; then
    chown "$_own" "${2%/}/$_tgt_bin"
  fi

  # Clean up and return the path to the target binary
  rm -f "$_tmp_bin"
  printf "%s\n" "${2%/}/$_tgt_bin"
}


# $1 is the URL to download from.
# $2 is the target directory. Ownership will be respected.
# $3 is the name of the target file. Empty->basename of the URL.
# $4 is the checksum (or URL to) to verify. Empty->no verification.
# $5 is the pattern to search for inside the tgz. Empty->same as $3.
internet_bintgz_installer() {
  [ -z "$1" ] && error "internet_bintgz_installer: no url given"
  [ -z "$2" ] && error "internet_bintgz_installer: no target directory given"

  # declare shortcuts for the arguments and download the file
  _tgt_bin=${3:-"$(basename "$1")"}
  _tmp_tgz=$(mktemp_ext "$(tgz_stem "$_tgt_bin")" tar.gz)
  download "$1" "$_tmp_tgz" || error "Cannot download %s" "$1"

  # Verify checksum if provided
  if [ -n "${4:-}" ]; then
    if printf %s\\n "$4" | grep -qE '^https?://'; then
      internet_checksum "$(basename "$1")" "$4" "$_tmp_tgz" "$_tgt_bin"
    else
      checksum "$_tmp_tgz" "$4" "$_tgt_bin"
    fi
  fi

  # Extract to a temporary directory. Do not restore the owners from the
  # archive, as they would be kept when moving the binary in place.
  _tmp_d=$(mktemp -d -t "${_tgt_bin}.XXXXXX")
  tar -C "$_tmp_d" --no-same-owner -zxf "$_tmp_tgz"

  # Find the target binary inside the tgz, respect ownership
  _own=$(dir_ownership "$2")
  if [ "${_own%%:*}" = "0" ]; then
    verbose "Installing from %s to %s, as root" "$1" "${2%/}/$_tgt_bin"
    as_root mkdir -p "$2"
    as_root find "$_tmp_d" -name "${5:-$_tgt_bin}" -type f -exec mv -f \{\} "${2%/}/$_tgt_bin" \;
    as_root chmod a+rx "${2%/}/$_tgt_bin"
  else
    verbose "Installing from %s to %s" "$1" "${2%/}/$_tgt_bin"
    mkdir -p "$2"
    find "$_tmp_d" -name "${5:-$_tgt_bin}" -type f -exec mv -f \{\} "${2%/}/$_tgt_bin" \;
    chmod a+rx "${2%/}/$_tgt_bin"
  fi
  # When running as root, the binary would be owned by root: give it the owner
  # and group of the target directory instead.
  if [ "$(id -u)" = "0" ]; then
    chown "$_own" "${2%/}/$_tgt_bin"
  fi

  # Clean up and return the path to the target binary
  rm -rf "$_tmp_d"
  rm -f "$_tmp_tgz"
  printf "%s\n" "${2%/}/$_tgt_bin"
}


# $1 is the URL to download from.
# $2 is the target directory. Ownership will be respected.
# $3 is the name of the target package. Empty->basename of the URL.
# $4 is the checksum (or URL to) to verify. Empty->no verification.
internet_tgz_installer() {
  [ -z "$1" ] && error "internet_tgz_installer: no url given"
  [ -z "$2" ] && error "internet_tgz_installer: no target directory given"

  # declare shortcuts for the arguments and download the file
  _tgt=${3:-"$(basename "$1")"}
  _tmp_tgz=$(mktemp_ext "$(tgz_stem "$_tgt")" tar.gz)
  download "$1" "$_tmp_tgz" || error "Cannot download %s" "$1"

  # Verify checksum if provided
  if [ -n "${4:-}" ]; then
    if printf %s\\n "$4" | grep -qE '^https?://'; then
      internet_checksum "$(basename "$1")" "$4" "$_tmp_tgz" "$_tgt"
    else
      checksum "$_tmp_tgz" "$4" "$_tgt"
    fi
  fi

  # Extract into the target directory, respect ownership. Do not restore the
  # owners from the archive, they are meaningless here.
  _tgt_d=$2
  _own=$(dir_ownership "$_tgt_d")
  if [ "${_own%%:*}" = "0" ]; then
    verbose "Installing from %s to %s, as root" "$1" "$_tgt_d"
    as_root mkdir -p "$_tgt_d"
    shift 4
    as_root tar -C "$_tgt_d" --no-same-owner -zxf "$_tmp_tgz" "$@"
  else
    verbose "Installing from %s to %s" "$1" "$_tgt_d"
    mkdir -p "$_tgt_d"
    shift 4
    tar -C "$_tgt_d" --no-same-owner -zxf "$_tmp_tgz" "$@"
  fi

  # When running as root, extracted files would be owned by root: give them the
  # owner and group of the target directory instead. Extract once more to a
  # temporary directory to know which paths the extraction above produced, as
  # tar options in $@ (e.g. --strip-components) change them.
  if [ "$(id -u)" = "0" ]; then
    _tmp_d=$(mktemp -d -t "${_tgt}.XXXXXX")
    tar -C "$_tmp_d" --no-same-owner -zxf "$_tmp_tgz" "$@"
    ( cd "$_tmp_d" && find . -mindepth 1 -print0 ) |
      ( cd "$_tgt_d" && xargs -0 -r chown -h "$_own" )
    rm -rf "$_tmp_d"
  fi

  # Clean up
  rm -f "$_tmp_tgz"
}


# $1 is the URL to download from.
# $2 is the target directory. Ownership will be respected.
# $3 is the name of the target package. Empty->basename of the URL.
# $4 is the checksum (or URL to) to verify. Empty->no verification.
internet_deb_installer() {
  [ -z "$1" ] && error "internet_deb_installer: no url given"
  [ -z "$2" ] && error "internet_deb_installer: no target directory given"

  # declare shortcuts for the arguments and download the file
  _tgt=${3:-"$(basename "$1")"}
  _tmp_deb=$(mktemp_ext "${_tgt%.deb}" deb)
  download "$1" "$_tmp_deb" || error "Cannot download %s" "$1"

  # Verify checksum if provided
  if [ -n "${4:-}" ]; then
    if printf %s\\n "$4" | grep -qE '^https?://'; then
      internet_checksum "$(basename "$1")" "$4" "$_tmp_deb" "$_tgt"
    else
      checksum "$_tmp_deb" "$4" "$_tgt"
    fi
  fi

  # Install the deb package, respecting ownership
  _own=$(dir_ownership "$2")
  if [ "${_own%%:*}" = "0" ]; then
    verbose "Installing from %s to %s, as root" "$1" "${2}"
    as_root mkdir -p "$2"
    as_root dpkg -i --force-depends --force-confold --force-confdef --instdir="${2%/}" "$_tmp_deb"
    as_root apt-get -y --no-install-recommends --allow-downgrades --allow-remove-essential --allow-change-held-packages install -f
  else
    verbose "Installing from %s to %s" "$1" "${2%/}/$_tgt"
    mkdir -p "$2"
    dpkg -i --force-depends --force-confold --force-confdef --instdir="${2%/}" "$_tmp_deb"
    as_root apt-get -y --no-install-recommends --allow-downgrades --allow-remove-essential --allow-change-held-packages install -f
  fi

  # Clean up and return the path to the target binary
  rm -f "$_tmp_deb"
}

extract_cert() {
  [ -z "$1" ] && error "extract_cert: no URL given"
  if [ -z "${2:-}" ]; then
    _dump_dir=$(mktemp -d)
  else
    _dump_dir=$2
  fi
  # $3 is the index of the certificate to extract. Empty->extract all certificates.

  if [ ! -d "$_dump_dir" ]; then
    verbose "Creating dump directory at %s" "$_dump_dir"
    mkdir -p "$_dump_dir"
  fi

  # Extract scheme (e.g., https), host:port, etc.
  _scheme=$(printf '%s' "$1" | sed -n 's|^\([a-zA-Z][a-zA-Z0-9+.-]*\)://.*|\1|p')
  _host_port=$(printf '%s' "$1" | sed 's|^[a-zA-Z][a-zA-Z0-9+.-]*://||; s|/.*||')
  _host=$(printf '%s' "$_host_port" | sed 's|:.*||')
  _port=$(printf '%s' "$_host_port" | sed -n 's|.*:\([0-9]*\)$|\1|p')
  if [ -z "$_port" ]; then
    case "$_scheme" in
      https) _port=443 ;;
      http)  _port=80 ;;
      *)     _port=443 ;; # Default fallback
    esac
  fi

  # Fetch certificates using OpenSSL
  _output=$(echo | openssl s_client -connect "${_host}:${_port}" -showcerts 2>/dev/null)

  if [ -z "$_output" ]; then
    warn "Failed to connect or retrieve output from %s:%s" "$_host" "$_port"
    return 1
  fi

  # Parse certificates
  _index=0
  _count=0
  _filename=""

  printf "%s\n" "$_output" |
    awk '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/' |
    while read -r line; do
      if [ "$line" = "-----BEGIN CERTIFICATE-----" ]; then
        # Determine output filename based on role
        if [ "$_index" = 0 ]; then
          _filename="${_dump_dir}/cert_${_index}_leaf.crt"
        else
          _filename="${_dump_dir}/cert_${_index}_intermediate.crt"
        fi

        # Write to file if extracting all or if matching the targeted index
        if [ -z "${3:-}" ] || [ "$_index" = "${3:-}" ]; then
          printf "%s\n" "$line" > "$_filename"
        fi
      elif [ "$line" = "-----END CERTIFICATE-----" ]; then
        if [ -z "${3:-}" ] || [ "$_index" = "${3:-}" ]; then
          printf "%s\n" "$line" >> "$_filename"
          _subject=$(openssl x509 -in "$_filename" -noout -subject 2>/dev/null | sed 's/subject= *//')
          verbose "Saved subject: %s at Index %d to %s" "$_subject" "$_index" "$_filename"
          printf %s\\n "$_filename";  # Print the filename of the saved certificate
          _count=$((_count + 1))
        fi
        _index=$((_index + 1))
      else
        if [ -n "$_filename" ]; then
          if [ -z "${3:-}" ] || [ "$_index" = "${3:-}" ]; then
            printf "%s\n" "$line" >> "$_filename"
          fi
        fi
      fi
    done

  unset _scheme _host_port _host _port _index _count _filename _subject
}
