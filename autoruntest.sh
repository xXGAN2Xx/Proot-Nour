#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
NRNET_SCRIPT="${SCRIPT_DIR}/nrnet.sh"

DEP_LOCK_FILE="/etc/os_deps_installed"

if [ ! -f "$DEP_LOCK_FILE" ]; then
    echo "--- First Time Setup: Updating & Installing Dependencies ---"
    apt-get update -y
    apt-get install -y curl wget sudo nano tmate python3-minimal ca-certificates unzip tar
    touch "$DEP_LOCK_FILE"
    echo "Dependencies installed."
else
    echo "--- System Setup: Dependencies already installed. Skipping. ---"
fi

generate_nrnet() {
    local TARGET="$1"
    cat << 'EOF' > "$TARGET"
#!/bin/bash

REALITY_ONLY=0
ENABLE_REALITY=0
REALITY_COUNT=""
SHARED_SNI=""
ARG_SERVER_PORT=""
USED_PANEL_MODE=0
PANEL_PORTS=()
ARG_PORTS=()
ARG_SNIS=()

clean_sni() {
    echo "$1" | tr -d '[:space:]' | sed -E 's#^[Hh][Tt][Tt][Pp][Ss]?://##; s#/.*$##; s#:[0-9]+$##'
}

is_pos_int() {
    echo "$1" | grep -qE '^[0-9]+$' && [ "$1" -ge 1 ]
}

is_valid_port() {
    local p
    p=$(echo "$1" | tr -d '[:space:]')
    echo "$p" | grep -qE '^[0-9]+$' && [ "$p" -ge 1 ] && [ "$p" -le 65535 ]
}

is_valid_sni() {
    [ -n "$1" ] && echo "$1" | grep -qE '^[a-zA-Z0-9-]+\.[a-zA-Z0-9.-]+$'
}

parse_port_list() {
    local raw="$1"
    local item p
    local items=()
    IFS=',' read -ra items <<< "$raw"
    for item in "${items[@]}"; do
        p=$(echo "$item" | tr -d '[:space:]')
        [ -z "$p" ] && continue
        if ! is_valid_port "$p"; then
            echo "❌ Invalid panel port: $item (expected port 1-65535)"
            print_usage
            exit 1
        fi
        PANEL_PORTS+=("$p")
    done
}

print_usage() {
    echo "Usage: bash $0                                                   (HTTP only)"
    echo "       bash $0 -p [port]                                         (HTTP only on specified port)"
    echo "       bash $0 -ap [p1,p2,...] [-sni domain]                     (Admin panel ports: 1st=HTTP, rest=Reality)"
    echo "       bash $0 -p [port] -ap [p1,p2,...] [-sni domain]           (HTTP on -p + Reality on panel ports)"
    echo "       bash $0 -rl -ap [p1,p2,...] [-sni domain]                 (Reality only on all panel ports)"
    echo "       bash $0 [count] [port1 sni1 port2 sni2 ...]               (HTTP + Reality)"
    echo "       bash $0 [count] [shared_sni] [port1 port2 ...]            (HTTP + Reality)"
    echo "       bash $0 [shared_sni]                                      (HTTP + Reality)"
    echo "       bash $0 -rl [shared_sni]                                  (Reality only on SERVER_PORT)"
    echo "       bash $0 -rl [count] [port1 sni1 port2 sni2 ...]           (Reality only: SERVER_PORT + count)"
    echo "       bash $0 -rl [count] [shared_sni] [port1 port2 ...]        (Reality only: SERVER_PORT + count)"
    echo "       bash $0 -rl [shared_sni] [count]                          (Reality only: SERVER_PORT + count)"
    echo ""
    echo "Options:"
    echo "  -p, --port, --server-port <port>          Set main SERVER_PORT"
    echo "  -ap, --admin-ports, --panel-ports <ports> Comma or space-separated panel ports"
    echo "  -sni, --sni <domain>                      Shared Reality SNI (default: playstation.net)"
    echo "  -rl                                       Reality only mode (no HTTP inbound)"
    echo "  -h, --help                                Show this help"
    echo ""
    echo "Examples:"
    echo "  bash $0 -p 25563"
    echo "  bash $0 -ap 25563,25564,25565"
    echo "  bash $0 -ap 25563 25564 25565 -sni www.microsoft.com"
    echo "  bash $0 -p 80 -ap 25564,25565 -sni playstation.net"
    echo "  bash $0 -rl -ap 25563,25564 -sni playstation.net"
    echo "  bash $0 3 25563 playstation.net 8443 www.microsoft.com 2053 www.cloudflare.com"
    echo "  bash $0 3 playstation.net 25563 8443 2053"
}

POS_ARGS=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help)
            print_usage
            exit 0
            ;;
        -rl)
            REALITY_ONLY=1
            shift
            ;;
        -p|--port|--server-port)
            OPT_NAME="$1"
            shift
            if [ "$#" -eq 0 ] || ! is_valid_port "$1"; then
                echo "❌ Invalid server port for ${OPT_NAME}: ${1:-missing} (expected port 1-65535)"
                print_usage
                exit 1
            fi
            ARG_SERVER_PORT=$(echo "$1" | tr -d '[:space:]')
            shift
            ;;
        --port=*|--server-port=*)
            VAL=$(echo "${1#*=}" | tr -d '[:space:]')
            if ! is_valid_port "$VAL"; then
                echo "❌ Invalid server port: $VAL (expected port 1-65535)"
                print_usage
                exit 1
            fi
            ARG_SERVER_PORT="$VAL"
            shift
            ;;
        -ap|--admin-ports|--panel-ports)
            OPT_NAME="$1"
            USED_PANEL_MODE=1
            shift
            if [ "$#" -eq 0 ]; then
                echo "❌ Missing port(s) after ${OPT_NAME}"
                print_usage
                exit 1
            fi
            CONSUME_COUNT=0
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    -*) break ;;
                esac
                if echo "$1" | tr -d '[:space:]' | grep -qE '^[0-9]+(,[0-9]+)*$'; then
                    parse_port_list "$1"
                    CONSUME_COUNT=$((CONSUME_COUNT + 1))
                    shift
                else
                    if [ "$CONSUME_COUNT" -eq 0 ]; then
                        echo "❌ Invalid port(s) for ${OPT_NAME}: $1"
                        print_usage
                        exit 1
                    fi
                    break
                fi
            done
            ;;
        --panel-ports=*|--admin-ports=*)
            USED_PANEL_MODE=1
            VAL="${1#*=}"
            if [ -z "$VAL" ]; then
                echo "❌ Missing port(s) in $1"
                print_usage
                exit 1
            fi
            parse_port_list "$VAL"
            shift
            ;;
        -sni|--sni)
            OPT_NAME="$1"
            shift
            if [ "$#" -eq 0 ]; then
                echo "❌ Missing SNI after ${OPT_NAME}"
                print_usage
                exit 1
            fi
            CLEAN_SNI_ARG=$(clean_sni "$1")
            if ! is_valid_sni "$CLEAN_SNI_ARG"; then
                echo "❌ Invalid SNI domain: $1"
                print_usage
                exit 1
            fi
            SHARED_SNI="$CLEAN_SNI_ARG"
            shift
            ;;
        --sni=*)
            CLEAN_SNI_ARG=$(clean_sni "${1#*=}")
            if ! is_valid_sni "$CLEAN_SNI_ARG"; then
                echo "❌ Invalid SNI domain: ${1#*=}"
                print_usage
                exit 1
            fi
            SHARED_SNI="$CLEAN_SNI_ARG"
            shift
            ;;
        -*)
            echo "❌ Unknown option: $1"
            print_usage
            exit 1
            ;;
        *)
            POS_ARGS+=("$1")
            shift
            ;;
    esac
