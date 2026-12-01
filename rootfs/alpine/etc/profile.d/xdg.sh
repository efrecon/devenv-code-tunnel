#!/bin/sh

if [ -d "${HOME}/.local/bin" ]; then
  PATH="${HOME}/.local/bin:${PATH}"
  export PATH
fi

# kubectl finds krew plugins through the PATH.
if [ -d "${KREW_ROOT:-"${HOME}/.krew"}/bin" ]; then
  PATH="${PATH}:${KREW_ROOT:-"${HOME}/.krew"}/bin"
  export PATH
fi
