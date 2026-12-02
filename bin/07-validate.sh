#!/usr/bin/env bash
# Tahap 7 — validasi cluster: hardening di node, jaringan pod, CSI, scan OpenSCAP node.
#   07-validate.sh            → semua
#   07-validate.sh nodes|net|pvc|scan|audit   → satu bagian saja
# Env: ALL_NODES=1 (scan semua node), KEEP_SMOKE=1 (jangan hapus namespace uji)
source "$(dirname "$0")/lib.sh"
load_config
require_vars CLUSTER_NAME NODE_SSH_USER NODE_SSH_PRIVKEY SMOKE_IMAGE
need_cmd kubectl; need_cmd ssh; need_cmd python3
unset KUBECONFIG
part="${1:-all}"
[ -s "$KUBECONFIG_WL" ] || die "Kubeconfig ${KUBECONFIG_WL#"$ROOT"/} belum ada."
mapfile -t SO < <(ssh_opts "$NODE_SSH_PRIVKEY"); SO+=(-o ServerAliveInterval=30)
DS=/usr/share/xml/scap/ssg/content/ssg-rhel8-ds.xml
TAILOR="$ROOT/ansible/generated/nkp-cis-l2-tailoring.xml"
PROFILE=xccdf_com.helios_profile_cis_l2_nkp
OUT="$WORK/validate"; mkdir -p "$OUT"
FAILS=0
bad() { printf '%sGAGAL%s %s\n' "$C_R" "$C_0" "$*"; FAILS=$((FAILS+1)); }

# "nama ip peran" — label control-plane bernilai kosong, jadi perannya dicari lewat selector
CP_NAMES=" $(kw get nodes -l node-role.kubernetes.io/control-plane -o jsonpath='{.items[*].metadata.name}') "
mapfile -t NODES < <(kw get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.addresses[?(@.type=="InternalIP")].address}{"\n"}{end}' \
  | while read -r nm ipa; do [[ "$CP_NAMES" == *" $nm "* ]] && echo "$nm $ipa cp" || echo "$nm $ipa"; done)