done

if [ "${#POS_ARGS[@]}" -gt 0 ]; then
    set -- "${POS_ARGS[@]}"
else
    set --
fi

if [ -n "$ARG_SERVER_PORT" ]; then
    SERVER_PORT="$ARG_SERVER_PORT"
elif [ -z "${SERVER_PORT:-}" ] && [ "${#PANEL_PORTS[@]}" -gt 0 ]; then
    SERVER_PORT="${PANEL_PORTS[0]}"
fi

EXTRA_PANEL_PORTS=()
if [ "${#PANEL_PORTS[@]}" -gt 0 ]; then
    for p in "${PANEL_PORTS[@]}"; do
        if [ -n "${SERVER_PORT:-}" ] && [ "$p" = "$SERVER_PORT" ]; then
            continue
        fi
        DUP_P=0
        for ep in "${EXTRA_PANEL_PORTS[@]}"; do
            if [ "$p" = "$ep" ]; then
                DUP_P=1
                break
            fi
        done
        if [ "$DUP_P" -eq 0 ]; then
            EXTRA_PANEL_PORTS+=("$p")
        fi
    done
fi

if [ "$REALITY_ONLY" -eq 1 ] || [ "$#" -ge 1 ] || [ "${#EXTRA_PANEL_PORTS[@]}" -ge 1 ]; then
    ENABLE_REALITY=1
