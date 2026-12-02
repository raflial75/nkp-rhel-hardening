#!/usr/bin/env bash
# Tahap 6 — pivot ke self-managed: capi-components → move → delete bootstrap.
# Setiap langkah dicek dulu; aman diulang bila terputus di tengah.
source "$(dirname "$0")/lib.sh"
load_config
require_vars CLUSTER_NAME CP_REPLICAS WORKER_REPLICAS
need_cmd nkp; need_cmd kubectl
EXPECTED=$((CP_REPLICAS + WORKER_REPLICAS))
unset KUBECONFIG   # sumber kebingungan sebelumnya: KUBECONFIG ter-export ke cluster baru

in_wl()        { kw get clusters.cluster.x-k8s.io -A --no-headers 2>/dev/null | awk '{print $2}' | grep -qx "$CLUSTER_NAME"; }
in_bootstrap() { bootstrap_alive && kb get clusters.cluster.x-k8s.io -A --no-headers 2>/dev/null | awk '{print $2}' | grep -qx "$CLUSTER_NAME"; }

capi_deploys_not_ready() {
  kw get deploy -A -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.status.availableReplicas}{"/"}{.spec.replicas}{"\n"}{end}' 2>/dev/null \
    | awk '$1 ~ /^(cap|caren|cert-manager)/ { split($3,a,"/"); if (a[1]+0 < a[2]+0) print "    " $0 }' || true
}

# ── Gate ─────────────────────────────────────────────────────────────
step "Tahap 6 — gate"
[ -s "$KUBECONFIG_WL" ] || die "Kubeconfig ${KUBECONFIG_WL#"$ROOT"/} belum ada. Selesaikan Tahap 5 (make cluster-wait)."
ready=$(kw get nodes --no-headers 2>/dev/null | awk '$2=="Ready"{n++} END{print n+0}')
[ "$ready" -ge "$EXPECTED" ] || die "Node Ready ${ready}/${EXPECTED}. Tunggu: make cluster-wait"
ok "node Ready ${ready}/${EXPECTED}"
idp=$(node_identity_problems)
[ -z "$idp" ] || { echo "$idp"; die "machine-id node ganda/salah (lihat make cluster-wait). Perbaiki dulu sebelum pivot."; }
ok "machine-id node unik"

if in_wl && ! in_bootstrap; then
  ok "Objek cluster sudah ada di cluster sendiri — move sudah pernah berhasil."
