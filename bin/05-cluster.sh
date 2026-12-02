#!/usr/bin/env bash
# Tahap 5 — buat cluster dari IMAGE-B (dikelola cluster bootstrap), tunggu sampai semua node Ready.
#   05-cluster.sh create   → gate + nkp create cluster + wait
#   05-cluster.sh wait     → hanya menunggu / cek status (aman diulang)
source "$(dirname "$0")/lib.sh"
load_config
mode="${1:-create}"

require_vars PC_ENDPOINT NUTANIX_USER PE_CLUSTER_NAME SUBNET_CLUSTER STORAGE_CONTAINER IMAGE_B_NAME \
             K8S_VERSION CLUSTER_NAME CP_ENDPOINT_IP LB_IP_RANGE NODE_SSH_USER NODE_SSH_PRIVKEY \
             POD_CIDR SERVICE_CIDR CP_REPLICAS WORKER_REPLICAS
need_cmd nkp; need_cmd kubectl; need_cmd python3
EXPECTED=$((CP_REPLICAS + WORKER_REPLICAS))

cluster_in_bootstrap() {
  bootstrap_alive || return 1
  kb get clusters.cluster.x-k8s.io -A --no-headers 2>/dev/null | awk '{print $2}' | grep -qx "$CLUSTER_NAME"
}

cluster_ns() {
  kb get clusters.cluster.x-k8s.io -A --no-headers 2>/dev/null | awk -v n="$CLUSTER_NAME" '$2==n {print $1; exit}'
}

fetch_kubeconfig() {
  local ns; ns=$(cluster_ns)
  [ -n "$ns" ] || return 1
  local tmp; tmp=$(mktemp)
  if kb -n "$ns" get secret "${CLUSTER_NAME}-kubeconfig" -o jsonpath='{.data.value}' 2>/dev/null | base64 -d > "$tmp" && [ -s "$tmp" ]; then
    mv "$tmp" "$KUBECONFIG_WL"; chmod 600 "$KUBECONFIG_WL"; return 0
  fi
  rm -f "$tmp"; return 1
}

machine_phases() {
  kb get machines -A -l "cluster.x-k8s.io/cluster-name=${CLUSTER_NAME}" \
    -o jsonpath='{range .items[*]}{.status.phase}{"\n"}{end}' 2>/dev/null || true
}

nodes_ready() {
  [ -s "$KUBECONFIG_WL" ] || { echo 0; return; }
  KUBECONFIG="$KUBECONFIG_WL" kubectl get nodes --no-headers 2>/dev/null | awk '$2=="Ready"{n++} END{print n+0}'
}

status_line() {
  local m
  m=$(machine_phases | grep . | sort | uniq -c | awk '{printf "%s=%s ", $2, $1}' || true)
  printf 'machines: %s| node Ready: %s/%s' "${m:-belum ada }" "$(nodes_ready)" "$EXPECTED"
}

wait_cluster() {
  step "Menunggu cluster ${CLUSTER_NAME} (maks ${CLUSTER_WAIT_MIN} menit)"
  cluster_in_bootstrap || die "Cluster ${CLUSTER_NAME} tidak ada di bootstrap. Jalankan: make cluster"
  local end=$(( $(date +%s) + CLUSTER_WAIT_MIN*60 )) last="" line ready running
  while :; do
    [ -s "$KUBECONFIG_WL" ] || fetch_kubeconfig || true
    line=$(status_line)
    [ "$line" != "$last" ] && { printf '  %s  %s\n' "$(date +%H:%M:%S)" "$line"; last="$line"; }
    running=$(machine_phases | grep -cx Running || true)
    ready=$(nodes_ready)
    if [ "$running" -ge "$EXPECTED" ] && [ "$ready" -ge "$EXPECTED" ]; then
      ok "semua ${EXPECTED} machine Running dan node Ready"; break
    fi
    if [ "$(date +%s)" -ge "$end" ]; then
      warn "batas waktu habis. Status terakhir:"
      kb get machines -A -l "cluster.x-k8s.io/cluster-name=${CLUSTER_NAME}" -o wide || true
      kb get nutanixmachines -A 2>/dev/null || true
      die "Cluster belum siap. Aman untuk menunggu lagi: make cluster-wait"
    fi
    sleep ${POLL_SEC:-30}
  done
  ok "kubeconfig: ${KUBECONFIG_WL#"$ROOT"/}"

  step "Identitas node (machine-id = UUID VM, unik)"
  local idp; idp=$(node_identity_problems)
  if [ -n "$idp" ]; then
    echo "$idp"
    die "machine-id node ganda/salah → CSI akan attach volume ke VM lain atau crash VM_NOT_FOUND. Image dibuat tanpa generalize yang benar; bangun ulang IMAGE-B (make generalize). Darurat per node: sudo /usr/local/sbin/nkp-machine-id-guard && sudo systemctl restart kubelet"
  fi
  ok "machine-id semua node unik dan sama dengan UUID VM"

  step "Kesehatan workload cluster"
  local bad
  bad=$(kw get pods -A --no-headers 2>/dev/null | awk '$4!="Running" && $4!="Completed" {print}' || true)
  if [ -n "$bad" ]; then
    warn "Pod yang belum Running (image pull lewat Harbor bisa lambat — tunggu dan cek ulang dengan make cluster-wait):"
    echo "$bad" | sed 's/^/    /'
  else ok "semua pod Running/Completed"; fi
  local pvc
  pvc=$(kw get pvc -A --no-headers 2>/dev/null | awk '$3!="Bound"' || true)
  [ -z "$pvc" ] && ok "semua PVC Bound" || { warn "PVC belum Bound:"; echo "$pvc" | sed 's/^/    /'; }
  if kw get events -A --field-selector reason=FailedAttachVolume --no-headers 2>/dev/null | grep -q .; then
    warn "Ada event FailedAttachVolume (CSI gagal attach). Lihat Troubleshooting di runbook: CSI attach."
    kw get events -A --field-selector reason=FailedAttachVolume --no-headers | tail -5 | sed 's/^/    /'
  fi
  cat <<EOF

Lanjut Tahap 6 setelah semua pod Running (terutama caren-system, kube-system, ntnx-system):
  make pivot
EOF
}