fi

if [ "$#" -eq 1 ]; then
    if is_pos_int "$1"; then
        REALITY_COUNT="$1"
    else
        CLEAN_ARG=$(clean_sni "$1")
        if is_valid_sni "$CLEAN_ARG"; then
            SHARED_SNI="$CLEAN_ARG"
        else
            echo "❌ Invalid argument: $1"
            print_usage
            exit 1
        fi
    fi
elif [ "$#" -ge 2 ]; then
    if [ "$#" -eq 2 ] && ! is_pos_int "$1" && is_pos_int "$2"; then
        CLEAN_ARG=$(clean_sni "$1")
        if is_valid_sni "$CLEAN_ARG"; then
            SHARED_SNI="$CLEAN_ARG"
            REALITY_COUNT="$2"
        else
            echo "❌ Invalid argument: $1"
            print_usage
            exit 1
        fi
    else
        if ! is_pos_int "$1"; then
            echo "❌ Invalid Reality count: $1 (must be 1 or more)"
            print_usage
            exit 1
        fi
        REALITY_COUNT="$1"
        shift

        CLEAN_NEXT=$(clean_sni "$1")
        if ! is_valid_port "$1" && is_valid_sni "$CLEAN_NEXT"; then
            SHARED_SNI="$CLEAN_NEXT"
            shift
            if [ "$#" -gt "$REALITY_COUNT" ]; then
                echo "❌ Too many ports ($#) for Reality count ($REALITY_COUNT)."
                print_usage
                exit 1
            fi
            idx=1
            while [ "$#" -gt 0 ]; do
                P_CLEAN=$(echo "$1" | tr -d '[:space:]')
                if ! is_valid_port "$P_CLEAN"; then
                    echo "❌ Invalid port argument: $1 (expected port 1-65535)"
                    print_usage
                    exit 1
                fi
                ARG_PORTS[$idx]="$P_CLEAN"
                idx=$((idx + 1))
                shift
            done
        else
            idx=1
            while [ "$#" -gt 0 ]; do
                if [ "$idx" -gt "$REALITY_COUNT" ]; then
                    echo "❌ Too many port/SNI arguments for Reality count ($REALITY_COUNT)."
                    print_usage
                    exit 1
                fi
                P_CLEAN=$(echo "$1" | tr -d '[:space:]')
                if ! is_valid_port "$P_CLEAN"; then
                    echo "❌ Invalid port argument for Reality #$idx: $1 (expected port 1-65535)"
                    print_usage
                    exit 1
                fi
                ARG_PORTS[$idx]="$P_CLEAN"
                shift

                if [ "$#" -gt 0 ]; then
                    CLEAN_MAYBE_SNI=$(clean_sni "$1")
                    if ! is_valid_port "$1" && is_valid_sni "$CLEAN_MAYBE_SNI"; then
                        ARG_SNIS[$idx]="$CLEAN_MAYBE_SNI"
                        shift
                    fi
                fi
                idx=$((idx + 1))
            done
        fi
    fi