[ ${#NODES[@]} -gt 0 ] || die "Tidak ada node."

# ── 1. Hardening masih berlaku di node hidup ───────────────────────────
check_nodes() {
  step "7.1 — hardening di setiap node"
  local n name ip idp
  idp=$(node_identity_problems)
  if [ -n "$idp" ]; then echo "$idp"; bad "machine-id node ganda/salah"; else ok "machine-id semua node unik = UUID VM"; fi
  for n in "${NODES[@]}"; do
    read -r name ip _ <<<"$n"
    log "$name ($ip)"
    if ! ssh "${SO[@]}" "${NODE_SSH_USER}@${ip}" "sudo bash -s" "$NODE_SSH_USER" "$FIREWALL_DEFAULT_ZONE" "$DISABLE_IPV6" "$FIREWALL_LOG_DENIED" <<'REMOTE'; then bad "$name: ada cek yang gagal"; fi
rc=0
pass() { echo "    OK    $*"; }
fail() { echo "    GAGAL $*"; rc=1; }
has_opt() { case ",$1," in *",$2,"*) return 0;; esac; return 1; }
[ "$(sysctl -n net.ipv4.ip_forward)" = 1 ] && pass "ip_forward=1" || fail "ip_forward bukan 1"
[ "$(sysctl -n net.bridge.bridge-nf-call-iptables 2>/dev/null)" = 1 ] && pass "bridge-nf-call-iptables=1" || fail "bridge-nf-call-iptables bukan 1"
[ "$(getenforce)" = Enforcing ] && pass "SELinux Enforcing" || fail "SELinux $(getenforce)"
ps -eZ | grep -w containerd | grep -q container_runtime_t && pass "containerd confined (container_runtime_t)" || fail "containerd tidak confined"
grep -qE '^\s*admin_space_left_action\s*=\s*syslog' /etc/audit/auditd.conf && pass "auditd admin_space_left_action=syslog" || fail "auditd masih halt"
systemctl is-active -q auditd && pass "auditd aktif" || fail "auditd mati"
systemctl is-active -q firewalld && pass "firewalld aktif" || fail "firewalld mati"
[ -z "$(swapon --noheadings)" ] && pass "tanpa swap" || fail "swap aktif"
au=$(sshd -T 2>/dev/null | awk '/^allowusers/ {$1=""; print}' | xargs)
[ "$au" = "$1" ] && pass "AllowUsers $au" || fail "AllowUsers '$au' (harus '$1')"
for u in harden rheluser; do id "$u" >/dev/null 2>&1 && fail "user $u masih ada" || pass "user $u tidak ada"; done
[ ! -e /.autorelabel ] && pass "tanpa /.autorelabel" || fail "/.autorelabel masih ada"
for p in /tmp /var/tmp; do has_opt "$(findmnt -no OPTIONS --mountpoint $p)" noexec && pass "$p noexec" || fail "$p tanpa noexec"; done
for p in /var/lib/containerd /var/lib/kubelet; do o=$(findmnt -no OPTIONS --mountpoint $p); { has_opt "$o" noexec || has_opt "$o" nosuid; } && fail "$p noexec/nosuid" || pass "$p exec+suid"; done
ls /boot/efi/EFI/redhat/user.cfg >/dev/null 2>&1 && pass "password GRUB terpasang" || fail "user.cfg GRUB tidak ada"
cloud-init status 2>/dev/null | grep -q done && pass "cloud-init done" || fail "cloud-init: $(cloud-init status 2>/dev/null)"
# ── v2: parameter requirement customer ──
v() { grep -hE "^\s*$1\b" "$2" 2>/dev/null | tail -1 | sed -E 's/.*[= \t]+//' | tr -d '[:space:]'; }
[ "$(v PASS_MAX_DAYS /etc/login.defs)" = 90 ] && pass "PASS_MAX_DAYS 90" || fail "PASS_MAX_DAYS $(v PASS_MAX_DAYS /etc/login.defs)"
[ "$(v PASS_MIN_DAYS /etc/login.defs)" = 1 ] && pass "PASS_MIN_DAYS 1" || fail "PASS_MIN_DAYS $(v PASS_MIN_DAYS /etc/login.defs)"
[ "$(v minlen /etc/security/pwquality.conf)" = 8 ] && pass "minlen 8" || fail "minlen $(v minlen /etc/security/pwquality.conf)"
for k in dcredit ucredit lcredit ocredit; do [ "$(v $k /etc/security/pwquality.conf)" = -1 ] || fail "$k bukan -1"; done
pu=$(tr -d '-' </sys/class/dmi/id/product_uuid | tr 'A-F' 'a-f'); mid=$(cat /etc/machine-id)
[ "$mid" = "$pu" ] && pass "machine-id = UUID VM" || fail "machine-id $mid != UUID VM $pu (CSI akan salah VM)"
systemctl is-enabled -q nkp-machine-id-guard.service && pass "nkp-machine-id-guard enabled" || fail "nkp-machine-id-guard tidak enabled"
sa=$(awk -F: '$3 != 0 && $3 < 1000 && $7 !~ /nologin$|false$/ {printf "%s(%s) ", $1, $7}' /etc/passwd)
[ -z "$sa" ] && pass "akun sistem tanpa shell login (2g)" || fail "akun sistem dengan shell login: $sa"
grep -q 'remember=10' /etc/pam.d/system-auth && pass "remember=10 di system-auth" || fail "remember=10 tidak ada di system-auth"
[ "$(v deny /etc/security/faillock.conf)" = 5 ] && [ "$(v fail_interval /etc/security/faillock.conf)" = 1800 ] && pass "faillock deny 5, fail_interval 1800" || fail "faillock deny/fail_interval"
[ "$(firewall-cmd --get-default-zone)" = "$2" ] && pass "default zone $2" || fail "default zone $(firewall-cmd --get-default-zone)"
[ "$(firewall-cmd --get-log-denied)" = "$4" ] && pass "log-denied $4" || fail "log-denied $(firewall-cmd --get-log-denied)"
if [ "$3" = true ]; then [ "$(sysctl -n net.ipv6.conf.all.disable_ipv6)" = 1 ] && pass "IPv6 disabled" || fail "IPv6 masih aktif"; fi
grep -qE '^server ' /etc/chrony.conf && ! grep -qE '^pool ' /etc/chrony.conf && pass "chrony: $(grep -E '^server ' /etc/chrony.conf | awk '{print $2}' | xargs)" || fail "chrony masih memakai pool"
chronyc -n sources 2>/dev/null | grep -qE '^\^[*+]' && pass "NTP tersinkron" || fail "NTP belum tersinkron (cek konektivitas ke server NTP)"
[ "$(sshd -T | awk '/^clientaliveinterval/{print $2}')" = 300 ] && pass "ClientAliveInterval 300" || fail "ClientAliveInterval $(sshd -T | awk '/^clientaliveinterval/{print $2}')"
id -nG "$1" | grep -qw wheel && pass "$1 di grup wheel" || fail "$1 tidak di grup wheel"
chage -l "$1" | grep -q 'Password expires.*never' && pass "$1 tanpa password aging (E-09)" || fail "$1 masih kena password aging"
grep -qw "$(hostname)" /etc/hosts && pass "hostname di /etc/hosts" || fail "hostname tidak ada di /etc/hosts"
[ "$(stat -c %a /var/log/secure 2>/dev/null)" = 600 ] && pass "/var/log/secure 600" || fail "/var/log/secure $(stat -c %a /var/log/secure 2>/dev/null)"
systemctl is-active -q nkp-node-postboot && pass "nkp-node-postboot selesai" || fail "nkp-node-postboot tidak aktif"
exit $rc
REMOTE
  done
}

# ── 2. Jaringan pod lintas node + DNS ──────────────────────────────────
check_net() {
  step "7.2 — jaringan pod lintas node (image ${SMOKE_IMAGE})"
  kw apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata: {name: nkp-smoke}
---
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: netcheck, namespace: nkp-smoke}
spec:
  selector: {matchLabels: {app: netcheck}}
  template:
    metadata: {labels: {app: netcheck}}
    spec:
      tolerations: [{operator: Exists}]
      terminationGracePeriodSeconds: 1
      containers:
      - name: c
        image: ${SMOKE_IMAGE}
        command: ["sh", "-c", "sleep 36000"]
EOF
  if ! kw -n nkp-smoke rollout status ds/netcheck --timeout=10m; then
    kw -n nkp-smoke get pods -o wide
    kw -n nkp-smoke get events --sort-by=.lastTimestamp | tail -8
    bad "DaemonSet uji tidak Ready — biasanya image ${SMOKE_IMAGE} tidak bisa di-pull lewat mirror. Ganti SMOKE_IMAGE."
    return
  fi
  mapfile -t PODS < <(kw -n nkp-smoke get pods -l app=netcheck -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.podIP}{" "}{.spec.nodeName}{"\n"}{end}')
  local a b pa na pb ib nb
  for a in "${PODS[@]}"; do
    read -r pa _ na <<<"$a"
    for b in "${PODS[@]}"; do
      read -r pb ib nb <<<"$b"
      [ "$pa" = "$pb" ] && continue
      if kw -n nkp-smoke exec "$pa" -- ping -c2 -W2 "$ib" >/dev/null 2>&1; then ok "ping $na → $nb ($ib)"
      else bad "ping $na → $nb ($ib)"; fi
    done
  done
  read -r pa _ na <<<"${PODS[0]}"
  if kw -n nkp-smoke exec "$pa" -- nslookup kubernetes.default.svc.cluster.local >/dev/null 2>&1; then ok "DNS kubernetes.default dari $na"
  else bad "DNS kubernetes.default gagal dari $na"; fi
}

