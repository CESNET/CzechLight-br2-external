#!/usr/bin/env bash

set -ex

SCRIPT_ROOT=$(dirname $(realpath -s $0))
CFG_SYSREPO_DIR="${CFG_SYSREPO_DIR:-/cfg/sysrepo}"
CFG_VERSION_FILE=${CFG_SYSREPO_DIR}/version
CFG_STARTUP_FILE=${CFG_SYSREPO_DIR}/startup.json
CFG_STATIC_DATA="${CFG_STATIC_DATA:-/usr/share/yang/static-data/czechlight-cfg-fs}"
VELIA_STATIC_DATA="${VELIA_STATIC_DATA:-/usr/share/yang/static-data/velia}"
CLA_STATIC_DATA="${CLA_STATIC_DATA:-/usr/share/yang/static-data/cla-sysrepo}"
PROC_CMDLINE="${PROC_CMDLINE:-/proc/cmdline}"
CURRENT_VERSION_FILE="${CURRENT_VERSION_FILE:-/usr/libexec/czechlight-cfg-fs/CURRENT_CONFIG_VERSION}"

if [[ -r "${CFG_VERSION_FILE}" && -f "${CFG_STARTUP_FILE}" ]]; then
    OLD_VERSION="$(cat ${CFG_VERSION_FILE})"
else
    OLD_VERSION=0
fi

if [[ ! "$OLD_VERSION" =~ ^[0-9]+$ ]]; then
    echo "Invalid version '${OLD_VERSION}'"
    exit 1
fi

NEW_VERSION=$(cat ${CURRENT_VERSION_FILE})
if (( ${OLD_VERSION} == ${NEW_VERSION} )); then
    exit
elif (( ${OLD_VERSION} > ${NEW_VERSION} )); then
    echo "Attempted to downgrade from ${OLD_VERSION} to ${NEW_VERSION}, that's not supported"
    exit 1
fi

mkdir -p ${CFG_SYSREPO_DIR}
rm -rf ${CFG_SYSREPO_DIR}/old/${OLD_VERSION}
if [[ -f "${CFG_STARTUP_FILE}" ]]; then
    mkdir -p ${CFG_SYSREPO_DIR}/old/${OLD_VERSION}
    cp ${CFG_STARTUP_FILE} /etc/os-release ${CFG_SYSREPO_DIR}/old/${OLD_VERSION}/
fi

# determine which hardware model/variety we're on from /proc/cmdline,
# e.g., there's a "czechlight=sdn-roadm-line-g2" flag passed from the bootloader
for ARG in $(cat "$PROC_CMDLINE"); do
    case "${ARG}" in
        czechlight=*)
            CZECHLIGHT="${ARG##czechlight=}"
            ;;
    esac
done

# busybox' mktemp doesn't know --suffix
DATA_FILE=${DATA_FILE:-$(mktemp -t sr-new-XXXXXX)}