fi

if [ "${#EXTRA_PANEL_PORTS[@]}" -ge 1 ]; then
    if [ -n "$REALITY_COUNT" ]; then
        echo "❌ Cannot combine positional Reality count ($REALITY_COUNT) with extra -ap/--panel-ports (${EXTRA_PANEL_PORTS[*]})."
        print_usage
        exit 1
    fi
    REALITY_COUNT="${#EXTRA_PANEL_PORTS[@]}"
    for (( idx=0; idx<${#EXTRA_PANEL_PORTS[@]}; idx++ )); do
        ARG_PORTS[$((idx + 1))]="${EXTRA_PANEL_PORTS[$idx]}"
    done
fi

DEFAULT_SNI="playstation.net"
CLIENT_UUID="34452b02-3c1f-50ed-8bf0-1d840deafd4e"

# Static Reality X25519 keypair (same for all inbounds & runs)
REALITY_PRIV_KEY="WFa3zcWPgdE9t8GvtHg1gKgRdksCs4s9CBjLSfrgEEs"
REALITY_PUB_KEY="BKquXLXaybmPYfJjwdcAZU8dEIl95jLQ2NbdcKlBH1A"

# Static Gaming-Optimized VLESS Encryption X25519 keypair (native + 0rtt/600s + minimal 35B padding, 0ms extra delay)
VLESS_DECRYPT="mlkem768x25519plus.native.600s.100-35-35.2KYvaO00lr-QQQjfLG914DWKQYEpjPnNKtqvPusjSko"
VLESS_ENCRYPT="mlkem768x25519plus.native.0rtt.100-35-35.0-6LfHQ66UdK4ufD82XAaDPTVhBrN3jwmW1tn2Tp-yQ"

if [ "$REALITY_ONLY" -eq 1 ]; then
    echo "---[ sing-box-extended VLESS Reality (TCP Vision) Only Startup Script ]---"
    echo "✅ Server Mode: VLESS Reality (TCP Vision) Only (No HTTP)"
    echo "✅ Static Reality Public Key (pbk): $REALITY_PUB_KEY"
elif [ "$ENABLE_REALITY" -eq 1 ]; then
    echo "---[ sing-box-extended VLESS + TCP HTTP & Reality (TCP Vision) Startup Script ]---"
    echo "✅ Server Mode: VLESS + HTTP/1.1 (Gaming VLESS Encryption, Accepts ANY Host) + VLESS Reality (TCP Vision)"
    echo "✅ Static Reality Public Key (pbk): $REALITY_PUB_KEY"
else
    echo "---[ sing-box-extended VLESS + HTTP Startup Script ]---"
    echo "✅ Server Mode: VLESS + HTTP/1.1 (Gaming VLESS Encryption, Accepts ANY Host)"
fi
echo "✅ Default Link SNI/Host: $DEFAULT_SNI"
echo "✅ Static UUID: $CLIENT_UUID"

SINGBOX_BIN="/usr/local/bin/sing-box"
CONFIG_DIR="/usr/local/etc/sing-box"
CONFIG_PATH="${CONFIG_DIR}/config.json"
SINGBOX_REPO="shtorm-7/sing-box-extended"

mkdir -p "$CONFIG_DIR" /usr/local/bin

# Ensure TMPDIR exists (fixes mktemp failure in /home/container/.tmp)
if [ -n "${TMPDIR:-}" ]; then
    mkdir -p "$TMPDIR" 2>/dev/null || export TMPDIR="/tmp"
else
    export TMPDIR="/tmp"
fi
mkdir -p "$TMPDIR"

for cmd in curl tar; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "❌ Required command '$cmd' not found. Please install it first."
        exit 1
    fi
done

ARCH_RAW=$(uname -m)
case "$ARCH_RAW" in
    x86_64|amd64) SB_ARCH="amd64" ;;
    aarch64|arm64) SB_ARCH="arm64" ;;
    armv7l|armv7) SB_ARCH="armv7" ;;
    armv6l) SB_ARCH="armv6" ;;
    i386|i686) SB_ARCH="386" ;;
    riscv64) SB_ARCH="riscv64" ;;
    s390x) SB_ARCH="s390x" ;;
    ppc64le) SB_ARCH="ppc64le" ;;
    *) echo "❌ Unsupported architecture: $ARCH_RAW"; exit 1 ;;
