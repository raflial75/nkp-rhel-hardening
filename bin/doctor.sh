#!/usr/bin/env bash
# make doctor — cek bastion + config sebelum mulai. Aman dijalankan kapan saja.
source "$(dirname "$0")/lib.sh"
trap - ERR
set +e
load_config

fails=0
bad()  { printf '%sGAGAL%s %s\n' "$C_R" "$C_0" "$*"; fails=$((fails+1)); }
chk()  { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1 — $3"; fi; }

step "Tool di bastion"
chk "python3"            "command -v python3"            "pasang python3"
chk "curl"               "command -v curl"               "pasang curl"
chk "openssl"            "command -v openssl"            "pasang openssl"
chk "ssh / ssh-keygen"   "command -v ssh && command -v ssh-keygen" "pasang openssh-client"
chk "xorriso/genisoimage/mkisofs (Tahap 0)" \
    "command -v xorriso || command -v genisoimage || command -v mkisofs" \
    "Ubuntu: sudo apt install -y xorriso"
chk "grub-mkpasswd-pbkdf2 (make secrets)" \
    "command -v grub-mkpasswd-pbkdf2 || command -v grub2-mkpasswd-pbkdf2" \
    "Ubuntu: sudo apt install -y grub-common"
chk "nkp"                "command -v nkp"                "salin binary nkp ke PATH"
chk "kubectl"            "command -v kubectl"            "salin kubectl ke PATH (versi ±1 dari ${K8S_VERSION})"
chk "docker/podman jalan (cluster bootstrap kind)" \
    "docker info || podman info" "nkp create cluster butuh container runtime di bastion"

if command -v nkp >/dev/null; then
  v=$(nkp version 2>/dev/null | head -5 | tr '\n' ' ')
  log "nkp version: ${v:-tidak terbaca}"
  if [ -n "${NKP_VERSION_EXPECTED:-}" ] && ! grep -q -- "$NKP_VERSION_EXPECTED" <<<"$v"; then
    bad "nkp bukan versi ${NKP_VERSION_EXPECTED}"
  fi
fi

step "Ansible (venv ${ANSIBLE_VENV})"
AP="$ANSIBLE_VENV/bin/ansible"
if [ -x "$AP" ]; then
  av=$("$AP" --version 2>/dev/null | head -1)
  if grep -qE 'core 2\.16\.' <<<"$av"; then ok "$av"
  else bad "$av — RHEL 8 (Python 3.6) butuh ansible-core 2.16: pip install 'ansible>=9,<10'"; fi
  for c in ansible.posix community.general; do
    chk "collection $c" "$ANSIBLE_VENV/bin/ansible-galaxy collection list $c | grep -q $c" \
        "$ANSIBLE_VENV/bin/ansible-galaxy collection install $c"
  done
else
  bad "venv tidak ada. Buat: python3 -m venv $ANSIBLE_VENV && $ANSIBLE_VENV/bin/pip install 'ansible>=9,<10'"
fi

step "Isi config/lab.env"
for v in PC_ENDPOINT NUTANIX_USER PE_CLUSTER_NAME SUBNET_BUILD SUBNET_CLUSTER STORAGE_CONTAINER \
         K8S_VERSION KIB_OS BASE_IMAGE_NAME IMAGE_B_NAME BUILD_VM_NAME NODE_CIDR NODE_SSH_USER \
         NODE_SSH_PRIVKEY CLUSTER_NAME CP_ENDPOINT_IP LB_IP_RANGE; do
  val="${!v:-}"
  if [ -z "$val" ] || [[ "$val" == *GANTI* ]]; then bad "$v belum diisi"; else ok "$v=$val"; fi
done
for v in IMAGE_A_NAME BUILD_VM_IP; do
  val="${!v:-}"
  if [ -z "$val" ] || [[ "$val" == *GANTI* ]]; then warn "$v belum diisi (normal sebelum Tahap 1/2)"; else ok "$v=$val"; fi
done

[[ "$IMAGE_B_NAME" == *"$K8S_VERSION"* ]] || bad "IMAGE_B_NAME harus memuat '${K8S_VERSION}' (preflight NutanixVMImageKubernetesVersion)"
[[ "$NODE_ROLE" =~ ^(all|controlplane|worker)$ ]] || bad "NODE_ROLE harus all|controlplane|worker"
[[ "$CNI" =~ ^(cilium|calico)$ ]] || bad "CNI harus cilium|calico"

python3 - "$NODE_CIDR" "${CP_ENDPOINT_IP:-}" "${LB_IP_RANGE:-}" "$POD_CIDR" "$SERVICE_CIDR" "${BUILD_VM_IP:-}" <<'PY' || fails=$((fails+1))
import ipaddress as ip, sys
node, vip, lb, pod, svc, bvm = sys.argv[1:7]
err = []
try:
    n = ip.ip_network(node)
    p = ip.ip_network(pod); s = ip.ip_network(svc)
    for a, b, an, bn in [(n, p, "NODE_CIDR", "POD_CIDR"), (n, s, "NODE_CIDR", "SERVICE_CIDR"), (p, s, "POD_CIDR", "SERVICE_CIDR")]:
        if a.overlaps(b): err.append(f"{an} {a} tumpang tindih dengan {bn} {b}")
    if "GANTI" not in vip:
        v = ip.ip_address(vip)
        if v not in n: err.append(f"CP_ENDPOINT_IP {v} di luar NODE_CIDR {n}")
    if "GANTI" not in lb:
        a, b = [ip.ip_address(x.strip()) for x in lb.split("-")]
        if a not in n or b not in n: err.append(f"LB_IP_RANGE {lb} di luar NODE_CIDR {n}")
        if a > b: err.append("LB_IP_RANGE terbalik")
        if "GANTI" not in vip and a <= ip.ip_address(vip) <= b: err.append("CP_ENDPOINT_IP berada di dalam LB_IP_RANGE")
except ValueError as e:
    err.append(f"format IP/CIDR salah: {e}")
for e in err: print(f"GAGAL {e}")
if not err: print(" OK  CIDR, VIP, dan LB range konsisten")
sys.exit(1 if err else 0)
PY

step "Requirement customer (v2)"
if [ ${#NTP_SERVERS[@]} -eq 0 ] || [[ "${NTP_SERVERS[*]}" == *GANTI* ]]; then bad "NTP_SERVERS belum diisi (1e)"; else ok "NTP_SERVERS=${NTP_SERVERS[*]}"; fi
if [ ${#SSH_ALLOWED_CIDRS[@]} -eq 0 ] || [[ "${SSH_ALLOWED_CIDRS[*]}" == *GANTI* ]]; then bad "SSH_ALLOWED_CIDRS belum diisi (7d)"
else
  ok "SSH_ALLOWED_CIDRS=${SSH_ALLOWED_CIDRS[*]}"
  # IP bastion harus termasuk; kalau tidak, Ansible & make validate terkunci setelah default zone = drop
  first=$(python3 -c "import ipaddress,sys; print(next(ipaddress.ip_network(sys.argv[1]).hosts()))" "$NODE_CIDR" 2>/dev/null)
  src=$(ip -4 route get "$first" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
  if [ -z "$src" ]; then bad "tidak bisa menentukan IP bastion ke $NODE_CIDR (perintah 'ip' tidak ada / tidak ada route)"
  elif python3 - "$src" "${SSH_ALLOWED_CIDRS[@]}" "$NODE_CIDR" <<'PY'
import ipaddress, sys
ip = ipaddress.ip_address(sys.argv[1])
sys.exit(0 if any(ip in ipaddress.ip_network(c, strict=False) for c in sys.argv[2:]) else 1)
PY
  then ok "IP bastion $src termasuk SSH_ALLOWED_CIDRS / NODE_CIDR"
  else bad "IP bastion $src TIDAK termasuk SSH_ALLOWED_CIDRS/NODE_CIDR — SSH ke node akan terblokir firewalld"; fi
fi
[[ "$FIREWALL_DEFAULT_ZONE" =~ ^(drop|public)$ ]] || bad "FIREWALL_DEFAULT_ZONE harus drop|public"
[[ "$FIREWALL_LOG_DENIED" =~ ^(all|unicast|broadcast|multicast|off)$ ]] || bad "FIREWALL_LOG_DENIED tidak valid"
[[ "$PASSWORD_MINLEN" =~ ^[0-9]+$ ]] || bad "PASSWORD_MINLEN harus angka"

step "SSH key"
if [ -f "$NODE_SSH_PRIVKEY" ] && grep -qE '^(ssh-|ecdsa-)' "$NODE_SSH_PRIVKEY"; then
  bad "NODE_SSH_PRIVKEY menunjuk ke public key ($NODE_SSH_PRIVKEY) — isi dengan private key-nya (tanpa .pub)"
elif [ -f "$NODE_SSH_PRIVKEY" ]; then
  if ssh-keygen -y -f "$NODE_SSH_PRIVKEY" >/dev/null 2>&1; then ok "private key node: $NODE_SSH_PRIVKEY"
  else bad "$NODE_SSH_PRIVKEY bukan private key yang valid (atau ber-passphrase)"; fi
  perm=$(stat -c %a "$NODE_SSH_PRIVKEY")
  [[ "$perm" =~ ^[46]00$ ]] || bad "permission $NODE_SSH_PRIVKEY = $perm; jalankan: chmod 600 $NODE_SSH_PRIVKEY"
else
  bad "NODE_SSH_PRIVKEY $NODE_SSH_PRIVKEY tidak ada"
fi
[ -f "$BUILD_SSH_KEY" ] && ok "key VM build: $BUILD_SSH_KEY" || warn "key VM build belum ada — dibuat otomatis oleh make build-vm-userdata"

step "Prism Central"
if [[ "$PC_ENDPOINT" != *GANTI* ]]; then
  code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 15 "https://${PC_ENDPOINT}:${PC_PORT}/api/nutanix/v3/users/me")
  case "$code" in
    401|200) ok "PC ${PC_ENDPOINT}:${PC_PORT} bisa dijangkau (HTTP $code)" ;;
    *) bad "PC ${PC_ENDPOINT}:${PC_PORT} tidak bisa dijangkau (HTTP $code)" ;;
  esac
  if [ -n "${NUTANIX_PASSWORD:-}" ]; then
    ( pc_check_auth && pc_require_named clusters "$PE_CLUSTER_NAME" && pc_require_named subnets "$SUBNET_BUILD" \
      && pc_require_named subnets "$SUBNET_CLUSTER" ) || fails=$((fails+1))
    # CSI 3.x mencari VM node lewat API v4; akun tanpa visibilitas VM → CSI crash VM_NOT_FOUND
    v4tmp=$(mktemp)
    v4code=$(curl -sk --max-time 30 -o "$v4tmp" -w '%{http_code}' -u "${NUTANIX_USER}:${NUTANIX_PASSWORD}" \
      "https://${PC_ENDPOINT}:${PC_PORT}/api/vmm/v4.0/ahv/config/vms?\$limit=1")
    case "$v4code" in
      200) if grep -q '"extId"' "$v4tmp"; then ok "akun ${NUTANIX_USER} bisa membaca VM lewat API v4 (dibutuhkan CSI)"
           else bad "API v4 menjawab tanpa data VM — akun ${NUTANIX_USER} tidak melihat VM (RBAC). CSI akan crash VM_NOT_FOUND; pakai akun dengan role yang mencakup VM cluster"; fi ;;
      404) warn "PC tidak menyediakan API vmm v4 (versi PC lama?) — CSI 3.x membutuhkannya" ;;
      401|403) bad "API v4 menolak akun ${NUTANIX_USER} (HTTP $v4code) — CSI/CAPX butuh akses baca-tulis VM dan Volume Group" ;;
      *) warn "cek API v4 VM: HTTP $v4code" ;;
    esac
    rm -f "$v4tmp"
    j=$(pc_find images "$BASE_IMAGE_NAME" 2>/dev/null); [ -n "$j" ] && ok "BASE_IMAGE_NAME sudah ada: $j" || warn "BASE_IMAGE_NAME belum ada (normal sebelum Tahap 0 selesai)"
  else
    warn "NUTANIX_PASSWORD belum di-export — cek login, cluster, dan subnet dilewati"
  fi
fi

step "Registry mirror"
if [ -n "${REGISTRY_MIRROR_URL:-}" ]; then
  host=$(sed -E 's#^https?://##; s#/.*##' <<<"$REGISTRY_MIRROR_URL")
  code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 15 "https://${host}/v2/")
  case "$code" in 200|401) ok "Harbor ${host} menjawab /v2/ (HTTP $code)";; *) bad "Harbor ${host} tidak menjawab /v2/ (HTTP $code)";; esac
  [ -z "${REGISTRY_MIRROR_CACERT:-}" ] || [ -f "$REGISTRY_MIRROR_CACERT" ] || bad "REGISTRY_MIRROR_CACERT $REGISTRY_MIRROR_CACERT tidak ada"
else
  warn "REGISTRY_MIRROR_URL kosong — node akan pull langsung ke internet"
fi

echo
if [ "$fails" -eq 0 ]; then ok "doctor: semua cek lulus"; else die "doctor: $fails cek gagal — perbaiki dulu sebelum lanjut"; fi
