#!/usr/bin/env bash
#
# Seed the Chef server (microwave-server) for the holodeck stack:
#   1. wait for the server and its bootstrap superuser key
#   2. skip when this server data has already been seeded
#   3. create (or reuse) the organization
#   4. generate the workstation's SSH key pair, once, on the shared volume
#   5. create the workstation user with the public half as its Chef key
#   6. remove node/client leftovers from earlier bootstrap attempts
#   7. install the public half as root's authorized key on every node
#   8. learn each node's SSH host key for the workstation
#   9. clone the sous-chefs cookbooks into the shared chef repo
#  10. write the knife config the workstation stages at boot
#
# The private key stays on the shared volume. The workstation imports it into
# its ssh-agent and either lets the agent sign the Chef requests or reads the
# key file directly, depending on CHEF_SSH_AGENT_SIGNING.
set -euo pipefail

SERVER="${CHEF_SERVER_URL:-http://server:8000}"
ORG="${CHEF_ORG:-holodeck}"
ORG_FULL_NAME="${CHEF_ORG_FULL_NAME:-Chef Holodeck}"

# User the workstation signs as. Fixture credentials, not production.
WS_USER="${CHEF_USER:-workstation}"
WS_PASSWORD="${CHEF_USER_PASSWORD:-workstation-password}"
WS_EMAIL="${CHEF_USER_EMAIL:-${WS_USER}@example.com}"

# Node names the stack can bootstrap. The seed removes leftovers from a failed
# bootstrap and learns every node's SSH host key. Keep in sync with the node
# services in docker-compose.yml.
NODE_NAMES="${NODE_NAMES:-${NODE_NAME:-node}}"

# Cookbooks from the sous-chefs GitHub org that the seed stages for the
# workstation (space separated). Empty disables the clone.
SOUS_CHEFS_URL="${SOUS_CHEFS_URL:-https://github.com/sous-chefs}"
SOUS_CHEFS_COOKBOOKS="${SOUS_CHEFS_COOKBOOKS-users}"

# Chef request signing mode. With ssh_agent_signing the config points at the
# *public* key and the agent signs; otherwise knife reads the private key.
# Normalized below, once the logger exists.
SSH_AGENT_SIGNING="${CHEF_SSH_AGENT_SIGNING:-true}"

# 1 forces a full seed even when the server data and the staged credentials
# already match.
SEED_FORCE="${SEED_FORCE:-0}"

SHARED=/shared
DATA=/server-data
NODE_SSH=/node-ssh
# The organization validator is not used by this stack: bootstrap is
# validatorless. Keep its key under a name that says so.
VALIDATOR_KEY="$SHARED/validator.pem-disabled"

# OpenSSH and the Cinc Workstation tools ask for license acceptance.
export CHEF_LICENSE=accept-no-persist

log() { printf 'seed: %s\n' "$*" >&2; }

SSH_AGENT_SIGNING="$(printf '%s' "$SSH_AGENT_SIGNING" | tr '[:upper:]' '[:lower:]')"
case "$SSH_AGENT_SIGNING" in
    true | false) ;;
    *)
        log "error: CHEF_SSH_AGENT_SIGNING must be true or false, got '$SSH_AGENT_SIGNING'"
        exit 1
        ;;
esac
log "Chef request signing: $(if [ "$SSH_AGENT_SIGNING" = "true" ]; then echo ssh-agent; else echo 'client key file'; fi)"

mkdir -p "$SHARED" "$NODE_SSH"

# ---- 1. Wait for the Chef server -------------------------------------------
log "waiting for $SERVER/_status and $DATA/pivotal.pem"
for _ in $(seq 1 150); do
    if curl -fsS "$SERVER/_status" >/dev/null 2>&1 && [ -s "$DATA/pivotal.pem" ]; then
        break
    fi
    sleep 2
done
if ! curl -fsS "$SERVER/_status" >/dev/null 2>&1; then
    log "error: server did not become ready"
    exit 1
fi
if [ ! -s "$DATA/pivotal.pem" ]; then
    log "error: $DATA/pivotal.pem is missing"
    exit 1
fi

cp "$DATA/pivotal.pem" "$SHARED/pivotal.pem"
chmod 0600 "$SHARED/pivotal.pem"

# The server only writes pivotal.pem when its data directory is new, so this
# fingerprint identifies the server data the seed has seen.
FINGERPRINT="$(sha256sum "$DATA/pivotal.pem" | awk '{print $1}')"