esac

CURRENT_VERSION=""
if [ -x "$SINGBOX_BIN" ]; then
    CURRENT_VERSION=$("$SINGBOX_BIN" version 2>/dev/null | head -n 1 | awk '{print $3}')
fi

echo "Checking for sing-box-extended updates (${SINGBOX_REPO})..."
LATEST_TAG=""
API_JSON=$(curl -fsSL --connect-timeout 10 --max-time 20 "https://api.github.com/repos/${SINGBOX_REPO}/releases/latest" 2>/dev/null || true)
if [ -n "$API_JSON" ]; then
    LATEST_TAG=$(echo "$API_JSON" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | sed -E 's/.*"([^"]+)"$/\1/' || true)
fi

# Fallback via GitHub redirect if API is rate-limited
if [ -z "$LATEST_TAG" ]; then
    REDIRECT_URL=$(curl -fsIL -o /dev/null -w '%{url_effective}' --connect-timeout 10 --max-time 20 "https://github.com/${SINGBOX_REPO}/releases/latest" 2>/dev/null || true)
    case "$REDIRECT_URL" in
        */releases/tag/*)
            LATEST_TAG="${REDIRECT_URL##*/}"
            ;;
    esac
fi

LATEST_VERSION="${LATEST_TAG#v}"

if [ -n "$LATEST_VERSION" ]; then
    if [ "$CURRENT_VERSION" = "$LATEST_VERSION" ] && [ -x "$SINGBOX_BIN" ]; then
        echo "✅ sing-box-extended is already up to date (v${CURRENT_VERSION})."
    else
        echo "Installing/Updating sing-box-extended (${CURRENT_VERSION:-none} -> ${LATEST_VERSION})..."
        ASSET_NAME="sing-box-${LATEST_VERSION}-linux-${SB_ARCH}.tar.gz"
        DOWNLOAD_URL="https://github.com/${SINGBOX_REPO}/releases/download/${LATEST_TAG}/${ASSET_NAME}"

        TMP_DIR=$(mktemp -d)
        TMP_TAR="${TMP_DIR}/sing-box.tar.gz"
        DOWNLOAD_OK=1

        if ! curl -fsSL --connect-timeout 15 --max-time 180 "$DOWNLOAD_URL" -o "$TMP_TAR"; then
            ALT_ASSET_NAME="sing-box-${LATEST_VERSION}-linux-${SB_ARCH}-glibc.tar.gz"
            ALT_DOWNLOAD_URL="https://github.com/${SINGBOX_REPO}/releases/download/${LATEST_TAG}/${ALT_ASSET_NAME}"
            echo "⚠️ Primary archive failed (${ASSET_NAME}). Trying ${ALT_ASSET_NAME}..."
            if ! curl -fsSL --connect-timeout 15 --max-time 180 "$ALT_DOWNLOAD_URL" -o "$TMP_TAR"; then
                DOWNLOAD_OK=0
            fi
        fi

        if [ "$DOWNLOAD_OK" -eq 1 ] && tar -xzf "$TMP_TAR" -C "$TMP_DIR" 2>/dev/null; then
            EXTRACTED_BIN=$(find "$TMP_DIR" -type f -name "sing-box" | head -n 1)
            if [ -z "$EXTRACTED_BIN" ]; then
                rm -rf "$TMP_DIR"
                echo "❌ sing-box binary not found inside downloaded archive."
                exit 1
            fi

            pkill -f "sing-box run" 2>/dev/null || true
            sleep 1

            cp -f "$EXTRACTED_BIN" "${SINGBOX_BIN}.tmp"
            chmod 755 "${SINGBOX_BIN}.tmp"
            mv -f "${SINGBOX_BIN}.tmp" "$SINGBOX_BIN"

            EXTRACTED_LIB=$(find "$TMP_DIR" -type f -name "libcronet.so" | head -n 1 || true)
            if [ -n "$EXTRACTED_LIB" ]; then
                mkdir -p /usr/local/lib
                cp -f "$EXTRACTED_LIB" /usr/local/lib/libcronet.so 2>/dev/null || true
                ldconfig 2>/dev/null || true
            fi

            rm -rf "$TMP_DIR"
            echo "✅ Installed sing-box-extended v${LATEST_VERSION}."
        else
            rm -rf "$TMP_DIR"
            if [ -x "$SINGBOX_BIN" ]; then
                echo "⚠️ Failed to download/extract update. Continuing with installed version (${CURRENT_VERSION:-unknown})."
            else
                echo "❌ Failed to download sing-box-extended from $DOWNLOAD_URL"
                exit 1
            fi
        fi
    fi
