#!/usr/bin/env bash
# Tahap 0 — bangun work/ks.iso (label OEMDRV) berisi kickstart base image.
source "$(dirname "$0")/lib.sh"
load_config
require_vars KS_TIMEZONE BASE_IMAGE_NAME
need_cmd openssl
need_cmd python3

step "Tahap 0 — ISO kickstart"
out="$WORK/ks"; mkdir -p "$out"

log "Password root base image (hanya untuk login console saat verifikasi)"
while :; do
  read -rsp "  password root: " p1; echo
  read -rsp "  ulangi       : " p2; echo
  [ -n "$p1" ] && [ "$p1" = "$p2" ] && break
  warn "kosong atau tidak sama, ulangi"
done
ROOT_HASH=$(openssl passwd -6 -stdin <<<"$p1"); unset p1 p2
[[ "$ROOT_HASH" == \$6\$* ]] || die "gagal membuat hash password"

python3 - "$ROOT/ks/ks.cfg.tmpl" "$out/ks.cfg" "$ROOT_HASH" "$KS_TIMEZONE" <<'PY'
import sys
src, dst, h, tz = sys.argv[1:5]
t = open(src).read().replace("__ROOT_HASH__", h).replace("__TIMEZONE__", tz)
assert "__ROOT_HASH__" not in t and "__TIMEZONE__" not in t, "placeholder tersisa"
open(dst, "w").write(t)
PY
chmod 600 "$out/ks.cfg"
ok "kickstart: work/ks/ks.cfg"

if command -v ksvalidator >/dev/null; then
  ksvalidator -v RHEL8 "$out/ks.cfg" && ok "ksvalidator RHEL8 lulus" || die "ksvalidator menolak ks.cfg"
else
  warn "ksvalidator tidak ada (pip install pykickstart) — validasi sintaks dilewati"
fi

iso="$WORK/ks.iso"; rm -f "$iso"
stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
cp "$out/ks.cfg" "$stage/ks.cfg"
if command -v xorriso >/dev/null; then
  xorriso -as mkisofs -V OEMDRV -J -r -o "$iso" "$stage" 2>/dev/null
elif command -v genisoimage >/dev/null; then
  genisoimage -quiet -V OEMDRV -J -r -o "$iso" "$stage"
elif command -v mkisofs >/dev/null; then
  mkisofs -quiet -V OEMDRV -J -r -o "$iso" "$stage"
else
  die "butuh xorriso / genisoimage / mkisofs (Ubuntu: sudo apt install -y xorriso)"
fi

# Label volume ISO9660 ada di offset 32808, 32 byte
label=$(dd if="$iso" bs=1 skip=32808 count=32 status=none | tr -d ' \0')
[ "$label" = "OEMDRV" ] || die "label ISO '$label', harus OEMDRV"
ok "work/ks.iso berlabel OEMDRV ($(du -h "$iso" | cut -f1))"

cat <<EOF

Langkah berikutnya (Prism):
  1. Upload work/ks.iso sebagai image tipe ISO, mis. nama: ks-oemdrv-dev
  2. Create VM "${BASE_IMAGE_NAME}-vm": UEFI, 4 vCPU, 8 GiB, disk baru 200 GiB (scsi.0),
     CD-ROM #1 = DVD RHEL 8.10, CD-ROM #2 = ks-oemdrv-dev, NIC = ${SUBNET_BUILD:-subnet build}
  3. Power on → Launch Console → di menu GRUB tekan 'e', tambahkan di akhir baris linuxefi:
        inst.ks=hd:LABEL=OEMDRV:/ks.cfg inst.text
     lalu Ctrl-X (bukan Esc). Instalasi berjalan sendiri dan VM mati di akhir.
  4. Lepas KEDUA CD-ROM, power on, login root di console, jalankan:
        unset HISTFILE; nkp-base-verify --seal
  5. Setelah VM mati: Images → Add Image → sumber VM Disk → VM di atas, disk scsi.0
     Nama: ${BASE_IMAGE_NAME}
  6. make base-check
EOF