if (( ${OLD_VERSION} < 9 )); then
    V9_MERGE=(
        # NACM rules for anonymous access via RESTCONF and for DWDM permissions
        "${CFG_STATIC_DATA}/nacm.json"
        # do not treat failures in journal upload as system failures
        "${CFG_STATIC_DATA}/alarms-shelve-journal-upload.json"
        # changing one's own passwords/keys
        "${VELIA_STATIC_DATA}/czechlight-authentication.json"
    )

    # NETCONF server configuration
    NETOPEER2_CONFIG=$(mktemp -t sr-nc-XXXXXX)
    ${SCRIPT_ROOT}/cfg-filter-key.sh rsa < ${CFG_STATIC_DATA}/netopeer2.json.in > ${NETOPEER2_CONFIG}
    V9_MERGE+=($NETOPEER2_CONFIG)

    # network configuration as well as optical-specific default config
    case "${CZECHLIGHT}" in
        sdn-roadm-line*)
            V9_MERGE+=(
                "${CLA_STATIC_DATA}/sdn-roadm-line.json"
                "${CFG_STATIC_DATA}/ietf-interfaces-roadm-line.json"
            )
            ;;
        sdn-roadm-add-drop*)
            ;& # fallthrough
        sdn-roadm-hires-add-drop*)
            V9_MERGE+=(
                "${CLA_STATIC_DATA}/sdn-roadm-add-drop.json"
                "${CFG_STATIC_DATA}/ietf-interfaces-generic.json"
            )
            ;;
        sdn-roadm-coherent-a-d*)
            V9_MERGE+=(
                "${CLA_STATIC_DATA}/sdn-roadm-coherent-a-d.json"
                "${CFG_STATIC_DATA}/ietf-interfaces-generic.json"
            )
            ;;
        sdn-inline*)
            V9_MERGE+=(
                "${CLA_STATIC_DATA}/sdn-inline.json"
                "${CFG_STATIC_DATA}/ietf-interfaces-inline-amp.json"
            )
            ;;
        calibration-box)
            V9_MERGE+=(
                "${CLA_STATIC_DATA}/calibration-box.json"
                # no network data on this box
            )
            ;;
    esac

    # libyang v3 mass "migration" means dropping everything, so there's no ${DATA_FILE} as an input
    jq -f ${SCRIPT_ROOT}/meld.jq ${V9_MERGE[@]} > ${DATA_FILE}
elif (( ${OLD_VERSION} < 10 )); then
    # On bidi amplifiers, pump control now has a different syntax (https://gerrit.cesnet.cz/c/CzechLight/cla-sysrepo/+/8755)
    FILTER="."
    for AMP in czechlight-bidi-amp:c-band czechlight-bidi-amp:narrow-1572; do
        # If this amplifier-band block is present, define a whole new content of the "pump" member.
        # Make it a one-leaf dict, either setting the amplifier to "disabled" explicitly, or backporting
        # the pump current.
        FILTER="${FILTER} |