else
    if [ -x "$SINGBOX_BIN" ]; then
        echo "⚠️ Could not check GitHub for updates. Continuing with installed version (${CURRENT_VERSION:-unknown})."
    else
        echo "❌ Could not fetch latest sing-box-extended release from GitHub and no binary is installed."
        exit 1
    fi
fi

if [ ! -x "$SINGBOX_BIN" ]; then
    echo "❌ sing-box binary not found at $SINGBOX_BIN after installation."
    exit 1
fi
"$SINGBOX_BIN" version | head -n 1 || true

if [ -z "${SERVER_PORT:-}" ]; then
    if [ "$REALITY_ONLY" -eq 1 ]; then
        read -rp "SERVER_PORT (Recommended 443) [443]: " SERVER_PORT
        SERVER_PORT=${SERVER_PORT:-443}
    else
        read -rp "SERVER_PORT (Recommended 80) [80]: " SERVER_PORT
        SERVER_PORT=${SERVER_PORT:-80}
    fi
fi
while ! is_valid_port "$SERVER_PORT"; do
    echo "❌ Invalid port. Enter a number between 1 and 65535:"
    read -rp "SERVER_PORT: " SERVER_PORT
done
SERVER_PORT=$(echo "$SERVER_PORT" | tr -d '[:space:]')
echo "✅ Using Port: $SERVER_PORT"

REALITY_PORTS=()
REALITY_SNIS=()

if [ "$REALITY_ONLY" -eq 1 ]; then
    SERVER_R_SNI="${SHARED_SNI:-$DEFAULT_SNI}"
    REALITY_PORTS+=("$SERVER_PORT")
    REALITY_SNIS+=("$SERVER_R_SNI")
    echo "✅ Reality TCP Vision (SERVER_PORT) -> Port: $SERVER_PORT | SNI: $SERVER_R_SNI | pbk: $REALITY_PUB_KEY"
fi

