#!/bin/sh
# Test-only stand-in. Return a single length-prefixed marker, then block
# on the next frame until the owner revokes the grant. No device access.
set -eu
if [ "${1:-}" = "--request-access" ]; then exit 0; fi
read -r request
[ "$request" = frame ]
printf '\000\000\000\004test'
while read -r request; do :; done
