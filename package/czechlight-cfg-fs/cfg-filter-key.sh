#!/usr/bin/env bash

# This is a standalone script because it's dealing with cleartexts of crypto keys.
# The outer wrapper might run with `set -x` to log each command; this separation ensures
# that we won't leak cleartext keys into the log file.

set -eo pipefail

case "$1" in
    rsa)
        PRIVKEY=$(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -outform PEM 2>/dev/null | grep -v -- "-----" | tr -d "\n")
        ;;
    ec)
        PRIVKEY=$(openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -pkeyopt ec_param_enc:named_curve 2>/dev/null \
            | openssl ec -outform DER 2>/dev/null | openssl base64 -A)
        ;;
    *)
        echo "Usage: $0 rsa|ec" >&2
        exit 1
        ;;
esac
sed -e "s|CLEARTEXT_PRIVATE_KEY|\"${PRIVKEY}\"|"