if [ "$ENABLE_REALITY" -eq 1 ]; then
    if [ -z "$REALITY_COUNT" ]; then
        if [ "$REALITY_ONLY" -eq 1 ]; then
            REALITY_COUNT=0
        else
            echo ""
            read -rp "How many Reality inbounds to create (1 or more)? [1]: " REALITY_COUNT
            REALITY_COUNT=${REALITY_COUNT:-1}
            while ! is_pos_int "$REALITY_COUNT"; do
                echo "❌ Invalid number. Enter a positive integer (1 or more):"
                read -rp "How many Reality inbounds to create (1 or more)? [1]: " REALITY_COUNT
                REALITY_COUNT=${REALITY_COUNT:-1}
            done
        fi
    else
        if [ "$REALITY_ONLY" -eq 1 ]; then
            echo "✅ Creating $REALITY_COUNT additional Reality TCP Vision inbound(s) (Total: $((REALITY_COUNT + 1)))"
        else
            echo "✅ Creating $REALITY_COUNT Reality TCP Vision inbound(s)"
        fi
    fi

    if [ -n "$SHARED_SNI" ] && [ "$REALITY_COUNT" -ge 1 ]; then
        echo "✅ Using shared Reality SNI: $SHARED_SNI"
    fi

    USED_PORTS=("$SERVER_PORT")

    for (( i=1; i<=REALITY_COUNT; i++ )); do
        echo ""
        echo "--- Reality Inbound #$i ---"
        DEFAULT_R_PORT=""
        if [ "$i" -eq 1 ] && [ "$SERVER_PORT" != "443" ]; then
            DEFAULT_R_PORT="443"
        fi

        PRESET_PORT="${ARG_PORTS[$i]:-}"
        while true; do
            if [ -n "$PRESET_PORT" ]; then
                R_PORT="$PRESET_PORT"
                PRESET_PORT=""
            else
                if [ -n "$DEFAULT_R_PORT" ]; then
                    read -rp "Reality #$i Port [$DEFAULT_R_PORT]: " R_PORT
                    R_PORT=${R_PORT:-$DEFAULT_R_PORT}
                else
                    read -rp "Reality #$i Port: " R_PORT
                fi
                R_PORT=$(echo "$R_PORT" | tr -d '[:space:]')
            fi

            if ! is_valid_port "$R_PORT"; then
                echo "❌ Invalid port. Enter a number between 1 and 65535."
                continue
            fi

            PORT_CONFLICT=0
            for used in "${USED_PORTS[@]}"; do
                if [ "$R_PORT" = "$used" ]; then
                    PORT_CONFLICT=1
                    break
                fi
            done
            if [ "$PORT_CONFLICT" -eq 1 ]; then
                echo "❌ Port $R_PORT is already in use by another inbound. Choose a different port."
                DEFAULT_R_PORT=""
                continue
            fi
            break
        done
        USED_PORTS+=("$R_PORT")

        if [ -n "${ARG_SNIS[$i]:-}" ]; then
            R_SNI="${ARG_SNIS[$i]}"
        elif [ -n "$SHARED_SNI" ]; then
            R_SNI="$SHARED_SNI"
        elif [ "$USED_PANEL_MODE" -eq 1 ] || [ ! -t 0 ]; then
            R_SNI="$DEFAULT_SNI"
        else
            while true; do
                read -rp "Reality #$i SNI (e.g. playstation.net) [playstation.net]: " R_SNI
                R_SNI=${R_SNI:-playstation.net}
                R_SNI=$(clean_sni "$R_SNI")
                if ! is_valid_sni "$R_SNI"; then
                    echo "❌ Invalid SNI domain. Enter a valid hostname (e.g. playstation.net)."
                    continue
                fi
                break
            done
        fi

        REALITY_PORTS+=("$R_PORT")
        REALITY_SNIS+=("$R_SNI")

        echo "✅ Reality #$i -> Port: $R_PORT | SNI: $R_SNI | pbk: $REALITY_PUB_KEY"
    done
fi

SERVER_IP=$(curl -fs4 --connect-timeout 5 ifconfig.me || curl -fs4 --connect-timeout 5 api.ipify.org || curl -fs4 --connect-timeout 5 icanhazip.com || true)