if [ "$mode" = "wait" ]; then wait_cluster; exit 0; fi

# ── Gate ─────────────────────────────────────────────────────────────
ask_secret NUTANIX_PASSWORD "Password Prism Central untuk ${NUTANIX_USER}"
step "Tahap 5 — gate sebelum create cluster"
pc_check_auth
pc_require_named clusters "$PE_CLUSTER_NAME"
pc_require_named subnets "$SUBNET_CLUSTER"
[[ "$IMAGE_B_NAME" == *"$K8S_VERSION"* ]] || die "IMAGE_B_NAME harus memuat ${K8S_VERSION}"
pc_require_image "$IMAGE_B_NAME" DISK_IMAGE

[ -f "$NODE_SSH_PRIVKEY" ] || die "NODE_SSH_PRIVKEY $NODE_SSH_PRIVKEY tidak ada"
grep -qE '^(ssh-|ecdsa-)' "$NODE_SSH_PRIVKEY" && die "NODE_SSH_PRIVKEY menunjuk ke PUBLIC key ($NODE_SSH_PRIVKEY). Isi dengan PRIVATE key-nya (tanpa .pub); public key diturunkan otomatis."
PUB="$WORK/node-ssh.pub"
ssh-keygen -y -f "$NODE_SSH_PRIVKEY" > "$PUB" 2>/dev/null || die "Tidak bisa menurunkan public key dari $NODE_SSH_PRIVKEY"
ok "public key node: ${PUB#"$ROOT"/} (dari $NODE_SSH_PRIVKEY)"

{ docker info >/dev/null 2>&1 || podman info >/dev/null 2>&1; } || die "docker/podman tidak jalan di bastion (dibutuhkan cluster bootstrap)."
ok "container runtime bastion jalan"

if cluster_in_bootstrap; then
  warn "Cluster ${CLUSTER_NAME} sudah ada di bootstrap — create dilewati, lanjut menunggu."
  wait_cluster; exit 0
fi

if ping -c2 -W1 "$CP_ENDPOINT_IP" >/dev/null 2>&1; then
  die "CP_ENDPOINT_IP ${CP_ENDPOINT_IP} sudah menjawab ping — dipakai host lain (atau cluster lama belum dihapus: make cleanup-cluster)."
fi
ok "VIP ${CP_ENDPOINT_IP} tidak dipakai"

REG=()
if [ -n "${REGISTRY_MIRROR_URL:-}" ]; then
  ask_secret REGISTRY_MIRROR_PASSWORD "Password registry ${REGISTRY_MIRROR_USER}"
  host=$(sed -E 's#^https?://##; s#/.*##' <<<"$REGISTRY_MIRROR_URL")
  rc=0
  code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 15 -u "${REGISTRY_MIRROR_USER}:${REGISTRY_MIRROR_PASSWORD}" "https://${host}/v2/") || rc=$?
  case "$rc" in
    0)  ;;
    6)  die "Bastion tidak bisa me-resolve ${host} (DNS). Cek: getent hosts ${host} — tambahkan ke DNS/ /etc/hosts bastion. Node juga harus bisa me-resolve nama ini." ;;
    7)  die "Koneksi ke ${host}:443 ditolak. Harbor mati atau port salah." ;;
    28) die "Timeout ke ${host}:443. Cek routing/firewall bastion → Harbor." ;;
    *)  die "curl ke ${host} gagal (rc=$rc)." ;;
  esac
  [ "$code" = "200" ] || die "Login Harbor ${host} gagal (HTTP $code). Cek user/password registry."
  ok "login Harbor ${host}"
  REG=(--registry-mirror-url "$REGISTRY_MIRROR_URL"
       --registry-mirror-username "$REGISTRY_MIRROR_USER"
       --registry-mirror-password "$REGISTRY_MIRROR_PASSWORD")
  [ -n "${REGISTRY_MIRROR_CACERT:-}" ] && REG+=(--registry-mirror-cacert "$REGISTRY_MIRROR_CACERT")
