#!/usr/bin/env bash

# Prepare a TLS key and a self-signed certificate for nghttpx in the given directory.
# The key is the "https" key from the keystore in sysrepo, which cfg-migrate.sh generates.

# !!! This script deals with cleartext private keys; never run it with `set -x`. !!!

set -euo pipefail
umask 077

OUT="$1"
mkdir -p "${OUT}"

log() {
    echo "nghttpx-tls-cert: $*" >&2
}

die() {
    log "error: $*"
    exit 1
}

WORK=$(mktemp -d "${OUT}/.tmp.XXXXXX")
on_exit() {
    local RC=$?
    rm -rf "${WORK}"
    [[ ${RC} -eq 0 ]] || log "error: no TLS certificate for HTTPS, nghttpx will not start"
}
trap on_exit EXIT

# The model from the kernel command line and the serial number from the EEPROM (if any), e.g., sdn-bidi-cplus1572-PGCL250314
default_hostname() {
    local ARG MODEL="" SN HOST
    for ARG in $(<"${PROC_CMDLINE:-/proc/cmdline}"); do
        case "${ARG}" in
            czechlight=*)
                MODEL="${ARG#czechlight=}"
                ;;
        esac
    done
    [[ -n "${MODEL}" ]] || die "the kernel command line has no device model (czechlight=...)"

    HOST="${MODEL%-g2}"
    if SN=$(velia-eeprom --onie --json 1 0x53 | jq --raw-output 'first(.fields[] | select(.type == "serial-number") | .value)') \
        && [[ -n "${SN}" ]]; then
        HOST+="-${SN}"
    else
        log "warning: the EEPROM has no serial number, the certificate is for the model only"
    fi
    [[ ${HOST} =~ ^[A-Za-z0-9._-]+$ ]] || die "the hostname \"${HOST}\" cannot be used in a certificate"
    echo "${HOST}"
}

# FIXME: Take the key from the configuration of ietf-restconf-server once that is implemented.
sysrepocfg --export --datastore running --format json --xpath "/ietf-keystore:keystore/asymmetric-keys/asymmetric-key[name='https']" \
    | jq --raw-output '."ietf-keystore:keystore"."asymmetric-keys"."asymmetric-key"[]?
        | select(.name == "https" and ."private-key-format" == "ietf-crypto-types:ec-private-key-format")
        | ."cleartext-private-key" // empty' \
    | openssl base64 -d -A \
    | openssl pkey -inform DER -out "${WORK}/key.pem" \
    || die "the keystore has no EC key \"https\" in cleartext"

HOST=$(default_hostname)
SERIAL=0x$(openssl pkey -in "${WORK}/key.pem" -pubout -outform DER | openssl dgst -sha256 -r | cut -c1-30)

# -config /dev/null: The system-wide openssl.cnf turns every self-signed certificate into a CA and Firefox
#                    refuses a CA certificate on a web server (MOZILLA_PKIX_ERROR_CA_CERT_USED_AS_END_ENTITY).
openssl req -x509 -new \
    -config /dev/null \
    -key "${WORK}/key.pem" \
    -out "${WORK}/cert.pem" \
    -subj "/O=CESNET/CN=${HOST}" \
    -set_serial "${SERIAL}" \
    -not_before 20190101000000Z \
    -not_after 99991231235959Z \
    -sha256 \
    -sigopt nonce-type:1 \
    -addext "extendedKeyUsage=serverAuth" \
    -addext "subjectAltName=DNS:${HOST}" \
    -addext "subjectKeyIdentifier=hash" \
    -addext "authorityKeyIdentifier=none"

mv -f "${WORK}/key.pem" "${OUT}/key.pem"
mv -f "${WORK}/cert.pem" "${OUT}/cert.pem"
FINGERPRINT=$(openssl x509 -in "${OUT}/cert.pem" -noout -fingerprint -sha256 | cut -d= -f2)
log "certificate in ${OUT} is ready, SHA-256 fingerprint: ${FINGERPRINT}"
