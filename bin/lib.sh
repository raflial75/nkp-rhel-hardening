#!/usr/bin/env bash
# Fungsi bersama untuk semua script tahap. Di-source, bukan dijalankan.
# shellcheck disable=SC2034

set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${CONFIG:-$ROOT/config/lab.env}"
WORK="$ROOT/work"
LOGDIR="$WORK/logs"
mkdir -p "$LOGDIR"

# ── Output ──────────────────────────────────────────────────────────
if [ -t 1 ]; then
  C_B=$'\033[1;34m'; C_G=$'\033[1;32m'; C_Y=$'\033[1;33m'; C_R=$'\033[1;31m'; C_0=$'\033[0m'
else
  C_B=""; C_G=""; C_Y=""; C_R=""; C_0=""
fi
log()   { printf '%s==>%s %s\n' "$C_B" "$C_0" "$*"; }
ok()    { printf '%s OK %s %s\n' "$C_G" "$C_0" "$*"; }
warn()  { printf '%sWARN%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()   { printf '%sGAGAL%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
step()  { printf '\n%s━━ %s ━━%s\n' "$C_B" "$*" "$C_0"; }
# Hanya melapor saat errexit aktif (bukan di blok set +e yang disengaja)
trap 'rc=$?; [[ $- == *e* ]] && printf "%sGAGAL%s %s baris %s: %s (rc=%s)\n" "$C_R" "$C_0" "${BASH_SOURCE[0]##*/}" "$LINENO" "$BASH_COMMAND" "$rc" >&2' ERR

# ── Config ──────────────────────────────────────────────────────────
load_config() {
  [ -f "$CONFIG" ] || die "config/lab.env belum ada. Jalankan: cp config/lab.env.example config/lab.env"
  set -a
  # shellcheck disable=SC1090
  source "$CONFIG"
  set +a
  # nilai array opsional
  if ! declare -p KIB_EXTRA_FLAGS >/dev/null 2>&1; then KIB_EXTRA_FLAGS=(); fi
  if ! declare -p NKP_EXTRA_CLUSTER_FLAGS >/dev/null 2>&1; then NKP_EXTRA_CLUSTER_FLAGS=(); fi
  if ! declare -p KOMMANDER_EXTRA_FLAGS >/dev/null 2>&1; then KOMMANDER_EXTRA_FLAGS=(); fi
  # NTP_SERVERS / SSH_ALLOWED_CIDRS boleh ditulis sebagai array (a b) atau string
  # "a b" / "a,b" — dinormalisasi ke array agar semua script membaca hal yang sama.
  local _v _d _t
  for _v in NTP_SERVERS SSH_ALLOWED_CIDRS; do
    _d=$(declare -p "$_v" 2>/dev/null || true)
    if [[ "$_d" =~ ^declare\ -[^\ ]*a ]]; then
      eval "$_v=(\${${_v}[@]+\"\${${_v}[@]}\"})"      # array (juga yang dideklarasikan tanpa isi)
    elif [ -n "$_d" ]; then
      read -r -a _t <<<"${!_v//,/ }"; eval "$_v=(\${_t[@]+\"\${_t[@]}\"})"
    else
      eval "$_v=()"
    fi
  done
  FIREWALL_DEFAULT_ZONE="${FIREWALL_DEFAULT_ZONE:-drop}"
  FIREWALL_LOG_DENIED="${FIREWALL_LOG_DENIED:-all}"
  DISABLE_IPV6="${DISABLE_IPV6:-true}"
  PASSWORD_MINLEN="${PASSWORD_MINLEN:-8}"
  LOGROTATE_WEEKS="${LOGROTATE_WEEKS:-13}"
  PAM_REMEMBER_IN_SYSTEM_AUTH="${PAM_REMEMBER_IN_SYSTEM_AUTH:-true}"
  # ekspansi "~"
  BUILD_SSH_KEY="$(expand_path "${BUILD_SSH_KEY:-~/.ssh/harden}")"
  NODE_SSH_PRIVKEY="$(expand_path "${NODE_SSH_PRIVKEY:-}")"
  ANSIBLE_VENV="$(expand_path "${ANSIBLE_VENV:-~/venv-ansible216}")"
  PC_PORT="${PC_PORT:-9440}"
  KUBECONFIG_WL="$WORK/${CLUSTER_NAME:-cluster}.conf"
}

expand_path() { local p="$1"; printf '%s' "${p/#\~/$HOME}"; }

# Gagal bila variabel kosong atau masih berisi GANTI
# Gagal bila array kosong atau ada elemen berisi GANTI
require_array() {
  local name="$1" x
  local -a items=()
  declare -p "$name" >/dev/null 2>&1 && eval "items=(\${${name}[@]+\"\${${name}[@]}\"})"
  [ ${#items[@]} -gt 0 ] || die "Isi dulu di config/lab.env: ${name}=(nilai1 nilai2)"
  for x in "${items[@]}"; do
    [[ "$x" == *GANTI* || -z "$x" ]] && die "Isi dulu di config/lab.env: ${name} (masih '$x')"
  done
  return 0
}

require_vars() {
  local miss=() v val
  for v in "$@"; do
    val="${!v:-}"
    if [ -z "$val" ] || [[ "$val" == *GANTI* ]]; then miss+=("$v"); fi
  done
  [ ${#miss[@]} -eq 0 ] || die "Isi dulu di config/lab.env: ${miss[*]}"
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Perintah '$1' tidak ditemukan di bastion. ${2:-}"
}

# Minta secret bila belum ada di environment. Tidak pernah ditulis ke disk.
ask_secret() {
  local var="$1" prompt="$2"
  if [ -z "${!var:-}" ]; then
    [ -t 0 ] || die "$var belum di-export dan tidak ada terminal untuk menanyakannya."
    read -rsp "$prompt: " "${var?}"; echo
    [ -n "${!var}" ] || die "$var kosong."
  fi
  export "${var?}"
}

confirm() {
  local a
  read -rp "$1 [y/N] " a
  [[ "$a" == "y" || "$a" == "Y" ]]
}

# Jalankan perintah, simpan output ke log, pertahankan exit code.
run_logged() {
  local name="$1"; shift
  local logf
  logf="$LOGDIR/${name}-$(date +%Y%m%d-%H%M%S).log"
  log "Log: ${logf#"$ROOT"/}"
  set +e
  "$@" 2>&1 | tee "$logf"
  local rc=${PIPESTATUS[0]}
  set -e
  LAST_LOG="$logf"
  return "$rc"
}

# ── Prism Central API v3 (hanya baca) ──────────────────────────────
pc_url() { printf 'https://%s:%s/api/nutanix/v3/%s' "$PC_ENDPOINT" "$PC_PORT" "$1"; }

pc_api() {  # pc_api METHOD PATH [JSON]
  local method="$1" path="$2" data="${3:-}"
  local args=(-sk --max-time 60 -u "${NUTANIX_USER}:${NUTANIX_PASSWORD}"
              -H 'Content-Type: application/json' -H 'Accept: application/json'
              -X "$method" -w '\n%{http_code}')
  [ -n "$data" ] && args+=(-d "$data")
  curl "${args[@]}" "$(pc_url "$path")"
}

pc_check_auth() {
  local out code
  out=$(pc_api GET users/me) || die "Prism Central ${PC_ENDPOINT}:${PC_PORT} tidak bisa dihubungi dari bastion."
  code=$(tail -n1 <<<"$out")
  case "$code" in
    200) ok "Login Prism Central sebagai ${NUTANIX_USER}" ;;
    401) die "Prism Central menolak user/password ${NUTANIX_USER} (401). Cek password; akun bisa terkunci setelah beberapa kali salah." ;;
    000) die "Prism Central ${PC_ENDPOINT}:${PC_PORT} tidak menjawab (timeout/koneksi ditolak)." ;;
    *)   die "Prism Central menjawab HTTP $code untuk users/me." ;;
  esac
}

# Cari entitas berdasarkan nama persis. Output: JSON ringkas atau kosong.
pc_find() {  # pc_find KIND(images|subnets|clusters) NAME
  local kind="$1" name="$2" singular out code
  case "$kind" in images) singular=image;; subnets) singular=subnet;; clusters) singular=cluster;; esac
  out=$(pc_api POST "${kind}/list" "{\"kind\":\"${singular}\",\"length\":500}")
  code=$(tail -n1 <<<"$out")
  [ "$code" = "200" ] || die "Gagal membaca daftar ${kind} dari Prism (HTTP $code)."
  sed '$d' <<<"$out" | python3 -c '