# ---- 2. Skip when this server data is already seeded -----------------------
# A plain `docker compose up` must not re-run the seed: it recreates objects
# and deletes node leftovers. The marker on the shared volume records the
# server data it was written for, so a fresh server data volume (first start,
# `down -v`, removed `server-data`) changes the fingerprint and seeds again.
# The knife lookups catch a data directory that was restored from elsewhere.
if [ "$SEED_FORCE" != "1" ] &&
    [ -s "$SHARED/.seed-state" ] &&
    grep -qx "fingerprint=$FINGERPRINT" "$SHARED/.seed-state" &&
    grep -qx "org=$ORG" "$SHARED/.seed-state" &&
    grep -qx "user=$WS_USER" "$SHARED/.seed-state" &&
    [ -s "$SHARED/workstation-knife.rb" ] &&
    [ -s "$SHARED/workstation.pem" ] &&
    [ -s "$SHARED/workstation.key" ] &&
    knife org show "$ORG" --config "$SHARED/knife-server.rb" >/dev/null 2>&1 &&
    knife user show "$WS_USER" --config "$SHARED/knife-server.rb" >/dev/null 2>&1; then
    log "already seeded for this server data; skipping (SEED_FORCE=1 re-runs)"
    exit 0
fi

# ---- 3. Organization -------------------------------------------------------
# Server-level config: no organization in the URL.
cat >"$SHARED/knife-server.rb" <<EOF
current_dir = File.dirname(__FILE__)
log_level :info
log_location STDERR
node_name "pivotal"
client_key "$SHARED/pivotal.pem"
chef_server_url "$SERVER"
ssl_verify_mode :verify_none
EOF

# Volumes created before the file was renamed still carry validator.pem.
# Move it instead of failing the stale-volume check below.
if [ -s "$SHARED/validator.pem" ] && [ ! -s "$VALIDATOR_KEY" ]; then
    mv "$SHARED/validator.pem" "$VALIDATOR_KEY"
fi

log "creating organization $ORG"
if knife org show "$ORG" --config "$SHARED/knife-server.rb" >/dev/null 2>&1; then
    log "organization $ORG already exists"
    if [ ! -s "$VALIDATOR_KEY" ]; then
        log "error: $ORG exists but $VALIDATOR_KEY is missing;"
        log "       remove the volumes (docker compose down -v) and start over"
        exit 1
    fi
else
    knife org create "$ORG" "$ORG_FULL_NAME" \
        --filename "$VALIDATOR_KEY" \
        --config "$SHARED/knife-server.rb"
fi
chmod 0600 "$VALIDATOR_KEY"

# Organization-level config for the remaining knife commands.
cat >"$SHARED/knife.rb" <<EOF
current_dir = File.dirname(__FILE__)
log_level :info
log_location STDERR
node_name "pivotal"
client_key "$SHARED/pivotal.pem"
chef_server_url "$SERVER/organizations/$ORG"
ssl_verify_mode :verify_none
EOF

# ---- 4. Workstation key pair ----------------------------------------------
# The key must survive restarts: the workstation imports it into its ssh-agent
# once, so regenerating it on every seed run would break the running agent.
# Everything is wiped together with `docker compose down -v`.
SSH_KEY="$SHARED/workstation.key"
SSH_PUB="$SHARED/workstation.key.pub"
SIGN_PUB="$SHARED/workstation.pem"
if [ ! -s "$SSH_KEY" ]; then
    log "generating the workstation SSH key pair"
    rm -f "$SSH_KEY" "$SSH_PUB" "$SIGN_PUB"
    # ssh-agent signing requires RSA; the same key is used for SSH login.
    ssh-keygen -q -t rsa -b 3072 -m PEM -N '' \
        -C "$WS_USER holodeck" \
        -f "$SSH_KEY"
fi
if [ ! -s "$SSH_PUB" ]; then
    # Recover the OpenSSH public key if only the private half survived.
    ssh-keygen -q -y -f "$SSH_KEY" >"$SSH_PUB"
fi
if [ ! -s "$SIGN_PUB" ]; then
    # Chef reads the public key in PKCS#1 PEM form, not OpenSSH one-line form.
    ssh-keygen -q -f "$SSH_PUB" -e -m pem >"$SIGN_PUB"
fi
chmod 0600 "$SSH_KEY"
chmod 0644 "$SSH_PUB" "$SIGN_PUB"

# ---- 5. Workstation user --------------------------------------------------
# Create once and keep it: the key pair lives on the shared volume, so the
# public key stays valid across `up` runs. knife refuses to delete the only
# admin of an organization, and recreating on every run would trip that guard.
# `docker compose down -v` removes the user and the key together.
if knife user show "$WS_USER" --config "$SHARED/knife-server.rb" >/dev/null 2>&1; then
    log "workstation user $WS_USER already exists; keeping it"
else
    log "creating workstation user $WS_USER"
    knife user create "$WS_USER" \
        --email "$WS_EMAIL" \
        --password "$WS_PASSWORD" \
        --user-key "$SIGN_PUB" \
        --config "$SHARED/knife-server.rb"
fi
# Both are idempotent: the server reports an existing membership or group
# entry without failing the command.
knife org user add "$ORG" "$WS_USER" --config "$SHARED/knife.rb"
knife group add user "$WS_USER" admins --config "$SHARED/knife.rb"

# ---- 6. Remove bootstrap leftovers ----------------------------------------
# A failed `knife bootstrap` leaves a client object behind, and an earlier
# successful one leaves a node; either breaks the next attempt. Absence is not
# an error.
for object in $NODE_NAMES; do
    knife node delete "$object" --yes --config "$SHARED/knife.rb" >/dev/null 2>&1 || true
    knife client delete "$object" --yes --config "$SHARED/knife.rb" >/dev/null 2>&1 || true
