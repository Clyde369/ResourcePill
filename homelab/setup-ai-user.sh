#!/bin/bash
# One-time setup on the homelab, run with sudo: an account for the notch's AI terminal.
# It may only work in the projects folder. No sudo, no Docker: it cannot reach the rest of the server
# or anyone else's things, whatever the AI decides to do.
# OWNER (you, default: whoever ran sudo), AI (its account, default OWNER-ai) and PROJECTS can be set.
#   scp homelab/setup-ai-user.sh homelab: && ssh -t homelab 'sudo bash setup-ai-user.sh && rm setup-ai-user.sh'
set -euo pipefail
OWNER=${OWNER:-${SUDO_USER:?run it with sudo}}
AI=${AI:-$OWNER-ai}
PROJECTS=${PROJECTS:-/srv/projects}

id "$OWNER" >/dev/null
if ! id "$AI" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash --comment "Notch AI terminal for $OWNER" "$AI"
    passwd --lock "$AI" >/dev/null # keys only
fi
for g in sudo docker adm lxd; do gpasswd -d "$AI" "$g" >/dev/null 2>&1 || true; done

# the projects: the AI owns them, you can work on them too (group), nobody else can see them
install -d -o "$AI" -g "$OWNER" -m 2770 "$PROJECTS" "$PROJECTS/.trash"
chmod 750 "/home/$AI"

# the same keys as you, so the notch on your Mac can sign in as it
install -d -o "$AI" -g "$AI" -m 700 "/home/$AI/.ssh"
install -o "$AI" -g "$AI" -m 600 "/home/$OWNER/.ssh/authorized_keys" "/home/$AI/.ssh/authorized_keys"
# files it makes can be changed by you as well
grep -q 'umask 002' "/home/$AI/.profile" 2>/dev/null || echo 'umask 002' >> "/home/$AI/.profile"

# its memory counts with yours (your 10 GB), if your limit slice exists
if systemctl cat "homelab-$OWNER.slice" >/dev/null 2>&1; then
    uid=$(id -u "$AI")
    mkdir -p "/etc/systemd/system/user-$uid.slice.d"
    printf '[Slice]\nMemoryMax=4G\nMemorySwapMax=1G\n' > "/etc/systemd/system/user-$uid.slice.d/90-ai-limit.conf"
    systemctl daemon-reload
fi

# Claude Code, for that account only
if [ ! -x "/home/$AI/.local/bin/claude" ]; then
    sudo -u "$AI" -H bash -c 'curl -fsSL https://claude.ai/install.sh | bash'
fi
echo
echo "Done. Next, sign Claude Code in once (it shows a link to open on your Mac):"
echo "  ssh -t $AI@$(hostname -I | awk '{print $1}') '~/.local/bin/claude'"
