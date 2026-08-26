#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
# Termux Minecraft Server Setup (Paper + playit.gg)
# Phase 1 script: run this inside Termux on Android.
# ============================================================

set -e

echo "=== Termux Minecraft Server Setup ==="
echo ""

# ---- 1. Packages ----
echo "Installing dependencies..."
pkg update -y
pkg install -y openjdk-17 wget curl jq termux-api termux-services

# ---- 2. Keep Android from sleeping the CPU while this runs ----
termux-wake-lock

# ---- 3. Server directory ----
SERVER_DIR="$HOME/minecraft-server"
mkdir -p "$SERVER_DIR"
cd "$SERVER_DIR"

USER_AGENT="termux-mc-setup/1.0 (https://github.com/SkuxSaint/termux-minecraft-server)"

# ---- 4. Pick a Minecraft version ----
read -p "Minecraft version (e.g. 1.21.10), or press Enter for latest: " MC_VERSION

if [ -z "$MC_VERSION" ]; then
  MC_VERSION=$(curl -s -H "User-Agent: $USER_AGENT" \
    "https://fill.papermc.io/v3/projects/paper" | \
    jq -r '.versions | to_entries[0] | .value[0]')
fi

echo "Using Minecraft version: $MC_VERSION"

# ---- 5. Find the latest stable Paper build for that version ----
BUILDS_RESPONSE=$(curl -s -H "User-Agent: $USER_AGENT" \
  "https://fill.papermc.io/v3/projects/paper/versions/${MC_VERSION}/builds")

JAR_URL=$(echo "$BUILDS_RESPONSE" | \
  jq -r 'first(.[] | select(.channel == "STABLE") | .downloads."server:default".url) // "null"')

if [ "$JAR_URL" == "null" ]; then
  echo "No stable Paper build found for $MC_VERSION. Check the version number and try again."
  exit 1
fi

echo "Downloading Paper server jar..."
curl -L -o paper.jar "$JAR_URL"

# ---- 6. Work out a safe memory allocation for this phone ----
TOTAL_MEM_KB=$(grep MemTotal /proc/meminfo | awk '{print $2}')
TOTAL_MEM_MB=$((TOTAL_MEM_KB / 1024))
ALLOC_MB=$((TOTAL_MEM_MB * 50 / 100))
if [ "$ALLOC_MB" -gt 4096 ]; then
  ALLOC_MB=4096
fi
if [ "$ALLOC_MB" -lt 512 ]; then
  ALLOC_MB=512
fi
echo "Detected ${TOTAL_MEM_MB}MB RAM. Allocating ${ALLOC_MB}MB to the server."

# ---- 7. First run to generate eula.txt (expected to exit immediately) ----
echo "Running first-time setup (this is expected to stop right away)..."
java -Xms512M -Xmx"${ALLOC_MB}"M -jar paper.jar nogui || true

# ---- 8. Require explicit EULA acceptance, don't do it silently ----
if [ -f eula.txt ]; then
  echo ""
  echo "Mojang's EULA: https://www.minecraft.net/en-us/eula"
  read -p "Type 'I agree' to accept it and continue: " AGREEMENT
  if [ "$AGREEMENT" != "I agree" ]; then
    echo "EULA not accepted. Exiting without starting the server."
    exit 1
  fi
  sed -i 's/eula=false/eula=true/' eula.txt
fi

# ---- 9. Default to a private, whitelisted server ----
if [ -f server.properties ]; then
  for KEY in white-list online-mode; do
    if grep -q "^${KEY}=" server.properties; then
      sed -i "s/^${KEY}=.*/${KEY}=true/" server.properties
    else
      echo "${KEY}=true" >> server.properties
    fi
  done
fi
echo "Server set to whitelist-only by default."

# ---- 10. Launch script with Aikar's flags and auto-restart ----
cat > start.sh << STARTEOF
#!/data/data/com.termux/files/usr/bin/bash
cd "$SERVER_DIR"
termux-wake-lock

while true; do
  java -Xms512M -Xmx${ALLOC_MB}M \\
    -XX:+UseG1GC -XX:+ParallelRefProcEnabled -XX:MaxGCPauseMillis=200 \\
    -XX:+UnlockExperimentalVMOptions -XX:+DisableExplicitGC \\
    -XX:+AlwaysPreTouch -XX:G1NewSizePercent=30 -XX:G1MaxNewSizePercent=40 \\
    -XX:G1HeapRegionSize=8M -XX:G1ReservePercent=20 -XX:G1HeapWastePercent=5 \\
    -XX:G1MixedGCCountTarget=4 -XX:InitiatingHeapOccupancyPercent=15 \\
    -XX:G1MixedGCLiveThresholdPercent=90 -XX:G1RSetUpdatingPauseTimePercent=5 \\
    -XX:SurvivorRatio=32 -XX:+PerfDisableSharedMem -XX:MaxTenuringThreshold=1 \\
    -jar paper.jar nogui

  echo "Server process stopped. Restarting in 5 seconds (Ctrl+C to cancel)..."
  sleep 5
done
STARTEOF
chmod +x start.sh

# ---- 11. playit.gg agent ----
echo ""
echo "Setting up the playit.gg tunnel agent..."
PLAYIT_DIR="$HOME/playit"
mkdir -p "$PLAYIT_DIR"
cd "$PLAYIT_DIR"

ARCH=$(uname -m)
case "$ARCH" in
  aarch64) PLAYIT_BIN="playit-linux-aarch64" ;;
  armv7l)  PLAYIT_BIN="playit-linux-armv7" ;;
  *) echo "Unrecognized architecture: $ARCH. Get the matching binary manually from https://github.com/playit-cloud/playit-agent/releases"; PLAYIT_BIN="" ;;
esac

if [ -n "$PLAYIT_BIN" ]; then
  curl -L -o playit "https://github.com/playit-cloud/playit-agent/releases/latest/download/${PLAYIT_BIN}"
  chmod +x playit

  echo "Testing the playit binary..."
  if ! ./playit --version > /dev/null 2>&1; then
    echo ""
    echo "playit didn't run directly in Termux. This happens because it's built for"
    echo "standard Linux (glibc) and Termux uses Android's own C library."
    echo "Fix: install a proot Linux distro and run playit inside that instead:"
    echo "  pkg install proot-distro"
    echo "  proot-distro install ubuntu"
    echo "  proot-distro login ubuntu"
    echo "  (then re-run the curl command above for playit inside that shell)"
  fi
fi

cat > start-playit.sh << 'PLAYITEOF'
#!/data/data/com.termux/files/usr/bin/bash
cd "$HOME/playit"
./playit
PLAYITEOF
chmod +x start-playit.sh

# ---- 12. Summary ----
echo ""
echo "=== Setup complete ==="
echo "Server files: $SERVER_DIR"
echo "Start the server:        $SERVER_DIR/start.sh"
echo "Start the tunnel (separate Termux session): $PLAYIT_DIR/start-playit.sh"
echo ""
echo "First time playit runs, it prints a claim URL. Open it once in a browser"
echo "to link the tunnel to a playit.gg account and get a connect address."
echo ""
echo "The server is whitelist-only by default. Once it's running, add friends"
echo "from the server console with: whitelist add <their-minecraft-username>"
echo ""
echo "Also worth doing now, outside this script:"
echo "  - Install the Termux:API app (F-Droid or GitHub) so termux-wake-lock works"
echo "  - Set Termux's battery usage to Unrestricted in Android settings"
echo "  - Keep the phone plugged in and on Wi-Fi while the server runs"
