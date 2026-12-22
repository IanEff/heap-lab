#!/usr/bin/env bash
# heap-lab: client.sh up|configure|reset|site|destroy
# heap-client, a Recurser's laptop for rehearsing all-aboard against Heap
# (lima/client.yaml). Not part of the lab: it never talks to the lab's VMs,
# and up.sh, snap.sh, down.sh and destroy.sh never touch it.
#   up         create it (first time: Xfce and Firefox, a few minutes), keep a
#              copy of its disk as it was then, start it, configure it
#   configure  give the installer Heap's CA if its own default is empty
#              (HEAP_CA_DATA in /etc/profile.d/heap-lab.sh), then check the
#              client reaches HEAP_API with it
#   reset      back to the copy taken by up, then configure: no kubectl, no
#              kubelogin, no ~/.kube, no tokens. For running the installer again.
#   site       serve ALL_ABOARD_REPO's public/ on LAB_CLIENT_SITE_PORT until
#              Ctrl-C, standing in for disco
#   destroy    delete the VM and its copy
set -euo pipefail
_TAG=client
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
VM=heap-client
# In .cache/, not .state/: task destroy and rebuild remove .state/ and leave
# this VM.
FRESH="${CACHE_DIR}/client-fresh"
LOG="${CACHE_DIR}/${VM}.start.log"
INSTALLER="${ALL_ABOARD_REPO}/public/install.sh"
SITE="http://host.lima.internal:${LAB_CLIENT_SITE_PORT}"

vm_dir() { limactl list --format '{{.Dir}}' "$VM"; }
in_client() { limactl shell --workdir / "$VM" "$@"; }

start() {
    [ "$(vm_status "$VM")" = Running ] && return 0
    step "Starting ${VM}"
    mkdir -p "${CACHE_DIR}"
    limactl start -y --timeout 30m "$VM" >"$LOG" 2>&1 \
        || { tail -20 "$LOG" >&2; error "${VM} failed to start. Log: ${LOG#"${LAB_ROOT}/"}"; }
}

stop() {
    [ "$(vm_status "$VM")" = Running ] || return 0
    step "Stopping ${VM}"
    limactl stop "$VM" >/dev/null 2>&1
}

# The files that make up the VM on vz, as in snap.sh.
save_fresh() {
    local d f; d=$(vm_dir)
    rm -rf "${FRESH}.tmp"; mkdir -p "${FRESH}.tmp"
    for f in disk diffdisk vz-efi; do [ -f "${d}/${f}" ] && cp -c "${d}/${f}" "${FRESH}.tmp/${f}"; done
    [ -f "${FRESH}.tmp/disk" ] || [ -f "${FRESH}.tmp/diffdisk" ] || error "No root disk in ${d}."
    rm -rf "${FRESH}"; mv "${FRESH}.tmp" "${FRESH}"
}

restore_fresh() {
    local d f; d=$(vm_dir)
    [ -d "${FRESH}" ] || error "No copy of ${VM}'s fresh disk. task client-destroy, then task client."
    for f in disk diffdisk vz-efi; do
        [ -f "${FRESH}/${f}" ] && { rm -f "${d}/${f}"; cp -c "${FRESH}/${f}" "${d}/${f}"; }
    done
    # The restored disk brings its own host key, and Lima 2.3 waits out its
    # whole start timeout on a mismatch with the one it pinned. As in snap.sh.
    rm -f "${d}/ssh.known_hosts"
}

# Heap's CA from k3s's /cacerts, base64 on one line, if its fingerprint is
# HEAP_CA_SHA256. /cacerts needs no login: it's how agents bootstrap a join.
heap_ca() {
    local pem got
    pem=$(curl -sk --max-time 8 "${HEAP_API}/cacerts") \
        || error "${HEAP_API} didn't answer from the Mac. Heap's API answers only on RC's network; a VPN holding the default route (ProtonVPN) takes you off it."
    got=$(printf '%s\n' "$pem" | openssl x509 -noout -fingerprint -sha256 | sed 's/.*=//')
    [ "$got" = "${HEAP_CA_SHA256}" ] \
        || error "Heap's CA is ${got}, not HEAP_CA_SHA256 (config/heap-lab.env). If crosby was rebuilt, check the new one on crosby and update it."
    printf '%s\n' "$pem" | base64 | tr -d '\n'
}

