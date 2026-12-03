#!/bin/sh
# Minecraft for the notch, on the server. Each step is separate and shown before it runs.
#   sh install.sh kc              ~/bin/kc and ~/.config/kc.conf (no sudo)
#   sh install.sh sudoers         writes the sudoers rule for you to check and install (prints the command)
#   sudo sh install.sh firewall   RCON (25575) reachable from this machine only, also after reboots
#   sh install.sh rcon            turns RCON on with a long random password made here; needs a restart after
# Settings in ~/.config/kc.conf: DIR (server folder), SERVICE (its systemd unit), PLAYIT (tunnel unit).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
conf="$HOME/.config/kc.conf"
val() { [ -f "$conf" ] && sed -n "s/^$1=//p" "$conf" | tail -1; }
dir=$(val DIR); dir=${dir:-$HOME/minecraft}; case "$dir" in "~"*) dir="$HOME${dir#\~}" ;; esac
service=$(val SERVICE); service=${service:-minecraft}
playit=$(val PLAYIT); playit=${playit:-playit}
case "${1:-}" in
kc)
    mkdir -p "$HOME/bin" "$HOME/.config"
    install -m 755 "$here/kc" "$HOME/bin/kc"
    [ -f "$conf" ] || printf 'DIR=%s\nSERVICE=%s\nPLAYIT=%s\n' "$dir" "$service" "$playit" > "$conf"
    "$HOME/bin/kc" selftest --json
    ;;
sudoers)
    # only start|stop|restart|status of the server, and restarting the tunnel
    out="$HOME/sudoers-$service"
    u=$(id -un)
    s=/usr/bin/systemctl
    printf '# /etc/sudoers.d/%s: the notch may start, stop, restart and check the server, and restart the tunnel.\n%s ALL=(root) NOPASSWD: %s start %s, %s stop %s, %s restart %s, %s status %s, %s restart %s\n' \
        "$service" "$u" "$s" "$service" "$s" "$service" "$s" "$service" "$s" "$service" "$s" "$playit" > "$out"
    cat "$out"
    echo
    echo "Check it, then install it with:"
    echo "  sudo visudo -cf $out && sudo install -m 440 -o root -g root $out /etc/sudoers.d/$service"
    ;;
firewall)
    [ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
    cat > /etc/systemd/system/rcon-local-only.service <<'UNIT'
[Unit]
Description=Minecraft RCON (25575) from this machine only
After=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/iptables -I INPUT -p tcp --dport 25575 ! -i lo -j DROP
ExecStart=/usr/sbin/ip6tables -I INPUT -p tcp --dport 25575 ! -i lo -j DROP
ExecStop=/usr/sbin/iptables -D INPUT -p tcp --dport 25575 ! -i lo -j DROP
ExecStop=/usr/sbin/ip6tables -D INPUT -p tcp --dport 25575 ! -i lo -j DROP

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now rcon-local-only.service
    iptables -S INPUT | grep 25575
    ;;
rcon)
    p="$dir/server.properties"
    [ -f "$p" ] || { echo "no $p"; exit 1; }
    cp -p "$p" "$p.bak-$(date +%Y%m%d-%H%M%S)"
    pw=$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')
    tmp=$(mktemp "$dir/.properties.XXXXXX")
    grep -vE '^(enable-rcon|rcon\.port|rcon\.password|broadcast-rcon-to-ops)=' "$p" > "$tmp"
    printf 'enable-rcon=true\nrcon.port=25575\nrcon.password=%s\nbroadcast-rcon-to-ops=false\n' "$pw" >> "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$p"
    echo "RCON is on in server.properties (password kept only there). Restart the server for it to start listening."
    ;;
*) sed -n '2,7p' "$0" ;;
esac
