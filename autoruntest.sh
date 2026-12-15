#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
NRNET_SCRIPT="${SCRIPT_DIR}/nrnet.sh"

DEP_LOCK_FILE="/etc/os_deps_installed"

if [ ! -f "$DEP_LOCK_FILE" ] || ! command -v curl >/dev/null 2>&1 || ! command -v tar >/dev/null 2>&1; then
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
RECONFIG=0
REALITY_COUNT=""
SHARED_SNI=""
ARG_PORTS=()
ARG_SNIS=()

SB_BIN="/usr/local/bin/sing-box"
CONFIG_DIR="/usr/local/etc/sing-box"
CONFIG_PATH="${CONFIG_DIR}/config.json"
STATE_FILE="${CONFIG_DIR}/nrnet.conf"
LOG_FILE="/tmp/sing-box.log"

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

print_usage() {
    echo "Usage: bash $0                                                   (Auto-apply saved / HTTP only)"
    echo "       bash $0 --reconfig                                        (Reconfigure interactively)"
    echo "       bash $0 [count] [port1 sni1 port2 sni2 ...]               (HTTP + Reality)"
    echo "       bash $0 [count] [shared_sni] [port1 port2 ...]            (HTTP + Reality)"
    echo "       bash $0 [shared_sni]                                      (HTTP + Reality)"
    echo "       bash $0 -rl [shared_sni]                                  (Reality only on SERVER_PORT)"
    echo "       bash $0 -rl [count] [port1 sni1 port2 sni2 ...]           (Reality only: SERVER_PORT + count)"
    echo "       bash $0 -rl [count] [shared_sni] [port1 port2 ...]        (Reality only: SERVER_PORT + count)"
    echo "       bash $0 -rl [shared_sni] [count]                          (Reality only: SERVER_PORT + count)"
    echo "Examples:"
    echo "  bash $0"
    echo "  bash $0 --reconfig"
    echo "  bash $0 3"
    echo "  bash $0 3 playstation.net"
    echo "  bash $0 3 25563 playstation.net 8443 www.microsoft.com 2053 www.cloudflare.com"
    echo "  bash $0 3 playstation.net 25563 8443 2053"
    echo "  bash $0 -rl"
    echo "  bash $0 -rl 1"
    echo "  bash $0 -rl 2 25563 playstation.net 8443 www.microsoft.com"
    echo "  bash $0 -rl 2 playstation.net 25563 8443"
}

POS_ARGS=()
for arg in "$@"; do
    if [ "$arg" = "-rl" ]; then
        REALITY_ONLY=1
    elif [ "$arg" = "--reconfig" ] || [ "$arg" = "-r" ]; then
        RECONFIG=1
    elif [ "$arg" = "-h" ] || [ "$arg" = "--help" ]; then
        print_usage
        exit 0
    else
        POS_ARGS+=("$arg")
    fi
done
if [ "${#POS_ARGS[@]}" -gt 0 ]; then
    set -- "${POS_ARGS[@]}"
else
    set --
fi

if [ "$REALITY_ONLY" -eq 1 ] || [ "$#" -ge 1 ]; then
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

DEFAULT_SNI="playstation.net"
CLIENT_UUID="34452b02-3c1f-50ed-8bf0-1d840deafd4e"

# Static Reality X25519 keypair (same for all inbounds & runs)
REALITY_PRIV_KEY="WFa3zcWPgdE9t8GvtHg1gKgRdksCs4s9CBjLSfrgEEs"
REALITY_PUB_KEY="BKquXLXaybmPYfJjwdcAZU8dEIl95jLQ2NbdcKlBH1A"

# Static Gaming-Optimized VLESS Encryption X25519 keypair (native + 0rtt/600s + minimal 35B padding)
VLESS_DECRYPT="mlkem768x25519plus.native.600s.100-35-35.2KYvaO00lr-QQQjfLG914DWKQYEpjPnNKtqvPusjSko"
VLESS_ENCRYPT="mlkem768x25519plus.native.0rtt.100-35-35.0-6LfHQ66UdK4ufD82XAaDPTVhBrN3jwmW1tn2Tp-yQ"

mkdir -p "$CONFIG_DIR" /usr/local/bin

# Ensure TMPDIR exists (fixes mktemp failure in containers)
if [ -n "${TMPDIR:-}" ]; then
    mkdir -p "$TMPDIR" 2>/dev/null || export TMPDIR="/tmp"
