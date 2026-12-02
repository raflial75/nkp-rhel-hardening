#!/usr/bin/env bash
# Tahap 0 (cek) dan Tahap 1 — IMAGE-A via nkp create image nutanix (KIB)
#   01-image-a.sh base-check   → hanya cek base image di Prism
#   01-image-a.sh build        → cek + jalankan KIB
source "$(dirname "$0")/lib.sh"
load_config
mode="${1:-build}"

require_vars PC_ENDPOINT NUTANIX_USER PE_CLUSTER_NAME SUBNET_BUILD BASE_IMAGE_NAME KIB_OS K8S_VERSION
need_cmd curl; need_cmd python3
ask_secret NUTANIX_PASSWORD "Password Prism Central untuk ${NUTANIX_USER}"

step "Cek Prism untuk Tahap 1"
pc_check_auth
pc_require_named clusters "$PE_CLUSTER_NAME"
pc_require_named subnets "$SUBNET_BUILD"
pc_require_image "$BASE_IMAGE_NAME" DISK_IMAGE
[ "$mode" = "base-check" ] && { ok "Base image siap untuk KIB. Lanjut: make image-a"; exit 0; }

need_cmd nkp
step "Tahap 1 — nkp create image nutanix ${KIB_OS}"
flags=(--cluster --endpoint --subnet --source-image --insecure)
[ "$PC_PORT" != "9440" ] && flags+=(--port)
nkp_require_flags "create image nutanix" "${flags[@]}"

cmd=(nkp create image nutanix "$KIB_OS"
     --cluster "$PE_CLUSTER_NAME"
     --endpoint "$PC_ENDPOINT"
     --subnet "$SUBNET_BUILD"
     --source-image "$BASE_IMAGE_NAME"
     --insecure)
[ "$PC_PORT" != "9440" ] && cmd+=(--port "$PC_PORT")
cmd+=("${KIB_EXTRA_FLAGS[@]}")

log "Perintah: ${cmd[*]}"
log "Durasi wajar 20–40 menit. Jalankan di dalam tmux/screen."
t0=$(date -u +%Y-%m-%dT%H:%M:%SZ)
if ! run_logged kib "${cmd[@]}"; then
  cat >&2 <<EOF

KIB gagal. Lihat ${LAST_LOG#"$ROOT"/}. Penyebab yang pernah terjadi:
  - "rc 126 Permission denied" di /var/tmp → base image dibuat dari kickstart lama (noexec di /var/tmp)
  - menggantung di "waiting for SSH"        → cloud-init base image rusak; cek console VM sementara KIB
  - repo/paket tidak ditemukan              → lingkungan air-gapped butuh KIB_EXTRA_FLAGS (--artifacts-directory/--bundle)
EOF
  exit 1
fi

step "Mencari nama IMAGE-A"
log "Kandidat dari log KIB:"
grep -oE "[A-Za-z0-9._-]*${K8S_VERSION//./\\.}[A-Za-z0-9._-]*" "$LAST_LOG" | sort -u | sed 's/^/    /' || true
log "Image di Prism yang dibuat sejak ${t0} dan memuat ${K8S_VERSION}:"
pc_api POST images/list '{"kind":"image","length":500}' | sed '$d' | python3 -c '
import json, sys
t0, ver = sys.argv[1], sys.argv[2]
for e in json.load(sys.stdin).get("entities", []):
    n = e.get("status", {}).get("name", ""); c = e.get("metadata", {}).get("creation_time", "")
    if ver in n and c >= t0:
        print(f"    {n}   ({c})")
' "$t0" "$K8S_VERSION"

cat <<EOF

Isi IMAGE_A_NAME di config/lab.env dengan nama di atas, lalu:
  make build-vm-userdata
EOF