{
    cat << JSON
{
  "log": {
    "disabled": true
  },
  "dns": {
    "servers": [
      {
        "type": "local",
        "tag": "local"
      }
    ]
  },
  "inbounds": [
JSON

    FIRST_INBOUND=1
    if [ "$REALITY_ONLY" -eq 0 ]; then
        FIRST_INBOUND=0
        cat << JSON
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "0.0.0.0",
      "listen_port": ${SERVER_PORT},
      "users": [
        {
          "name": "nrnet",
          "uuid": "${CLIENT_UUID}"
        }
      ],
      "decryption": "${VLESS_DECRYPT}",
      "transport": {
        "type": "http",
        "path": "/",
        "method": "GET"
      }
    }
JSON
    fi

    if [ "$ENABLE_REALITY" -eq 1 ]; then
        for (( idx=0; idx<${#REALITY_PORTS[@]}; idx++ )); do
            R_NUM=$((idx + 1))
            R_PORT="${REALITY_PORTS[$idx]}"
            R_SNI="${REALITY_SNIS[$idx]}"
            COMMA=","
            if [ "$FIRST_INBOUND" -eq 1 ]; then
                COMMA=""
                FIRST_INBOUND=0
            fi
            cat << JSON
    ${COMMA}{
      "type": "vless",
      "tag": "vless-reality-${R_NUM}",
      "listen": "0.0.0.0",
      "listen_port": ${R_PORT},
      "users": [
        {
          "name": "nrnet-reality-${R_NUM}",
          "uuid": "${CLIENT_UUID}",
          "flow": "xtls-rprx-vision"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "${R_SNI}",
        "reality": {
          "enabled": true,
          "handshake": {
            "server": "dl.google.com",
            "server_port": 443
          },
          "private_key": "${REALITY_PRIV_KEY}",
          "short_id": [
            ""
          ]
        }
      }
    }
JSON
        done
    fi

    cat << JSON
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "final": "direct",
    "default_domain_resolver": "local"
  }
}
JSON
} > "$CONFIG_PATH"
chmod 644 "$CONFIG_PATH"

echo "Validating configuration..."
if ! "$SINGBOX_BIN" check -c "$CONFIG_PATH"; then
    echo "❌ Config validation failed, aborting."
    exit 1
fi

echo "Stopping any existing xray / sing-box processes..."
systemctl stop xray 2>/dev/null || true
systemctl stop sing-box 2>/dev/null || true
pkill -f "xray run" 2>/dev/null || true
pkill -f "sing-box run" 2>/dev/null || true
sleep 1

echo "Starting sing-box-extended with nohup..."
nohup "$SINGBOX_BIN" run -c "$CONFIG_PATH" > /dev/null 2>&1 &
sleep 1

if pgrep -f "sing-box run" > /dev/null; then
    echo "sing-box-extended is up and running in background."
else
    echo "⚠️ Process failed to stay alive. Test manually with: $SINGBOX_BIN run -c $CONFIG_PATH"
fi

echo ""
echo "=========================================================="
if [ "$REALITY_ONLY" -eq 0 ]; then
    echo ""
    echo "vless://${CLIENT_UUID}@${SERVER_IP}:${SERVER_PORT}?encryption=${VLESS_ENCRYPT}&security=none&type=tcp&headerType=http&host=${DEFAULT_SNI}&path=%2F#Nr-${SERVER_PORT}"
fi
if [ "$ENABLE_REALITY" -eq 1 ]; then
    for (( idx=0; idx<${#REALITY_PORTS[@]}; idx++ )); do
        R_PORT="${REALITY_PORTS[$idx]}"
        R_SNI="${REALITY_SNIS[$idx]}"
        echo ""
        echo "vless://${CLIENT_UUID}@${SERVER_IP}:${R_PORT}?encryption=none&security=reality&sni=${R_SNI}&fp=chrome&pbk=${REALITY_PUB_KEY}&type=tcp&flow=xtls-rprx-vision#Nr-${R_SNI}-${R_PORT}"
    done
fi
echo ""
echo "=========================================================="
EOF
}

echo "Generating proxy script..."
generate_nrnet "$NRNET_SCRIPT"
chmod +x "$NRNET_SCRIPT"

if [ "$#" -gt 0 ]; then
    exec bash "$NRNET_SCRIPT" "$@"
fi

echo " ╔══════════════════════════════════════════╗"
echo " ║            ✅ SETUP COMPLETE             ║"
echo " ╠══════════════════════════════════════════╣"
echo "Script By Nour Dalal"
echo "Done (s)! Run with:"
echo "bash $NRNET_SCRIPT"
echo " ╚══════════════════════════════════════════╝"