fi

SUB="create cluster nutanix"
required=(--cluster-name --endpoint --insecure --control-plane-endpoint-ip
          --control-plane-prism-element-cluster --control-plane-subnets --control-plane-vm-image --control-plane-replicas
          --worker-prism-element-cluster --worker-subnets --worker-vm-image --worker-replicas
          --kubernetes-service-load-balancer-ip-range --csi-storage-container --csi-file-system
          --csi-hypervisor-attached-volumes --ssh-public-key-file --ssh-username)
[ ${#REG[@]} -gt 0 ] && required+=(--registry-mirror-url --registry-mirror-username --registry-mirror-password)
[ -n "${REGISTRY_MIRROR_CACERT:-}" ] && required+=(--registry-mirror-cacert)
nkp_require_flags "$SUB" "${required[@]}"
ok "semua flag dikenal oleh nkp versi ini"

cmd=(nkp create cluster nutanix
  --cluster-name "$CLUSTER_NAME"
  --endpoint "https://${PC_ENDPOINT}:${PC_PORT}"
  --insecure
  --control-plane-endpoint-ip "$CP_ENDPOINT_IP"
  --control-plane-prism-element-cluster "$PE_CLUSTER_NAME"
  --control-plane-subnets "$SUBNET_CLUSTER"
  --control-plane-vm-image "$IMAGE_B_NAME"
  --control-plane-replicas "$CP_REPLICAS"
  --worker-prism-element-cluster "$PE_CLUSTER_NAME"
  --worker-subnets "$SUBNET_CLUSTER"
  --worker-vm-image "$IMAGE_B_NAME"
  --worker-replicas "$WORKER_REPLICAS"
  --kubernetes-service-load-balancer-ip-range "$LB_IP_RANGE"
  --csi-storage-container "$STORAGE_CONTAINER"
  --csi-file-system "$CSI_FILE_SYSTEM"
  "--csi-hypervisor-attached-volumes=${CSI_HYPERVISOR_ATTACHED}"
  --ssh-public-key-file "$PUB"
  --ssh-username "$NODE_SSH_USER")

# CIDR: harus sama dengan yang dipercaya firewalld di image (zona trusted)
for pair in "--kubernetes-pod-network-cidr:$POD_CIDR:192.168.0.0/16" "--kubernetes-service-cidr:$SERVICE_CIDR:10.96.0.0/12"; do
  IFS=: read -r f v def <<<"$pair"
  if nkp_has_flag "$SUB" "$f"; then cmd+=("$f" "$v")
  elif [ "$v" != "$def" ]; then die "nkp ini tidak punya $f, padahal config memakai $v (bukan default $def)."
  fi
done
if [ -n "${NKP_CREATE_TIMEOUT:-}" ] && nkp_has_flag "$SUB" --timeout; then cmd+=(--timeout "$NKP_CREATE_TIMEOUT"); fi
cmd+=("${REG[@]}" "${NKP_EXTRA_CLUSTER_FLAGS[@]}")

# Tampilkan perintah tanpa password
shown=("${cmd[@]}")
for i in "${!shown[@]}"; do [ "${shown[$i]}" = "${REGISTRY_MIRROR_PASSWORD:-__none__}" ] && shown[$i]='********'; done
step "Tahap 5 — nkp create cluster nutanix"
printf '  %q' "${shown[@]}"; echo
echo
log "TIDAK memakai --self-managed: pivot dikerjakan terpisah di Tahap 6 agar tiap langkah bisa dicek."
if ! run_logged nkp-create-cluster "${cmd[@]}"; then
  if cluster_in_bootstrap; then
    warn "nkp keluar dengan error/timeout, tapi cluster sudah terdaftar di bootstrap dan tetap diproses. Menunggu…"
  else
    die "nkp create cluster gagal sebelum cluster terdaftar. Lihat ${LAST_LOG#"$ROOT"/} (bagian preflight)."
  fi
fi
wait_cluster
