#!/usr/bin/env bash
# Tahap 4 (cek) — IMAGE-B ada di Prism, tipe disk, lengkap, dan namanya memuat versi Kubernetes.
source "$(dirname "$0")/lib.sh"
load_config
require_vars PC_ENDPOINT NUTANIX_USER IMAGE_B_NAME K8S_VERSION
ask_secret NUTANIX_PASSWORD "Password Prism Central untuk ${NUTANIX_USER}"

step "Tahap 4 — cek IMAGE-B"
[[ "$IMAGE_B_NAME" == *"$K8S_VERSION"* ]] \
  || die "IMAGE_B_NAME '$IMAGE_B_NAME' tidak memuat '$K8S_VERSION' — preflight NKP (NutanixVMImageKubernetesVersion) akan menolak."
pc_check_auth
pc_require_image "$IMAGE_B_NAME" DISK_IMAGE

report="$ROOT/ansible/reports/${BUILD_VM_NAME}/report.html"
[ -f "$report" ] && ok "laporan scan image: ${report#"$ROOT"/}" \
  || warn "laporan scan image tidak ada di ${report#"$ROOT"/} — pastikan make harden/scan sudah jalan untuk VM ini"

cat <<EOF

IMAGE-B siap. VM build (${BUILD_VM_NAME}) boleh dihapus setelah image ini terbukti bisa dipakai.
Lanjut Tahap 5:
  make cluster
EOF