import json, sys
name = sys.argv[1]
d = json.load(sys.stdin)
hits = [e for e in d.get("entities", []) if (e.get("status") or e.get("spec", {})).get("name") == name]
if not hits:
    sys.exit(0)
e = hits[0]
st = e.get("status", {})
res = st.get("resources", {})
print(json.dumps({
    "count": len(hits),
    "uuid": e.get("metadata", {}).get("uuid"),
    "state": st.get("state"),
    "image_type": res.get("image_type"),
    "size_gib": round((res.get("size_bytes") or 0) / 2**30, 1),
    "created": e.get("metadata", {}).get("creation_time"),
}))
' "$name"
}

pc_require_image() {  # pc_require_image NAME [DISK_IMAGE|ISO_IMAGE]
  local name="$1" want="${2:-DISK_IMAGE}" j
  j=$(pc_find images "$name")
  [ -n "$j" ] || die "Image '$name' tidak ditemukan di Prism Central."
  python3 - "$j" "$want" "$name" <<'PY' || exit 1
import json, sys
j, want, name = json.loads(sys.argv[1]), sys.argv[2], sys.argv[3]
err = []
if j["count"] > 1: err.append(f"ada {j['count']} image bernama sama — NKP bisa memilih yang salah; hapus duplikatnya")
if j["state"] != "COMPLETE": err.append(f"state={j['state']} (harus COMPLETE)")
if j["image_type"] != want: err.append(f"tipe={j['image_type']} (harus {want})")
if err:
    print("GAGAL image '%s': %s" % (name, "; ".join(err)), file=sys.stderr); sys.exit(1)
print(f" OK  image '{name}' {j['image_type']} {j['size_gib']} GiB, dibuat {j['created']}")
PY
}

