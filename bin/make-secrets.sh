#!/usr/bin/env bash
# Membuat secrets.yml berisi hash password root dan GRUB.
# Password aslinya SIMPAN DI VAULT CUSTOMER — file ini hanya berisi hash.
set -euo pipefail
cd "$(dirname "$0")/../ansible"
umask 077
if [ -f secrets.yml ]; then
  echo "ansible/secrets.yml sudah ada — dipakai ulang. Hapus file itu kalau ingin membuat ulang."; exit 0
fi

echo ">> Password ROOT (akses darurat lewat console node)"
ROOT_HASH=$(openssl passwd -6)

echo ">> Password GRUB (untuk mengedit entri boot di console)"
MK=$(command -v grub-mkpasswd-pbkdf2 || command -v grub2-mkpasswd-pbkdf2 || true)
[ -n "$MK" ] || { echo "grub-mkpasswd-pbkdf2 tidak ada. Ubuntu: sudo apt install grub-common"; exit 1; }
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
"$MK" | tee "$tmp"
GRUB_HASH=$(grep -o 'grub\.pbkdf2\.sha512\.[^ ]*' "$tmp" | tail -1)

[[ $ROOT_HASH == \$6\$* ]]                 || { echo "Gagal membuat hash root"; exit 1; }
[[ $GRUB_HASH == grub.pbkdf2.sha512.* ]]  || { echo "Gagal membuat hash GRUB"; exit 1; }

cat > secrets.yml <<YML
---
# JANGAN di-commit. Password aslinya disimpan di vault customer.
root_password_hash: '${ROOT_HASH}'
grub_password_pbkdf2: '${GRUB_HASH}'
YML
chmod 600 secrets.yml
echo
echo "secrets.yml dibuat (mode 600)."
echo "Simpan password aslinya di vault/password manager. File ini hanya berisi hash."