configure() {
    [ -f "$INSTALLER" ] || error "ALL_ABOARD_REPO=${ALL_ABOARD_REPO} has no public/install.sh. Set it in .env."
    if grep -q '^HEAP_CA_DATA_DEFAULT=""' "$INSTALLER"; then
        step "install.sh has no CA yet: Heap's, as HEAP_CA_DATA in /etc/profile.d/heap-lab.sh"
        in_client sudo tee /etc/profile.d/heap-lab.sh >/dev/null <<EOF
# heap-lab: written by scripts/client.sh while all-aboard's install.sh has no
# CA of its own (HEAP_CA_DATA_DEFAULT=""). Heap's server CA, ${HEAP_CA_SHA256}.
# Deleted again once install.sh carries it.
export HEAP_CA_DATA=$(heap_ca)
EOF
    else
        step "install.sh carries a CA; ${VM} gets no Heap settings"
        in_client sudo rm -f /etc/profile.d/heap-lab.sh
    fi

    step "${VM}: ${HEAP_API}/version, checking the certificate"
    # The CA install.sh will use: its own default, or the one above. Expanded
    # in the VM, hence the single quotes.
    # shellcheck disable=SC2016
    in_client bash -lc '
        ca=${HEAP_CA_DATA:-$(sed -n "s/^HEAP_CA_DATA_DEFAULT=\"\(.*\)\"$/\1/p" /dev/stdin)}
        printf "%s" "$ca" | base64 -d > /tmp/heap-ca.crt
        curl -fsS --max-time 8 --cacert /tmp/heap-ca.crt -o /dev/null "'"${HEAP_API}"'/version"; rc=$?
        rm -f /tmp/heap-ca.crt; exit $rc' <"$INSTALLER" \
        || error "${VM} can't reach ${HEAP_API}, or the certificate didn't check out. Is the Mac on RC's network, with no VPN?"
    info "${VM} reaches ${HEAP_API}, and the certificate checks out."
}

next_steps() {
    info "Next, against the live site:"
    info "  Browser login: in the ${VM} window, Firefox on ${ALL_ABOARD_URL}/, and its command in a terminal there"
    info "  Device flow:   task client-ssh, then  curl -fsSL ${ALL_ABOARD_URL}/install.sh | sh"
    info "To test a working tree instead: task client-site, and ${SITE}/ in place of ${ALL_ABOARD_URL}/."
    info "task client-reset puts it back to before the installer ran."
}

case "${1:-up}" in
    up)
        if ! vm_exists "$VM"; then
            IMAGE="https://cloud-images.ubuntu.com/releases/${UBUNTU_RELEASE}/release/ubuntu-${UBUNTU_RELEASE}-server-cloudimg-${GUEST_ARCH}.img"
            step "Creating ${VM}: Xfce and Firefox, a few minutes the first time"
            limactl create -y --name="$VM" \
                --set ".cpus = ${LAB_CLIENT_CPUS}" \
                --set ".memory = \"${LAB_CLIENT_MEMORY}\"" \
                --set ".disk = \"${LAB_CLIENT_DISK}\"" \
                --set ".images = [{\"location\": \"${IMAGE}\", \"arch\": \"${LIMA_ARCH}\"}]" \
                "${LAB_ROOT}/lima/client.yaml" >/dev/null
            start
            in_client test -f /var/lib/heap-lab/client-desktop || error "${VM}'s desktop didn't install. In the VM: sudo tail -40 /var/log/cloud-init-output.log; then task client-destroy and task client."
            stop
            step "Keeping a copy of ${VM}'s disk, for task client-reset"
            save_fresh
        fi
        start
        configure
        next_steps
        ;;
    configure)
        configure ;;
    reset)
        vm_exists "$VM" || error "No ${VM}. Run: task client"
        stop
        step "Putting ${VM}'s disk back"
        restore_fresh
        start
        configure
        next_steps
        ;;
    site)
        [ -f "$INSTALLER" ] || error "ALL_ABOARD_REPO=${ALL_ABOARD_REPO} has no public/install.sh. Set it in .env."
        info "Serving ${ALL_ABOARD_REPO}/public ($(git -C "${ALL_ABOARD_REPO}" describe --always --dirty 2>/dev/null)) until Ctrl-C"
        info "  from ${VM}: ${SITE}/"
        exec python3 -m http.server --bind 127.0.0.1 --directory "${ALL_ABOARD_REPO}/public" "${LAB_CLIENT_SITE_PORT}"
        ;;
    destroy)
        vm_exists "$VM" && { step "Deleting ${VM}"; limactl delete --force "$VM" >/dev/null; }
        rm -rf "${FRESH}" "${FRESH}.tmp"
        info "${VM} deleted."
        ;;
    *) error "usage: client.sh up|configure|reset|site|destroy" ;;
esac
