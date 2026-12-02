#!/usr/bin/env bash
# Tahap 8 — pasang Kommander di cluster self-managed.
#   KOMMANDER_EXTRA_FLAGS=(--airgapped)            di config/lab.env bila air-gapped
#   KOMMANDER_CONFIG=work/kommander.yaml           opsional; buat dengan: make kommander-config
source "$(dirname "$0")/lib.sh"
load_config
require_vars CLUSTER_NAME
need_cmd nkp; need_cmd kubectl
unset KUBECONFIG
[ -s "$KUBECONFIG_WL" ] || die "Kubeconfig ${KUBECONFIG_WL#"$ROOT"/} belum ada."

if [ "${1:-}" = "config" ]; then
  out="${KOMMANDER_CONFIG:-$WORK/kommander.yaml}"
  [ -e "$out" ] && die "$out sudah ada; hapus dulu bila ingin dibuat ulang."
  nkp install kommander --init > "$out"
  ok "template installer: ${out#"$ROOT"/} — sesuaikan, lalu isi KOMMANDER_CONFIG di config/lab.env"
  exit 0
fi

step "Tahap 8 — gate Kommander"
kw get clusters.cluster.x-k8s.io -A --no-headers 2>/dev/null | awk '{print $2}' | grep -qx "$CLUSTER_NAME" \
  || die "Cluster belum self-managed (objek Cluster tidak ada di cluster sendiri). Jalankan: make pivot"
ok "cluster self-managed"
if bootstrap_alive; then warn "bootstrap masih hidup — boleh dihapus setelah pivot terverifikasi (make pivot menawarkannya)"; fi

idp=$(node_identity_problems)
[ -z "$idp" ] || { echo "$idp"; die "machine-id node ganda/salah — CSI tidak akan bisa melayani PVC Kommander."; }
ok "machine-id node unik"

sc=$(kw get sc -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}')
[ -n "$sc" ] || die "Tidak ada StorageClass default. Kommander membuat banyak PVC."
ok "StorageClass default: $sc"

bad=$(kw -n ntnx-system get pods --no-headers 2>/dev/null | awk '$3!="Running"' || true)
[ -z "$bad" ] || { echo "$bad" | sed 's/^/    /'; die "Pod CSI (ntnx-system) belum Running."; }
ok "CSI Running"
pvc=$(kw get pvc -A --no-headers 2>/dev/null | awk '$3!="Bound"' || true)
[ -z "$pvc" ] || { echo "$pvc" | sed 's/^/    /'; die "Ada PVC belum Bound — selesaikan dulu (CSI)."; }
ok "semua PVC Bound"

# Uji CSI nyata sebelum Kommander: PVC + pod kecil, harus Bound dan ter-mount
step "Uji PVC sebelum instalasi"
kw create ns nkp-pvc-test --dry-run=client -o yaml | kw apply -f - >/dev/null
cat <<YAML | kw -n nkp-pvc-test apply -f - >/dev/null
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: t}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
---
apiVersion: v1
kind: Pod
metadata: {name: t}
spec:
  securityContext: {runAsNonRoot: true, runAsUser: 65534, fsGroup: 65534, seccompProfile: {type: RuntimeDefault}}
  containers:
  - name: t
    image: ${SMOKE_IMAGE}
    command: ["sh","-c","echo ok > /data/ok && cat /data/ok && sleep 3600"]
    securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
    volumeMounts: [{name: d, mountPath: /data}]
  volumes: [{name: d, persistentVolumeClaim: {claimName: t}}]
YAML
if kw -n nkp-pvc-test wait --for=condition=Ready pod/t --timeout=5m >/dev/null 2>&1; then
  ok "PVC Bound + ter-mount di pod (CSI berfungsi)"
  kw delete ns nkp-pvc-test --wait=false >/dev/null
else
  kw -n nkp-pvc-test describe pod t | tail -15 | sed 's/^/    /'
  die "Uji PVC gagal — jangan pasang Kommander dulu. Namespace nkp-pvc-test dibiarkan untuk diperiksa."
fi

step "nkp install kommander"
args=(--kubeconfig "$KUBECONFIG_WL")
if [ -n "${KOMMANDER_CONFIG:-}" ]; then
  KOMMANDER_CONFIG="$(expand_path "$KOMMANDER_CONFIG")"
  [ -f "$KOMMANDER_CONFIG" ] || die "KOMMANDER_CONFIG $KOMMANDER_CONFIG tidak ada"
  args+=(--installer-config "$KOMMANDER_CONFIG")
fi
if nkp_has_flag "install kommander" --wait-timeout; then args+=(--wait-timeout "${KOMMANDER_TIMEOUT:-1h}"); fi
args+=("${KOMMANDER_EXTRA_FLAGS[@]}")
printf '  %q' nkp install kommander "${args[@]}"; echo
if ! run_logged kommander nkp install kommander "${args[@]}"; then
  if grep -q 'object not found' "$LAST_LOG"; then
    warn "Git server Kommander kehilangan isi repo (pod git restart / volume belum siap)."
    kw get pod -A | grep -iE 'git' | sed 's/^/    /' || true
    kw get pvc -A | grep -iE 'git' | sed 's/^/    /' || true
    die "Bila pod git sudah stabil dan PVC Bound, ulangi: make kommander. Bila tetap gagal, bersihkan instalasi Kommander (cek perintahnya: nkp uninstall kommander --help) lalu ulangi."
  fi
  die "nkp install kommander gagal. Lihat ${LAST_LOG#"$ROOT"/}"
fi

step "Status Kommander"
kw -n kommander get helmreleases 2>/dev/null | awk 'NR==1 || $3!="True"' | sed 's/^/    /' || true
nr=$(kw get pod -A --no-headers 2>/dev/null | awk '$4!="Running" && $4!="Completed"' || true)
[ -z "$nr" ] && ok "semua pod Running/Completed" || { warn "pod belum Running:"; echo "$nr" | sed 's/^/    /'; }
cat <<EOM

Kommander terpasang. Akses dashboard (kredensial tampil di terminal, tidak dicatat di log):
  nkp get dashboard --kubeconfig ${KUBECONFIG_WL}
EOM