if (has(\"${AMP}\")) then
  .\"${AMP}\".pump =
    if (.\"${AMP}\".pump == \"disabled\") then
        {\"disabled\": [null]}
    else
        {\"manual-current\": .\"${AMP}\".pump}
    end
else
    .
end"
    done
    jq -r "${FILTER}" < ${CFG_STARTUP_FILE} > ${DATA_FILE}
else
    cp ${CFG_STARTUP_FILE} ${DATA_FILE}
fi

if (( ${OLD_VERSION} < 11 )); then
    case "${CZECHLIGHT}" in
        sdn-bidi-cplus1572*)
            # no network configuration, load the default one
            if [[ $(jq '(. | has("ietf-interfaces:interfaces")) and (.["ietf-interfaces:interfaces"].interface | length > 0)' ${DATA_FILE}) == "false" ]]; then
                DATA_FILE_NEW=$(mktemp -t sr-new-bidi-XXXXXX)
                jq -f ${SCRIPT_ROOT}/meld.jq ${DATA_FILE} ${CFG_STATIC_DATA}/ietf-interfaces-generic.json > ${DATA_FILE_NEW}
                mv ${DATA_FILE_NEW} ${DATA_FILE}
                cat $DATA_FILE
            fi
            ;;
    esac
fi

if (( ${OLD_VERSION} < 12 )); then
    DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
    jq -f ${SCRIPT_ROOT}/meld.jq ${DATA_FILE} ${CFG_STATIC_DATA}/netopeer2-unix-socket.json > ${DATA_FILE_NEW}
    mv ${DATA_FILE_NEW} ${DATA_FILE}
fi


if (( ${OLD_VERSION} < 13 )); then
    DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
    jq -r "
.\"ietf-netconf-server:netconf-server\".listen.endpoints.endpoint = [
    .\"ietf-netconf-server:netconf-server\".listen.endpoints.endpoint[]
        | if (has(\"ssh\")) then
            # Move the listening address to a proper schema path (so we have to remember it first)
            . as \$thisEndpoint
            | .ssh.\"tcp-server-parameters\" |= {
                \"local-bind\": [
                    {
                        # Beware -- if the old version is < 9, we've nuked all the data during an earlier migration step
                        # executed during this run. That means that there's no previous value, so we provide a new default here.
                        \"local-address\": (\$thisEndpoint.ssh?.\"tcp-server-parameters\"?.\"local-address\" // \"::\")
                    }
                ]
            }
        elif (has(\"libnetconf2-netconf-server:unix\")) then
            # just replace with a proper content
            .\"libnetconf2-netconf-server:unix\" |= {
                \"hidden-path\": [null],
                \"socket-permissions\": {
                    \"mode\": \"0666\"
                }
            }
        else
            .
        end
]
    " < ${DATA_FILE} > ${DATA_FILE_NEW}
    mv ${DATA_FILE_NEW} ${DATA_FILE}
fi

if (( ${OLD_VERSION} < 14 )); then
    DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
    jq -r "
if (has(\"czechlight-coherent-add-drop:client-ports\")) then
    . as \$root
    | .\"czechlight-coherent-add-drop:client-ports\" |= {
        port: [
            \$root.\"czechlight-coherent-add-drop:client-ports\"[]
        ]
    }
else
    .
end
| if (has(\"czechlight-roadm-device:media-channels\")) then
    . as \$root
    | .\"czechlight-roadm-device:mc\" |= {
        \"media-channel\": [
            \$root.\"czechlight-roadm-device:media-channels\"[]
        ]
    }
    | del(.\"czechlight-roadm-device:media-channels\")
else
    .
end
| if (has(\"czechlight-roadm-device:leaf-ports\")) then
    . as \$root
    | .\"czechlight-roadm-device:port-description\" |= {
        \"port\": [
            \$root.\"czechlight-roadm-device:leaf-ports\"[]
        ]
    }
    | del(.\"czechlight-roadm-device:leaf-ports\")
else
    .
end
    " < ${DATA_FILE} > ${DATA_FILE_NEW}
    mv ${DATA_FILE_NEW} ${DATA_FILE}
fi

if (( ${OLD_VERSION} < 15 )); then
    DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
    jq -r '
if (has("ietf-interfaces:interfaces")) then
    .["ietf-interfaces:interfaces"].interface = [
        .["ietf-interfaces:interfaces"].interface[]
        | if (.["ietf-ip:ipv4"]? // null | has("czechlight-network:dhcp-client")) then
            .["ietf-ip:ipv4"]["czechlight-network:dhcp-client"] |=
                if (. == true) then
                    {}
                elif (. == false) then
                    {"enabled": false}
                else
                    .
                end
        else
            .
        end
    ]
else
    .
end
    ' < ${DATA_FILE} > ${DATA_FILE_NEW}
    mv ${DATA_FILE_NEW} ${DATA_FILE}
fi

if (( ${OLD_VERSION} < 16 )); then
    DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
    jq -r '
if has("ietf-netconf-acm:nacm") then
    .["ietf-netconf-acm:nacm"]["rule-list"] |= map(
        if any(.group[]; . == "yangnobody") and (any(.rule[]; .name == "ietf-subscribed-notifications:filters") | not) then
            .rule |= (.[:-1]
                + [{
                    "name": "ietf-subscribed-notifications:filters",
                    "module-name": "ietf-subscribed-notifications",
                    "path": "/ietf-subscribed-notifications:filters",
                    "action": "permit",
                    "access-operations": "read"
                }]
                + .[-1:])
        else
            .
        end
    )
else
    .
end
    ' < ${DATA_FILE} > ${DATA_FILE_NEW}
    mv ${DATA_FILE_NEW} ${DATA_FILE}
fi

if (( ${OLD_VERSION} < 17 )); then
    # A single SSE proxy endpoint with hardware, alarm and optics telemetry, replacing the hardcoded /telemetry/optics
    #
    # Careful, these strings are fed to sed as a replacement pattern, so they need escaping.
    case "${CZECHLIGHT}" in
        sdn-roadm-line*|sdn-roadm-add-drop*|sdn-roadm-hires-add-drop*)
            OPTICAL_TELEMETRY_XPATH="| \\/czechlight-roadm-device:*"
            ;;
        sdn-roadm-coherent-a-d*)
            OPTICAL_TELEMETRY_XPATH="| \\/czechlight-coherent-add-drop:*"
            ;;
        sdn-inline*)
            OPTICAL_TELEMETRY_XPATH="| \\/czechlight-inline-amp:*"
            ;;
        sdn-bidi-cplus1572*)
            OPTICAL_TELEMETRY_XPATH="| \\/czechlight-bidi-amp:*"
            ;;
        *)
            OPTICAL_TELEMETRY_XPATH=""
            ;;
    esac
    V17_MERGE=$(mktemp -t sse-telemetry-17-XXXXXX)

    sed "s/__OPTICAL_XPATH__/${OPTICAL_TELEMETRY_XPATH}/g" < "${CFG_STATIC_DATA}/sse-telemetry.json.in" > ${V17_MERGE}

    DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
    jq -f ${SCRIPT_ROOT}/meld.jq ${DATA_FILE} ${V17_MERGE[@]} > ${DATA_FILE_NEW}
    mv ${DATA_FILE_NEW} ${DATA_FILE}

    # ...and let the anonymous user consume it. The proxy subscribes as "yangnobody", so that user also
    # needs to be able to read the alarms; everything else that we push is readable by it already.
    # These have to go before the final wildcard-deny, otherwise rousette refuses to enable anonymous access at all.
    DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
    jq -r '
if has("ietf-netconf-acm:nacm") then
    .["ietf-netconf-acm:nacm"]["rule-list"] |= map(
        if any(.group[]; . == "yangnobody") and (any(.rule[]; .name == "sse-proxy: default-telemetry") | not) then
            .rule |= (.[:-1]
                + [{
                    "name": "ietf-alarms",
                    "module-name": "ietf-alarms",
                    "action": "permit",
                    "access-operations": "read"
                }, {
                    "name": "sse-proxy: default-telemetry",
                    "module-name": "rousette",
                    "path": "/ietf-subscribed-notifications:subscriptions/ietf-subscribed-notif-receivers:receiver-instances/receiver-instance[name=\"default-telemetry\"]/rousette:sse-proxy/nacm-access-check",
                    "action": "permit",
                    "access-operations": "read"
                }]
                + .[-1:])
        else
            .
        end
    )
else
    .
end
    ' < ${DATA_FILE} > ${DATA_FILE_NEW}
    mv ${DATA_FILE_NEW} ${DATA_FILE}
fi

if (( ${OLD_VERSION} < 18 )); then
    # FIXME: This key is for HTTPS. Reference it from ietf-restconf-server once that is implemented.
    if ! jq -e 'any(."ietf-keystore:keystore"."asymmetric-keys"."asymmetric-key"[]?; .name == "https")' ${DATA_FILE} > /dev/null; then
        V18_MERGE=$(mktemp -t sr-https-key-XXXXXX)
        ${SCRIPT_ROOT}/cfg-filter-key.sh ec < ${CFG_STATIC_DATA}/https-key.json.in > ${V18_MERGE}

        DATA_FILE_NEW=$(mktemp -t sr-new-XXXXXX)
        jq -f ${SCRIPT_ROOT}/meld.jq ${DATA_FILE} ${V18_MERGE} > ${DATA_FILE_NEW}
        mv ${DATA_FILE_NEW} ${DATA_FILE}
        rm ${V18_MERGE}
    fi
fi

cp ${DATA_FILE} ${CFG_STARTUP_FILE}
echo "${NEW_VERSION}" > ${CFG_VERSION_FILE}