# ── 3. CSI: PVC bisa dibuat dan di-attach ──────────────────────────────
check_pvc() {
  step "7.3 — CSI: PVC + attach"
  kw get ns nkp-smoke >/dev/null 2>&1 || kw create ns nkp-smoke >/dev/null
  local sc; sc=$(kw get sc -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{end}')
  [ -n "$sc" ] && ok "StorageClass default: $sc" || { bad "tidak ada StorageClass default"; return; }
  kw apply -f - >/dev/null <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: pvc-test, namespace: nkp-smoke}
spec:
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 1Gi}}
---
apiVersion: v1
kind: Pod
metadata: {name: pvc-test, namespace: nkp-smoke}
spec:
  terminationGracePeriodSeconds: 1
  containers:
  - name: c
    image: ${SMOKE_IMAGE}
    command: ["sh", "-c", "echo ok > /data/ok && sleep 36000"]
    volumeMounts: [{name: v, mountPath: /data}]
  volumes: [{name: v, persistentVolumeClaim: {claimName: pvc-test}}]
EOF
  if kw -n nkp-smoke wait --for=condition=Ready pod/pvc-test --timeout=10m >/dev/null 2>&1 \
     && [ "$(kw -n nkp-smoke exec pvc-test -- cat /data/ok 2>/dev/null)" = ok ]; then
    ok "PVC Bound, volume ter-attach, bisa ditulis (node $(kw -n nkp-smoke get pod pvc-test -o jsonpath='{.spec.nodeName}'))"
  else
    kw -n nkp-smoke get pvc,pod -o wide || true
    kw -n nkp-smoke get events --sort-by=.lastTimestamp | tail -8 || true
    bad "PVC/attach gagal — lihat Troubleshooting: CSI attach"
  fi
}