pc_require_named() {  # pc_require_named subnets|clusters NAME
  local j
  j=$(pc_find "$1" "$2")
  [ -n "$j" ] || die "${1%s} '$2' tidak ditemukan di Prism Central. Cek ejaan persis (case-sensitive)."
  ok "${1%s} '$2' ada"
}

# ── nkp ─────────────────────────────────────────────────────────────
# Pastikan semua flag yang akan dipakai dikenal versi nkp ini.
nkp_require_flags() {  # nkp_require_flags "create cluster nutanix" --flag1 --flag2 ...
  local sub="$1"; shift
  local help missing=() f
  # shellcheck disable=SC2086
  help=$(nkp $sub --help 2>&1) || die "nkp $sub --help gagal."
  for f in "$@"; do
    grep -qE -- "(^|[[:space:],])${f}([[:space:]=]|$)" <<<"$help" || missing+=("$f")
  done
  [ ${#missing[@]} -eq 0 ] || die "Versi nkp ini tidak mengenal flag: ${missing[*]}. Cek: nkp $sub --help"
}

nkp_has_flag() {  # nkp_has_flag "create cluster nutanix" --timeout
  # shellcheck disable=SC2086
  nkp $1 --help 2>&1 | grep -qE -- "(^|[[:space:],])${2}([[:space:]=]|$)"
}

# Kubeconfig cluster bootstrap (kind).
#   NKP 2.18+: file <cluster>-bootstrap.conf di folder kerja (tempat nkp dijalankan)
#   NKP lama : context *bootstrap* di ~/.kube/config
#   Override : BOOTSTRAP_KUBECONFIG=/path/file
bootstrap_kubeconfig() {
  local f
  for f in "${BOOTSTRAP_KUBECONFIG:-}" "$ROOT/${CLUSTER_NAME:-x}-bootstrap.conf" "$WORK/${CLUSTER_NAME:-x}-bootstrap.conf" "$PWD/${CLUSTER_NAME:-x}-bootstrap.conf"; do
    [ -n "$f" ] && [ -s "$f" ] && { echo "$f"; return 0; }
  done
  if KUBECONFIG="$HOME/.kube/config" kubectl config get-contexts -o name 2>/dev/null | grep -qE 'konvoy-capi-bootstrapper|bootstrap'; then
    echo "$HOME/.kube/config"
  fi
  return 0
}

bootstrap_context() {
  local kc; kc=$(bootstrap_kubeconfig)
  [ -n "$kc" ] || return 0
  if [ "$kc" = "$HOME/.kube/config" ]; then
    KUBECONFIG="$kc" kubectl config get-contexts -o name 2>/dev/null | grep -m1 -E 'konvoy-capi-bootstrapper|bootstrap' || true
  else
    KUBECONFIG="$kc" kubectl config current-context 2>/dev/null || true
  fi
}

# Bootstrap benar-benar hidup (bukan hanya file/context tersisa)
bootstrap_alive() {
  local ctx; ctx=$(bootstrap_context)
  [ -n "$ctx" ] && KUBECONFIG="$(bootstrap_kubeconfig)" kubectl --context "$ctx" --request-timeout=10s get ns kube-system >/dev/null 2>&1
}

kb() {  # kubectl ke cluster bootstrap
  local kc ctx; kc=$(bootstrap_kubeconfig); ctx=$(bootstrap_context)
  [ -n "$ctx" ] || die "Cluster bootstrap tidak ditemukan (${CLUSTER_NAME}-bootstrap.conf / context di ~/.kube/config)."
  KUBECONFIG="$kc" kubectl --context "$ctx" "$@"
}

# nkp ke bootstrap: pakai --kubeconfig bila subcommand mengenalnya, selain itu lewat env
nkp_bs() {  # nkp_bs "delete bootstrap" [args...]
  local sub="$1"; shift
  local kc; kc=$(bootstrap_kubeconfig)
  # shellcheck disable=SC2086
  if nkp_has_flag "$sub" --kubeconfig; then KUBECONFIG="$kc" nkp $sub --kubeconfig "$kc" "$@"
  else KUBECONFIG="$kc" nkp $sub "$@"; fi
}

kw() {  # kubectl ke cluster baru (workload / self-managed)
  [ -s "$KUBECONFIG_WL" ] || die "Kubeconfig $KUBECONFIG_WL belum ada."
  KUBECONFIG="$KUBECONFIG_WL" kubectl "$@"
}

# machine-id node harus unik dan = UUID VM (systemUUID). Cetak node yang bermasalah.
node_identity_problems() {  # pakai kw
  kw get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.nodeInfo.machineID}{" "}{.status.nodeInfo.systemUUID}{"\n"}{end}' 2>/dev/null \
    | awk '{u=tolower($3); gsub("-","",u); n[$2]++; name[NR]=$1; mid[NR]=$2; ok[NR]=($2==u)}
           END{for(i=1;i<=NR;i++){ if(n[mid[i]]>1) print "    " name[i] ": machine-id " mid[i] " DIPAKAI " n[mid[i]] " node";
                                    else if(!ok[i]) print "    " name[i] ": machine-id " mid[i] " != UUID VM" }}'
}

ssh_opts() {  # ssh_opts KEYFILE
  printf '%s\n' -i "$1" -o BatchMode=yes -o ConnectTimeout=10 \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
}