done

# ---- 7. SSH access to the nodes -------------------------------------------
# Every node mounts this volume at /etc/ssh/authorized_keys.d and reads
# /etc/ssh/authorized_keys.d/%u; the nodes log in as root.
install -m 0644 "$SSH_PUB" "$NODE_SSH/root"

# ---- 8. Learn the SSH host keys -------------------------------------------
# The nodes start alongside the seed, so retry until sshd answers. The
# workstation stages this file as /root/.ssh/known_hosts, which keeps `ssh
# <node> …` and knife's host key check from prompting.
KNOWN_HOSTS="$SHARED/known_hosts"
: >"$KNOWN_HOSTS"
unknown_nodes=""
for name in $NODE_NAMES; do
    # A node outside the active Compose profile has no DNS record. Give it a
    # moment in case it is still starting, then skip it.
    running=0
    for _ in $(seq 1 5); do
        if getent hosts "$name" >/dev/null 2>&1; then
            running=1
            break
        fi
        sleep 1
    done
    if [ "$running" -ne 1 ]; then
        log "node $name is not running; skipping its host key"
        continue
    fi

    scanned=""
    for _ in $(seq 1 45); do
        if scanned="$(ssh-keyscan -T 3 -t ed25519,ecdsa,rsa "$name" 2>/dev/null)" &&
            [ -n "$scanned" ]; then
            break
        fi
        scanned=""
        sleep 2
    done
    if [ -n "$scanned" ]; then
        printf '%s\n' "$scanned" >>"$KNOWN_HOSTS"
    else
        unknown_nodes="$unknown_nodes $name"
    fi
done
if [ -n "$unknown_nodes" ]; then
    log "warning: could not learn the SSH host key for:$unknown_nodes; ssh will prompt"
fi
chmod 0644 "$KNOWN_HOSTS"

# ---- 9. Cookbooks from sous-chefs -----------------------------------------
# Prime the workstation's chef repo with a few upstream cookbooks. A failed
# clone is not fatal: the credentials matter, the cookbooks are a convenience.
COOKBOOK_DIR="$SHARED/cookbooks"
install -d -m 0755 "$COOKBOOK_DIR"
for name in $SOUS_CHEFS_COOKBOOKS; do
    # Always clone fresh so a re-run picks up upstream changes instead of
    # accumulating local drift.
    rm -rf "${COOKBOOK_DIR:?}/$name"
    if git clone --depth 1 --quiet "$SOUS_CHEFS_URL/$name.git" "$COOKBOOK_DIR/$name"; then
        log "cookbook $name: cloned from $SOUS_CHEFS_URL/$name.git"
    else
        log "warning: could not clone cookbook $name from $SOUS_CHEFS_URL"
    fi
done

# ---- 10. Workstation knife config -----------------------------------------
# The workstation copies this file, rewrites client_key to its staged copy and
# appends chef_repo_path. Which key it points at depends on the signing mode:
#
#   ssh_agent_signing true - the *public* key; ssh-agent does the signing.
#   ssh_agent_signing off  - the private key; knife signs locally.
#
# authentication_protocol_version 1.3 is implied by ssh_agent_signing but
# pinned here so the protocol is explicit.
if [ "$SSH_AGENT_SIGNING" = "true" ]; then
    CLIENT_KEY="$SIGN_PUB"
else
    CLIENT_KEY="$SSH_KEY"
fi

{
    cat <<EOF
log_level :info
log_location STDERR
node_name "$WS_USER"
client_key "$CLIENT_KEY"
EOF
    if [ "$SSH_AGENT_SIGNING" = "true" ]; then
        cat <<'EOF'
ssh_agent_signing true
authentication_protocol_version "1.3"
EOF
    fi
    cat <<EOF
chef_server_url "$SERVER/organizations/$ORG"
ssl_verify_mode :verify_none
EOF
} >"$SHARED/workstation-knife.rb"

cat >"$SHARED/seed-summary.txt" <<EOF
server: $SERVER
organization: $ORG
workstation_user: $WS_USER
workstation_password: $WS_PASSWORD
signing_mode: $(if [ "$SSH_AGENT_SIGNING" = "true" ]; then echo "ssh-agent"; else echo "client key file"; fi)
signing_key: $CLIENT_KEY
ssh_private_key: $SSH_KEY
nodes: $NODE_NAMES
cookbooks: ${SOUS_CHEFS_COOKBOOKS:-none} (from $SOUS_CHEFS_URL)
org_validator_key: $VALIDATOR_KEY (unused; bootstrap is validatorless)
node_known_hosts: $KNOWN_HOSTS
node_login: root (key only)
EOF

# Record the server data this seed belongs to, so the next `up` can skip.
cat >"$SHARED/.seed-state" <<EOF
fingerprint=$FINGERPRINT
org=$ORG
user=$WS_USER
EOF

log "done"
cat "$SHARED/seed-summary.txt" >&2