# ── 4. Scan OpenSCAP di node hidup ─────────────────────────────────────
fails_of() {
  python3 - "$1" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8", errors="replace").read()
for rid, res in re.findall(r'<(?:\w+:)?rule-result[^>]*idref="([^"]+)"[^>]*>.*?<(?:\w+:)?result>(\w+)<', s, re.S):
    if res in ("fail", "error"):
        print(rid.replace("xccdf_org.ssgproject.content_rule_", ""))
PY
}

check_scan() {
  step "7.4 — scan OpenSCAP di node"
  [ -f "$TAILOR" ] || { bad "tailoring ${TAILOR#"$ROOT"/} tidak ada (hasil make tailoring)"; return; }
  local targets=() n name ip cp
  if [ "${ALL_NODES:-0}" = 1 ]; then targets=("${NODES[@]}")
  else
    for n in "${NODES[@]}"; do read -r _ _ cp <<<"$n"; [ -n "$cp" ] && { targets+=("$n"); break; }; done
    for n in "${NODES[@]}"; do read -r _ _ cp <<<"$n"; [ -z "$cp" ] && { targets+=("$n"); break; }; done
  fi
  local image_arf="$ROOT/ansible/reports/${BUILD_VM_NAME}/arf.xml"
  for n in "${targets[@]}"; do
    read -r name ip _ <<<"$n"
    log "scan $name ($ip) — 5–10 menit"
    mkdir -p "$OUT/$name"
    scp -q "${SO[@]}" "$TAILOR" "${NODE_SSH_USER}@${ip}:/tmp/nkp-tailoring.xml" || { bad "$name: scp gagal"; continue; }
    set +e
    ssh "${SO[@]}" "${NODE_SSH_USER}@${ip}" "sudo oscap xccdf eval --profile $PROFILE --tailoring-file /tmp/nkp-tailoring.xml \
        --results-arf /tmp/nkp-arf.xml --report /tmp/nkp-report.html $DS >/dev/null 2>&1; rc=\$?; \
        sudo chmod 644 /tmp/nkp-arf.xml /tmp/nkp-report.html; exit \$rc"
    rc=$?
    set -e
    [ "$rc" = 0 ] || [ "$rc" = 2 ] || { bad "$name: oscap rc=$rc"; continue; }
    scp -q "${SO[@]}" "${NODE_SSH_USER}@${ip}:/tmp/nkp-arf.xml" "${NODE_SSH_USER}@${ip}:/tmp/nkp-report.html" "$OUT/$name/"
    ssh "${SO[@]}" "${NODE_SSH_USER}@${ip}" "sudo rm -f /tmp/nkp-arf.xml /tmp/nkp-report.html /tmp/nkp-tailoring.xml" || true
    fails_of "$OUT/$name/nkp-arf.xml" | LC_ALL=C sort -u > "$OUT/$name/fails.txt"
    ok "$name: $(wc -l < "$OUT/$name/fails.txt") rule fail → ${OUT#"$ROOT"/}/$name/nkp-report.html"
    if [ -f "$image_arf" ]; then
      fails_of "$image_arf" | LC_ALL=C sort -u > "$OUT/image-fails.txt"
      # rule yang fail di node tapi tidak fail di image (tanpa comm: tidak peka locale/urutan)
      local new; new=$(grep -Fvx -f "$OUT/image-fails.txt" "$OUT/$name/fails.txt" || true)
      if [ -n "$new" ]; then
        warn "$name: fail BARU dibanding scan image (diubah jalur deploy — wajib dijelaskan):"
        echo "$new" | sed 's/^/    /'
        echo "    (sudo_require_authentication diharapkan: NOPASSWD dari cloud-init CAPI untuk ${NODE_SSH_USER})"
      else ok "$name: tidak ada fail baru dibanding scan image"; fi
    fi
  done
}

