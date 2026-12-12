#!/bin/bash
# Ships games/cs16 to the Wings node and runs build.sh (or a stats/ script) there as root.
# usage (from /root/hydrodactyl-infra): mise run cs16:deploy <classic|gungame|deathrun|zombieplague>
#        bash games/cs16/deploy.sh stats                    (mise run cs16:stats)
#        bash games/cs16/deploy.sh fastdl                   (mise run cs16:fastdl)
#        bash games/cs16/deploy.sh reset-stats <mode|all>   (mise run cs16:reset-stats <mode|all>)
# The AMXX admin password shared by all CS servers (players: setinfo _pw "<password>") is read from
# .secrets/cs16-admin-password next to mise.toml, and extra admins ("name password" per line) from
# .secrets/cs16-admins, if those files exist; never commit them.
set -euo pipefail
MODE=${1:?usage: mise run cs16:deploy <mode>}
[[ $MODE =~ ^[a-z0-9-]+$ && ${2:-all} =~ ^[a-z0-9]+$ ]] || { echo "invalid arguments" >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
PROXMOX=$HERE/../../proxmox

KEY=$(mktemp); trap 'rm -f "$KEY"' EXIT; chmod 600 "$KEY"
(cd "$PROXMOX" && pulumi stack output --stack prod --show-secrets wingsSshPrivateKey) >"$KEY"
HOST=$(cd "$PROXMOX" && pulumi stack output --stack prod wingsAddress)
SSH=(ssh -i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/root/.ssh/known_hosts_wings -o LogLevel=ERROR "ubuntu@$HOST")
REMOTE=/tmp/cs16-deploy-$$
case $MODE in
    stats) RUN="bash $REMOTE/stats/install.sh" ;;
    fastdl) RUN="bash $REMOTE/fastdl/install.sh" ;;
    reset-stats) RUN="bash $REMOTE/stats/reset.sh ${2:?usage: mise run cs16:reset-stats <mode|all>}" ;;
    *) RUN="ADMIN_PASSWORD_FILE=$REMOTE/cs16-admin-password ADMINS_FILE=$REMOTE/cs16-admins bash $REMOTE/build.sh $MODE" ;;
esac

SECRETS=$HERE/../../.secrets
PW_FILE=()
for f in cs16-admin-password cs16-admins; do [ -s "$SECRETS/$f" ] && PW_FILE+=(-C "$SECRETS" "$f"); done
tar -C "$HERE" -czf - . "${PW_FILE[@]}" | "${SSH[@]}" "mkdir -p -m 700 $REMOTE && tar -xzf - -C $REMOTE"
"${SSH[@]}" "sudo $RUN; rc=\$?; rm -rf $REMOTE; exit \$rc"