else
    export TMPDIR="/tmp"
fi
mkdir -p "$TMPDIR"

# --- Auto-check & Install/Update sing-box-extended ---
ARCH_RAW=$(uname -m)
case "$ARCH_RAW" in
    x86_64|amd64) SB_ARCH="amd64" ;;
    aarch64|arm64) SB_ARCH="arm64" ;;
    armv7l|armv7) SB_ARCH="armv7" ;;
    i386|i686) SB_ARCH="386" ;;
    riscv64) SB_ARCH="riscv64" ;;
    s390x) SB_ARCH="s390x" ;;
    *) echo "❌ Unsupported architecture: $ARCH_RAW"; exit 1 ;;
esac

INSTALLED_VER=""
if [ -x "$SB_BIN" ]; then
    INSTALLED_VER=$("$SB_BIN" version 2>/dev/null | awk 'NR==1{print $3}' || true)
fi

echo "Checking for sing-box-extended updates..."
LATEST_URL=$(curl -fsSLI --max-time 15 -o /dev/null -w '%{url_effective}' "https://github.com/shtorm-7/sing-box-extended/releases/latest" 2>/dev/null || true)
LATEST_TAG="${LATEST_URL##*/}"

if [ -z "$LATEST_TAG" ] || [ "$LATEST_TAG" = "latest" ] || ! echo "$LATEST_TAG" | grep -qE '^v[0-9]+\.'; then
    LATEST_TAG=$(curl -fsSL --max-time 15 "https://api.github.com/repos/shtorm-7/sing-box-extended/releases/latest" 2>/dev/null | grep -m1 '"tag_name"' | sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/' || true)
fi

if [ -z "$LATEST_TAG" ] || ! echo "$LATEST_TAG" | grep -qE '^v[0-9]+\.'; then
    if [ -x "$SB_BIN" ]; then
        echo "⚠️ Update check failed. Keeping installed sing-box-extended (${INSTALLED_VER:-unknown})."
    else
        echo "❌ Failed to resolve latest sing-box-extended release from GitHub."
        exit 1
    fi
else
    LATEST_VER="${LATEST_TAG#v}"
    if [ "$INSTALLED_VER" = "$LATEST_VER" ]; then
        echo "✅ sing-box-extended is already up to date (v${INSTALLED_VER})."
    else
        echo "⬇️ Installing/Updating sing-box-extended (${INSTALLED_VER:-none} -> ${LATEST_VER})..."
        DOWNLOAD_URL="https://github.com/shtorm-7/sing-box-extended/releases/download/${LATEST_TAG}/sing-box-${LATEST_VER}-linux-${SB_ARCH}.tar.gz"
        TMP_TAR=$(mktemp)
        TMP_EXTRACT=$(mktemp -d)
        if ! curl -fsSL "$DOWNLOAD_URL" -o "$TMP_TAR"; then
            echo "❌ Failed to download: $DOWNLOAD_URL"
            rm -rf "$TMP_TAR" "$TMP_EXTRACT"
            exit 1
        fi
        tar -xzf "$TMP_TAR" -C "$TMP_EXTRACT"
        EXTRACTED_BIN=$(find "$TMP_EXTRACT" -type f -name "sing-box" | head -n 1)
        if [ -z "$EXTRACTED_BIN" ] || [ ! -s "$EXTRACTED_BIN" ]; then
            echo "❌ sing-box binary not found inside downloaded archive."
            rm -rf "$TMP_TAR" "$TMP_EXTRACT"
            exit 1
        fi
        chmod 755 "$EXTRACTED_BIN"
        mv -f "$EXTRACTED_BIN" "${SB_BIN}.new"
        mv -f "${SB_BIN}.new" "$SB_BIN"
        rm -rf "$TMP_TAR" "$TMP_EXTRACT"
        echo "✅ Updated sing-box-extended to v${LATEST_VER}."
    fi
fi

if [ ! -x "$SB_BIN" ]; then
    echo "❌ sing-box binary not found at $SB_BIN after installation."
    exit 1
fi
"$SB_BIN" version | head -n 1 || true

# --- Load saved state if running unattended without new CLI options ---
USE_SAVED=0
if [ "$RECONFIG" -eq 0 ] && [ "$REALITY_ONLY" -eq 0 ] && [ "$#" -eq 0 ] && [ -f "$STATE_FILE" ]; then
    # shellcheck disable=SC1090
    source "$STATE_FILE"
    REALITY_ONLY="${SAVED_REALITY_ONLY:-0}"
    ENABLE_REALITY="${SAVED_ENABLE_REALITY:-0}"
    if [ -z "${SERVER_PORT:-}" ]; then
        SERVER_PORT="${SAVED_SERVER_PORT:-}"
    fi
    REALITY_PORTS=("${SAVED_REALITY_PORTS[@]}")
    REALITY_SNIS=("${SAVED_REALITY_SNIS[@]}")
    USE_SAVED=1
    echo "ℹ️ Auto-applying saved configuration ($STATE_FILE). Run with --reconfig to change."
fi

if [ "$REALITY_ONLY" -eq 1 ]; then
    echo "---[ sing-box-extended VLESS Reality (TCP Vision) Only Startup Script ]---"
    echo "✅ Server Mode: VLESS Reality (TCP Vision) Only (No HTTP)"
    echo "✅ Static Reality Public Key (pbk): $REALITY_PUB_KEY"
elif [ "$ENABLE_REALITY" -eq 1 ]; then
    echo "---[ sing-box-extended VLESS + HTTP & Reality (TCP Vision) Startup Script ]---"
    echo "✅ Server Mode: VLESS + HTTP/1.1 (Gaming VLESS Encryption, Accepts ANY Host) + VLESS Reality (TCP Vision)"
    echo "✅ Static Reality Public Key (pbk): $REALITY_PUB_KEY"
else
    echo "---[ sing-box-extended VLESS + HTTP Startup Script ]---"
    echo "✅ Server Mode: VLESS + HTTP/1.1 (Gaming VLESS Encryption, Accepts ANY Host)"
fi
echo "✅ Default Link SNI/Host: $DEFAULT_SNI"
echo "✅ Static UUID: $CLIENT_UUID"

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

if [ "$USE_SAVED" -eq 0 ]; then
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
else
    # Keep port synchronized if SERVER_PORT env changed in REALITY_ONLY mode
    if [ "$REALITY_ONLY" -eq 1 ] && [ "${#REALITY_PORTS[@]}" -ge 1 ]; then
        REALITY_PORTS[0]="$SERVER_PORT"
    fi
fi

# Save current settings for unattended re-runs
{
    echo "SAVED_REALITY_ONLY=${REALITY_ONLY}"
    echo "SAVED_ENABLE_REALITY=${ENABLE_REALITY}"
    echo "SAVED_SERVER_PORT=${SERVER_PORT}"
    echo "SAVED_REALITY_PORTS=(${REALITY_PORTS[*]})"
    echo "SAVED_REALITY_SNIS=(${REALITY_SNIS[*]})"
} > "$STATE_FILE"
chmod 644 "$STATE_FILE"

SERVER_IP=$(curl -fs4 --max-time 5 ifconfig.me || curl -fs4 --max-time 5 api.ipify.org || curl -fs4 --max-time 5 icanhazip.com || echo "YOUR_SERVER_IP")
SERVER_IP=$(echo "$SERVER_IP" | tr -d '[:space:]')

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
          "name": "nrnet",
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
if ! "$SB_BIN" check -c "$CONFIG_PATH"; then
    echo "❌ Config validation failed, aborting."
    exit 1
fi

echo "Stopping any existing xray / sing-box processes..."
systemctl stop sing-box 2>/dev/null || true
systemctl stop xray 2>/dev/null || true
pkill -x sing-box 2>/dev/null || true
pkill -x xray 2>/dev/null || true
sleep 1

echo "Starting sing-box-extended with nohup..."
nohup "$SB_BIN" run -c "$CONFIG_PATH" > "$LOG_FILE" 2>&1 &
SB_PID=$!
sleep 1

if kill -0 "$SB_PID" 2>/dev/null; then
    echo "✅ sing-box-extended is up and running in background (PID: $SB_PID)."
else
    echo "⚠️ Process failed to stay alive. Log output:"
    cat "$LOG_FILE" 2>/dev/null || true
    echo "Test manually with: $SB_BIN run -c $CONFIG_PATH"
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

echo " ╔══════════════════════════════════════════╗"
echo " ║            ✅ SETUP COMPLETE             ║"
echo " ╠══════════════════════════════════════════╣"
echo "Script By Nour Dalal (sing-box-extended)"
echo "Running auto-update & config deployment..."
echo " ╚══════════════════════════════════════════╝"

exec bash "$NRNET_SCRIPT" "$@"