else
  bad=$(kw get pods -A --no-headers 2>/dev/null \
        | awk '$1 ~ /^(kube-system|caren-system|ntnx-system|cert-manager)$/ && $4!="Running" && $4!="Completed" {print "    " $0}' || true)
  if [ -n "$bad" ]; then
    echo "$bad"
    die "Pod inti belum Running. Selesaikan dulu (lihat Troubleshooting: image pull lambat / CSI attach), lalu ulangi make pivot."
  fi
  ok "pod inti Running"
  pvc=$(kw get pvc -A --no-headers 2>/dev/null | awk '$3!="Bound" {print "    " $0}' || true)
  [ -z "$pvc" ] || { echo "$pvc"; die "Ada PVC belum Bound."; }
  ok "PVC Bound"

  # ── 1. CAPI components di cluster baru ──────────────────────────────
  step "6.1 — nkp create capi-components --kubeconfig ${KUBECONFIG_WL#"$ROOT"/}"
  if kw get ns capi-system >/dev/null 2>&1 && [ -z "$(capi_deploys_not_ready)" ]; then
    ok "CAPI components sudah terpasang dan Available"
  else
    run_logged capi-components nkp create capi-components --kubeconfig "$KUBECONFIG_WL" \
      || warn "nkp keluar dengan error/timeout — cek deployment langsung (image pull via Harbor bisa lambat)"
    log "Menunggu deployment CAPI Available (maks 45 menit)…"
    end=$(( $(date +%s) + 45*60 )); last=""
    while :; do
      nr=$(capi_deploys_not_ready)
      if kw get ns capi-system >/dev/null 2>&1 && [ -z "$nr" ]; then ok "semua deployment CAPI Available"; break; fi
      [ "$nr" != "$last" ] && { echo "  $(date +%H:%M:%S) belum Available:"; echo "$nr"; last="$nr"; }
      [ "$(date +%s)" -ge "$end" ] && die "CAPI components belum Available. Cek: kubectl --kubeconfig ${KUBECONFIG_WL} get pods -A | grep -v Running"
      sleep ${POLL_SEC:-30}
    done
  fi

  # ── 2. Move ─────────────────────────────────────────────────────────
  step "6.2 — nkp move capi-resources"
  ctx=$(bootstrap_context); BSKC=$(bootstrap_kubeconfig)
  [ -n "$ctx" ] || die "Bootstrap tidak ditemukan, padahal objek cluster belum ada di cluster baru."
  in_bootstrap || die "Cluster ${CLUSTER_NAME} tidak ditemukan di bootstrap (${BSKC} / ${ctx})."
  ns=$(kb get clusters.cluster.x-k8s.io -A --no-headers | awk -v c="$CLUSTER_NAME" '$2==c{print $1; exit}')
  ok "sumber = ${BSKC#"$ROOT"/} (context ${ctx}), namespace ${ns}"
  # NKP 2.18: objek NKPCluster ikut dipindah → CRD-nya wajib sudah ada di cluster tujuan
  if kb get crd clusters.nkp.nutanix.com >/dev/null 2>&1 && ! kw get crd clusters.nkp.nutanix.com >/dev/null 2>&1; then
    die "CRD clusters.nkp.nutanix.com belum ada di cluster baru — capi-components belum lengkap. Ulangi: make pivot"
  fi
  mv_args=(--to-kubeconfig "$KUBECONFIG_WL")
  if nkp_has_flag "move capi-resources" --from-kubeconfig; then mv_args+=(--from-kubeconfig "$BSKC"); fi
  if nkp_has_flag "move capi-resources" --namespace; then mv_args+=(--namespace "$ns"); fi
  KUBECONFIG="$BSKC" kubectl config use-context "$ctx" >/dev/null
  if ! run_logged capi-move env KUBECONFIG="$BSKC" nkp move capi-resources "${mv_args[@]}"; then
    die "nkp move gagal. JANGAN hapus bootstrap. Kirim ${LAST_LOG#"$ROOT"/}."
  fi
fi

# ── Verifikasi pasca-move ──────────────────────────────────────────────
step "6.3 — verifikasi di cluster sendiri"
in_wl || die "Objek Cluster ${CLUSTER_NAME} tidak ada di cluster baru. JANGAN hapus bootstrap."
n=$(kw get machines -A -l "cluster.x-k8s.io/cluster-name=${CLUSTER_NAME}" --no-headers 2>/dev/null | wc -l)
[ "$n" -ge "$EXPECTED" ] || die "Hanya ${n}/${EXPECTED} Machine terlihat di cluster baru. JANGAN hapus bootstrap."
ok "Cluster + ${n} Machine ada di cluster sendiri"
ns=$(kw get clusters.cluster.x-k8s.io -A --no-headers | awk -v c="$CLUSTER_NAME" '$2==c{print $1; exit}')
log "Menunggu kondisi Ready (maks 20 menit)…"
kw -n "$ns" wait --for=condition=Ready "cluster/${CLUSTER_NAME}" --timeout=20m \
  || die "Cluster belum Ready setelah move. Cek: nkp describe cluster -c ${CLUSTER_NAME} --kubeconfig ${KUBECONFIG_WL}"
ok "Cluster Ready di cluster sendiri"
nkp describe cluster -c "$CLUSTER_NAME" --kubeconfig "$KUBECONFIG_WL" 2>/dev/null || true

# ── 3. Hapus bootstrap ─────────────────────────────────────────────────
if bootstrap_alive; then
  step "6.4 — hapus cluster bootstrap"
  if confirm "Semua cek lulus. Hapus cluster bootstrap sekarang?"; then
    run_logged delete-bootstrap nkp_bs "delete bootstrap" || die "nkp delete bootstrap gagal"
    ok "bootstrap dihapus"
  else
    warn "bootstrap dibiarkan. Hapus nanti dengan: nkp delete bootstrap"
  fi
fi

cat <<EOF

Cluster ${CLUSTER_NAME} sekarang self-managed.
  export KUBECONFIG=${KUBECONFIG_WL}
Lanjut Tahap 7:
  make validate
EOF
