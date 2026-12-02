#!/usr/bin/env bash
# Tahap 2 — VM build dari IMAGE-A
#   02-build-vm.sh userdata  → buat work/harden-cloud-init.yaml + checklist Prism
#   02-build-vm.sh check     → tunggu SSH, cek sudo/layout/boot order/DVD, tulis inventory Ansible
source "$(dirname "$0")/lib.sh"
load_config
mode="${1:-check}"

render_ansible() {
  local inv="$ROOT/ansible/inventory/hosts.yml" lab="$ROOT/ansible/group_vars/all/10-lab.yml"
  cat > "$inv" <<EOF
---
# DIBUAT OLEH bin/02-build-vm.sh dari config/lab.env — jangan diedit manual.
# Inventory HANYA berisi VM build. Jangan arahkan ke node cluster.
all:
  children:
    image_build:
      hosts:
        ${BUILD_VM_NAME}:
          ansible_host: ${BUILD_VM_IP}
          ansible_user: ${BUILD_USER}
          ansible_ssh_private_key_file: ${BUILD_SSH_KEY}
EOF
  cat > "$lab" <<EOF
---
# DIBUAT OLEH bin/02-build-vm.sh dari config/lab.env — jangan diedit manual.
# Menimpa 00-defaults.yml (file dibaca urut abjad).
use_dvd_repo: ${USE_DVD_REPO}
node_role: ${NODE_ROLE}
cni_plugin: ${CNI}
pod_cidr: "${POD_CIDR}"
service_cidr: "${SERVICE_CIDR}"
node_cidr: "${NODE_CIDR}"
build_user: ${BUILD_USER}
node_ssh_users:
  - ${NODE_SSH_USER}
# v2 — requirement customer
ntp_servers:
$(printf '  - "%s"\n' "${NTP_SERVERS[@]}")
ssh_allowed_cidrs:
$(printf '  - "%s"\n' "${SSH_ALLOWED_CIDRS[@]}")
firewall_default_zone: ${FIREWALL_DEFAULT_ZONE}
firewall_log_denied: ${FIREWALL_LOG_DENIED}
disable_ipv6: ${DISABLE_IPV6}
password_minlen: ${PASSWORD_MINLEN}
logrotate_weeks: ${LOGROTATE_WEEKS}
pam_remember_in_system_auth: ${PAM_REMEMBER_IN_SYSTEM_AUTH}
EOF
  ok "ansible/inventory/hosts.yml dan ansible/group_vars/all/10-lab.yml ditulis"
}

case "$mode" in
# ────────────────────────────────────────────────────────────────────
userdata)
  require_vars IMAGE_A_NAME BUILD_VM_NAME BUILD_USER SUBNET_BUILD
  need_cmd openssl; need_cmd ssh-keygen
  step "Tahap 2 — cloud-init VM build"
  if [ ! -f "$BUILD_SSH_KEY" ]; then
    mkdir -p "$(dirname "$BUILD_SSH_KEY")"
    ssh-keygen -q -t ed25519 -N "" -C "${BUILD_USER}@nkp-build" -f "$BUILD_SSH_KEY"
    ok "SSH key baru: $BUILD_SSH_KEY"
  fi
  [ -f "$BUILD_SSH_KEY.pub" ] || ssh-keygen -y -f "$BUILD_SSH_KEY" > "$BUILD_SSH_KEY.pub"
  pub=$(cat "$BUILD_SSH_KEY.pub")

  log "Password sudo user ${BUILD_USER}. Ini yang nanti diminta sebagai 'BECOME password' oleh make."
  log "PERHATIAN: salah ketik 3x = user terkunci 15 menit (faillock CIS)."
  while :; do
    read -rsp "  password ${BUILD_USER}: " p1; echo
    read -rsp "  ulangi           : " p2; echo
    [ ${#p1} -ge 8 ] || { warn "minimal 8 karakter"; continue; }
    [ "$p1" = "$p2" ] && break
    warn "tidak sama, ulangi"
  done
  hash=$(openssl passwd -6 -stdin <<<"$p1"); unset p1 p2

  ud="$WORK/harden-cloud-init.yaml"
  cat > "$ud" <<EOF
#cloud-config
# Dibuat oleh make build-vm-userdata. Tempel ke Prism: Guest Customization → Cloud-init.
# Password wajib ada: baseline CIS mencabut NOPASSWD sudo di tengah proses.
users:
  - name: ${BUILD_USER}
    groups: [wheel]
    shell: /bin/bash
    lock_passwd: false
    hashed_passwd: "${hash}"
    sudo: ['ALL=(ALL) NOPASSWD:ALL']
    ssh_authorized_keys:
      - "${pub}"
ssh_pwauth: false
package_update: false
EOF
  chmod 600 "$ud"
  ok "work/harden-cloud-init.yaml"
  cat <<EOF

Langkah berikutnya (Prism Central → VMs → Create VM):
  Nama      : ${BUILD_VM_NAME}
  CPU / RAM : 4 vCPU / 8 GiB
  Disk      : Clone from Image → ${IMAGE_A_NAME}  (jangan diubah ukurannya)
EOF
  if [ "$USE_DVD_REPO" = "true" ]; then
    echo "  CD-ROM    : DVD RHEL 8.10 (repo paket untuk hardening)"
  fi
  cat <<EOF
  NIC       : ${SUBNET_BUILD}
  Boot      : UEFI, boot device = DISK (bukan CD-ROM)
  Guest Customization → Cloud-init → isi dengan work/harden-cloud-init.yaml

  Setelah VM dibuat, pastikan boot dari disk (di CVM):
    acli vm.update_boot_device ${BUILD_VM_NAME} disk_addr=scsi.0
  Power on, catat IP-nya, isi BUILD_VM_IP di config/lab.env, lalu:
    make build-vm-check
EOF
  ;;
# ────────────────────────────────────────────────────────────────────
check)
  require_vars BUILD_VM_IP BUILD_VM_NAME BUILD_USER NODE_SSH_USER NODE_CIDR
  require_array NTP_SERVERS; require_array SSH_ALLOWED_CIDRS
  [ -f "$BUILD_SSH_KEY" ] || die "SSH key $BUILD_SSH_KEY tidak ada. Jalankan make build-vm-userdata dulu."
  mapfile -t SO < <(ssh_opts "$BUILD_SSH_KEY")
  step "Tahap 2 — cek VM build ${BUILD_USER}@${BUILD_VM_IP}"

  log "Menunggu SSH (maks 10 menit)…"
  for i in $(seq 1 60); do
    if ssh "${SO[@]}" "${BUILD_USER}@${BUILD_VM_IP}" true 2>/dev/null; then ok "SSH masuk"; break; fi
    [ "$i" -eq 60 ] && die "SSH ke ${BUILD_VM_IP} gagal 10 menit. Cek IP, cloud-init (console: tail /var/log/cloud-init.log), dan public key."
    sleep 10
  done

  ssh "${SO[@]}" "${BUILD_USER}@${BUILD_VM_IP}" sudo -n true 2>/dev/null \
    && ok "sudo tanpa password (dari cloud-init) berfungsi" \
    || die "sudo -n gagal. Cloud-init belum selesai atau user-data salah. Console: cloud-init status --long"

  log "Cek isi VM (layout, KIB, boot order, repo)…"
  set +e
  ssh "${SO[@]}" "${BUILD_USER}@${BUILD_VM_IP}" "sudo bash -s" "$USE_DVD_REPO" <<'REMOTE'
rc=0
pass() { echo "  OK    $*"; }
fail() { echo "  GAGAL $*"; rc=1; }
note() { echo "  INFO  $*"; }
has_opt() { case ",$1," in *",$2,"*) return 0;; esac; return 1; }

