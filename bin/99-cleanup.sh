#!/usr/bin/env bash
# Hapus cluster (dan bootstrap) supaya bisa redeploy dari awal.
#   99-cleanup.sh [NAMA_CLUSTER]   default: CLUSTER_NAME di config
#   WLCONF=/path/kubeconfig 99-cleanup.sh NAMA   untuk cluster lama di luar work/
# Menangani tiga keadaan:
#   A. cluster masih dikelola bootstrap (belum move)  → nkp delete cluster via bootstrap
#   B. cluster self-managed (sudah move)              → nkp delete cluster --self-managed
#   C. hanya bootstrap yang tersisa                   → nkp delete bootstrap
source "$(dirname "$0")/lib.sh"
load_config
need_cmd nkp; need_cmd kubectl
unset KUBECONFIG
NAME="${1:-$CLUSTER_NAME}"
WLCONF="${WLCONF:-$WORK/${NAME}.conf}"   # override: WLCONF=~/rn-nkp-rhel.conf
[ -n "$NAME" ] || die "nama cluster kosong"
CLUSTER_NAME="$NAME"   # bootstrap_kubeconfig mencari <NAME>-bootstrap.conf

ctx=$(bootstrap_context); BSKC=$(bootstrap_kubeconfig)
bootstrap_alive || ctx=""
in_bs=false
if [ -n "$ctx" ] && kb get clusters.cluster.x-k8s.io -A --no-headers 2>/dev/null | awk '{print $2}' | grep -qx "$NAME"; then in_bs=true; fi
in_self=false
if [ -s "$WLCONF" ] && KUBECONFIG="$WLCONF" kubectl get clusters.cluster.x-k8s.io -A --no-headers 2>/dev/null | awk '{print $2}' | grep -qx "$NAME"; then in_self=true; fi

step "Cleanup cluster ${NAME}"
echo "  bootstrap        : ${ctx:-tidak ada}${ctx:+ (${BSKC#"$ROOT"/})}"
echo "  dikelola bootstrap: $in_bs"
echo "  self-managed     : $in_self (${WLCONF#"$ROOT"/})"
echo
if [ "$in_bs" = false ] && [ "$in_self" = false ] && [ -z "$ctx" ]; then
  ok "tidak ada yang perlu dihapus"; exit 0
fi

read -rp "Ketik nama cluster '${NAME}' untuk konfirmasi penghapusan: " ans
[ "$ans" = "$NAME" ] || die "dibatalkan"

if [ "$in_bs" = true ]; then
  ns=$(kb get clusters.cluster.x-k8s.io -A --no-headers | awk -v n="$NAME" '$2==n{print $1; exit}')
  KUBECONFIG="$BSKC" kubectl config use-context "$ctx" >/dev/null
  # move yang gagal di tengah bisa meninggalkan objek paused → delete menggantung
  for kind in clusters.cluster.x-k8s.io clusters.nkp.nutanix.com; do
    if [ "$(kb -n "$ns" get "$kind" "$NAME" -o jsonpath='{.spec.paused}' 2>/dev/null)" = "true" ]; then
      warn "$kind/$NAME paused (sisa move gagal) — dilepas"
      kb -n "$ns" patch "$kind" "$NAME" --type merge -p '{"spec":{"paused":false}}' >/dev/null
    fi
  done
  extra=()
  if [ "$ns" != "default" ]; then
    nkp_require_flags "delete cluster" --namespace; extra=(--namespace "$ns")
  fi
  run_logged delete-cluster nkp_bs "delete cluster" -c "$NAME" "${extra[@]}" \
    || die "nkp delete cluster gagal. VM mungkin perlu dihapus manual di Prism (prefix ${NAME}-)."
elif [ "$in_self" = true ]; then
  nkp_require_flags "delete cluster" --self-managed --kubeconfig
  run_logged delete-cluster nkp delete cluster -c "$NAME" --kubeconfig "$WLCONF" --self-managed \
    || die "nkp delete cluster --self-managed gagal. Lihat log; VM mungkin perlu dihapus manual di Prism."
fi
ok "cluster ${NAME} dihapus"

if bootstrap_alive; then
  run_logged delete-bootstrap nkp_bs "delete bootstrap" || warn "nkp delete bootstrap gagal"
fi
rm -f "$WLCONF"
cat <<EOF

Sisa yang dicek manual di Prism Central:
  - VM berawalan ${NAME}- (seharusnya sudah terhapus)
  - Volume Group sisa CSI (pvc-*) milik cluster ini
  - IP VIP ${CP_ENDPOINT_IP:-} tidak lagi menjawab ping
EOF
