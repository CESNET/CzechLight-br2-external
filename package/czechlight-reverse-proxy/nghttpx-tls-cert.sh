#!/usr/bin/env bash

# Prepare a TLS key and a self-signed certificate for nghttpx.
# The key is the SSH host key of the NETCONF server, taken from the keystore in sysrepo.

# !!! This script deals with cleartext private keys; never run it with `set -x`. !!!

set -euo pipefail
umask 077

if [[ $# -ne 1 ]]; then
    echo "Usage: $0 <output-directory>" >&2
    exit 1
fi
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
trap 'rm -rf "${WORK}"' EXIT

export_running() {
    sysrepocfg --export --datastore running --format json --xpath "$1"
}

REF_XPATH=/ietf-netconf-server:netconf-server/listen/endpoints/endpoint/ssh/ssh-server-parameters/server-identity/host-key/public-key/central-keystore-reference
REF=$(export_running "${REF_XPATH}" \
    | jq --raw-output 'first(.. | objects | ."central-keystore-reference" | strings)') \
    || die "cannot read the SSH host key of the NETCONF server from sysrepo"
[[ -n "${REF}" ]] || die "the SSH host key of the NETCONF server is not a reference to the keystore (inline keys are not supported)"
log "using the SSH host key \"${REF}\" from the keystore"

KEY=$(export_running "/ietf-keystore:keystore/asymmetric-keys/asymmetric-key[name='${REF}']" \
    | jq --compact-output 'first(."ietf-keystore:keystore"."asymmetric-keys"."asymmetric-key"[]?)') \
    || die "cannot read the key \"${REF}\" from the keystore"
KEY_B64=$(printf '%s' "${KEY}" | jq --raw-output '."cleartext-private-key" // empty')
[[ -n "${KEY_B64}" ]] || die "the keystore has no cleartext private key \"${REF}\" (hidden and encrypted keys are not supported)"

printf '%s' "${KEY_B64}" | openssl base64 -d -A | openssl pkey -inform DER -out "${WORK}/key.pem" \
    || die "the key \"${REF}\" is not a valid private key"
unset KEY KEY_B64

openssl pkey -in "${WORK}/key.pem" -pubout -outform DER -out "${WORK}/pub.der"
HASH=$(openssl dgst -sha256 -r "${WORK}/pub.der")
SERIAL="0x${HASH:0:30}"

SIGOPTS=()
case "$(openssl asn1parse -inform DER -in "${WORK}/pub.der")" in
    *":rsaEncryption"*)
        ;;
    *":id-ecPublicKey"*)
        SIGOPTS=(-sigopt nonce-type:1)
        ;;
    *)
        die "the key \"${REF}\" is neither an RSA nor an EC key, web browsers do not accept others"
        ;;
esac

# -config /dev/null: The system-wide openssl.cnf turns every self-signed certificate into a CA and Firefox
#                    refuses a CA certificate on a web server (MOZILLA_PKIX_ERROR_CA_CERT_USED_AS_END_ENTITY).
openssl req -x509 -new \
    -config /dev/null \
    -key "${WORK}/key.pem" \
    -out "${WORK}/cert.pem" \
    -subj "/O=CESNET/CN=CzechLight" \
    -set_serial "${SERIAL}" \
    -not_before 20190101000000Z \
    -not_after 99991231235959Z \
    -sha256 \
    "${SIGOPTS[@]}" \
    -addext "extendedKeyUsage=serverAuth" \
    -addext "subjectKeyIdentifier=hash" \
    -addext "authorityKeyIdentifier=none"

mv -f "${WORK}/key.pem" "${OUT}/key.pem"
mv -f "${WORK}/cert.pem" "${OUT}/cert.pem"
log "certificate in ${OUT} is ready, SHA-256 fingerprint: $(openssl x509 -in "${OUT}/cert.pem" -noout -fingerprint -sha256 | cut -d= -f2)"