. /etc/os-release
[[ "$VERSION_ID" == 8.* ]] && pass "$PRETTY_NAME" || fail "OS $PRETTY_NAME (harus RHEL 8)"
[ -f /etc/nkp-base-release ] && pass "base dari kickstart dev" || fail "/etc/nkp-base-release tidak ada — IMAGE-A bukan dari base kickstart"
command -v kubelet >/dev/null && pass "kubelet $(kubelet --version 2>/dev/null | awk '{print $2}')" || fail "kubelet tidak ada — ini bukan IMAGE-A hasil KIB"
{ command -v containerd || ls /usr/local/bin/containerd; } >/dev/null 2>&1 && pass "containerd ada" || fail "containerd tidak ada"
systemctl is-active -q kubelet && fail "kubelet AKTIF — ini node cluster, bukan VM build" || pass "kubelet tidak aktif"

for p in /home /tmp /var /var/tmp /var/log /var/log/audit /var/lib/kubelet /var/lib/containerd; do
  if ! o=$(findmnt -no OPTIONS --mountpoint "$p"); then fail "$p bukan mount terpisah"; continue; fi
  case "$p" in
    /var/lib/kubelet|/var/lib/containerd)
      if has_opt "$o" noexec || has_opt "$o" nosuid; then fail "$p memakai noexec/nosuid ($o)"; else pass "$p exec+suid"; fi ;;
    *) pass "$p" ;;
  esac
done
[ -z "$(swapon --noheadings)" ] && pass "tanpa swap" || fail "swap aktif"
cloud-init status 2>/dev/null | grep -q done && pass "cloud-init selesai" || note "cloud-init: $(cloud-init status 2>/dev/null)"

if command -v efibootmgr >/dev/null; then
  first=$(efibootmgr | awk -F': ' '/^BootOrder/ {split($2,a,","); print a[1]}')
  entry=$(efibootmgr | grep -E "^Boot${first}" || true)
  if grep -qiE 'dvd|cd-?rom' <<<"$entry"; then
    fail "boot pertama = CD-ROM ($entry). Di CVM: acli vm.update_boot_device <vm> disk_addr=scsi.0 lalu reboot VM"
  else pass "boot pertama: ${entry:-tidak terbaca}"; fi
else note "efibootmgr tidak ada — cek boot order manual di Prism"; fi

if [ "$1" = "true" ]; then
  if [ -b /dev/sr0 ] && blkid /dev/sr0 | grep -qi 'RHEL'; then pass "DVD RHEL terpasang di /dev/sr0 ($(blkid -s LABEL -o value /dev/sr0))"
  else fail "USE_DVD_REPO=true tapi DVD RHEL tidak ada di /dev/sr0"; fi
fi
avail=$(df --output=avail -BG / | tail -1 | tr -dc 0-9)
[ "$avail" -ge 5 ] && pass "/ sisa ${avail}G" || fail "/ sisa ${avail}G (< 5G)"
exit $rc
REMOTE
  rc=$?
  set -e
  [ $rc -eq 0 ] || die "VM build belum siap (lihat GAGAL di atas)."

  render_ansible
  cat <<EOF

VM build siap. SEKARANG ambil snapshot VM di Prism (rollback cepat bila hardening meleset).
Lanjut Tahap 3:
  make secrets      # sekali saja: hash password root break-glass + GRUB
  make tailoring
  make harden       # minta BECOME password = password ${BUILD_USER}
EOF
  ;;
render)
  require_vars BUILD_VM_IP BUILD_VM_NAME
  require_array NTP_SERVERS; require_array SSH_ALLOWED_CIDRS
  render_ansible ;;
*) die "mode tidak dikenal: $mode" ;;
esac