# ── 5. Audit tool customer (laporan terpisah dari OpenSCAP) ────────────
check_audit() {
  step "7.5 — audit tool customer (rhel_hardening_audit.sh)"
  local script="$ROOT/audit/rhel_hardening_audit.sh" n name ip out
  [ -f "$script" ] || { bad "audit/rhel_hardening_audit.sh tidak ada"; return; }
  for n in "${NODES[@]}"; do
    read -r name ip _ <<<"$n"
    log "audit $name ($ip)"
    mkdir -p "$OUT/$name"
    scp -q "${SO[@]}" "$script" "${NODE_SSH_USER}@${ip}:/tmp/rhel_hardening_audit.sh" || { bad "$name: scp gagal"; continue; }
    set +e
    out=$(ssh "${SO[@]}" "${NODE_SSH_USER}@${ip}" 'start=$(date +%s); sudo bash /tmp/rhel_hardening_audit.sh 2>/dev/null; rc=$?;
      f=$(sudo find /tmp -maxdepth 1 -name "rhel_hardening_audit_*.html" -newermt "@$start" -printf "%T@ %p\n" | sort -n | tail -1 | cut -d" " -f2);
      [ -n "$f" ] && sudo cp "$f" /tmp/customer-audit.html && sudo chmod 644 /tmp/customer-audit.html && sudo rm -f "$f";
      rm -f /tmp/rhel_hardening_audit.sh; exit $rc')
    rc=$?
    set -e
    printf '%s\n' "$out" > "$OUT/$name/customer-audit.txt"
    [ "$rc" = 0 ] || [ "$rc" = 1 ] || { bad "$name: audit tool rc=$rc"; continue; }
    scp -q "${SO[@]}" "${NODE_SSH_USER}@${ip}:/tmp/customer-audit.html" "$OUT/$name/customer-audit.html" \
      && ssh "${SO[@]}" "${NODE_SSH_USER}@${ip}" "sudo rm -f /tmp/customer-audit.html" || bad "$name: laporan HTML tidak terambil"
    ok "$name: $(grep -E 'PASSED|FAILED|WARNINGS|ERRORS|SCORE' <<<"$out" | xargs) → ${OUT#"$ROOT"/}/$name/customer-audit.html"
    # 4.e — pecah jumlah SUID/SGID: host vs isi container (bukti untuk E-12)
    ssh "${SO[@]}" "${NODE_SSH_USER}@${ip}" 'sudo bash -s' > "$OUT/$name/suid-sgid.txt" 2>/dev/null <<'SUID' || true
find / -path /proc -prune -o -path /sys -prune -o -perm /6000 -type f -print 2>/dev/null | LC_ALL=C sort -u > /tmp/.suid.all
grep -vE '^/(var/lib/(containerd|kubelet)|run/containerd)/' /tmp/.suid.all > /tmp/.suid.host
echo "# SUID/SGID $(hostname) $(date -Is) — metode sama dengan audit tool customer (4.e)"
echo "total=$(wc -l </tmp/.suid.all) host=$(wc -l </tmp/.suid.host) containerd=$(grep -c '^/var/lib/containerd/' /tmp/.suid.all) run_containerd=$(grep -c '^/run/containerd/' /tmp/.suid.all) kubelet=$(grep -c '^/var/lib/kubelet/' /tmp/.suid.all)"
auditctl -l 2>/dev/null | grep -oE 'path=[^ ]+' | cut -d= -f2 | LC_ALL=C sort -u > /tmp/.suid.aud
echo "host_tanpa_audit_rule=$(LC_ALL=C comm -23 /tmp/.suid.host /tmp/.suid.aud | wc -l)"
echo; echo "## SUID/SGID host"; xargs -r ls -l < /tmp/.suid.host
echo; echo "## Host TANPA audit rule (harus kosong)"; LC_ALL=C comm -23 /tmp/.suid.host /tmp/.suid.aud
rm -f /tmp/.suid.all /tmp/.suid.host /tmp/.suid.aud
SUID
    sl=$(grep -E '^(total|host_tanpa_audit_rule)=' "$OUT/$name/suid-sgid.txt" | xargs || true)
    [ -n "$sl" ] && log "  SUID/SGID: $sl → ${OUT#"$ROOT"/}/$name/suid-sgid.txt"
    if grep -q '^host_tanpa_audit_rule=[1-9]' "$OUT/$name/suid-sgid.txt" 2>/dev/null; then
      bad "$name: ada binary SUID/SGID host tanpa audit rule (lihat suid-sgid.txt)"
    fi
    # 6.b–6.d (Rev09): audit tool membaca rule yang TER-LOAD, bukan nama file
    local miss
    miss=$(ssh "${SO[@]}" "${NODE_SSH_USER}@${ip}" 'r=$(sudo auditctl -l 2>/dev/null); for k in shadow_audit passwd_audit privileged-actions modules; do grep -q -- "$k" <<<"$r" || printf "%s " "$k"; done' 2>/dev/null || echo "ssh-gagal")
    if [ -n "$miss" ]; then bad "$name: key audit belum ter-load: $miss(cek augenrules --check / journalctl -u auditd)"
    else ok "$name: key audit 6.b–6.d ter-load (shadow_audit, passwd_audit, privileged-actions, modules)"; fi
    grep -oE "<tr class='(fail|warn|error)'>.*</tr>" "$OUT/$name/customer-audit.html" 2>/dev/null \
      | sed -E "s#<tr class='([a-z]+)'><td>[^<]*</td><td>([^<]*)</td><td>([^<]*)</td></tr>#    \1: \2 — \3#" || true
  done
}

case "$part" in
  audit) check_audit ;;
  nodes) check_nodes ;;
  net)   check_net ;;
  pvc)   check_pvc ;;
  scan)  check_scan ;;
  all)   check_nodes; check_net; check_pvc; check_scan; check_audit ;;
  *) die "bagian tidak dikenal: $part" ;;
esac

if [ "${KEEP_SMOKE:-0}" != 1 ] && kw get ns nkp-smoke >/dev/null 2>&1; then
  kw delete ns nkp-smoke --wait=false >/dev/null && log "namespace nkp-smoke dihapus"
fi
echo
[ "$FAILS" -eq 0 ] && ok "validasi: semua cek lulus" || die "validasi: $FAILS cek gagal"
