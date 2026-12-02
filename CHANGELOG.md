# CHANGELOG — nkp-hardening-rhel

## v1.0.1 — penyesuaian audit tool customer Rev09

Audit tool customer diperbarui ke **Rev09**. Perubahan yang berdampak ke image:

- **6.b/6.c/6.d** kini dicek dari rule yang ter-load (`auditctl -l`), bukan dari nama file
  di `/etc/audit/rules.d/`. 6.d mencari string `modules`; rule v1.0 memakai key
  `system-events` sehingga 6.d akan FAIL.
  - `system-events.rules`: rule modul kernel memakai key `modules`, ditambah watch
    `insmod`/`rmmod`/`modprobe` sesuai contoh di pesan audit tool. Watch `grub.cfg` tetap
    key `system-events`.
  - Watch `grub.cfg` hanya dipasang untuk path yang ada (BIOS / UEFI): path yang tidak ada
    membuat `augenrules` berhenti dan rule sesudahnya tidak ter-load.
  - Setelah rule ditulis: handler dimuat saat itu juga, lalu key diverifikasi dengan
    `auditctl -l`. Bila rule sudah immutable (`-e 2`) dan key baru belum ter-load, VM
    build di-reboot (dengan cek boot order seperti di preflight), lalu diverifikasi ulang.
    Build berhenti bila key tetap belum ter-load.
- `make validate` / `validate-audit`: cek baru per node — key `shadow_audit`,
  `passwd_audit`, `privileged-actions`, `modules` harus ter-load.
- `audit/rhel_hardening_audit.sh` diganti ke Rev09 (tidak diubah). Perubahan Rev09 lain
  tidak memerlukan perubahan image: 1.c telnet dipisah (server FAIL, client INFO),
  7.d menerima hosts.allow / rich rule firewalld / AllowUsers@IP (selain itu INFO),
  9.b cukup `/etc/logrotate.conf`.
- Hasil yang diharapkan di node dengan Rev09: 0 FAIL; WARN tetap 4.e, 7.c, 10.b.

Belum dikonfirmasi di lab: build ulang IMAGE-B dan `make validate` dengan v1.0.1.

## v1.0.0 — rilis pertama (gabungan dev, dev-v2, dev3)

Isi = dev3 yang sudah dideploy end-to-end, dengan nama default netral (`-v1`).

- Hardening CIS L2 Server (OpenSCAP tailored) + requirement customer bagian 1–10.
- Dua laporan terpisah: OpenSCAP dan audit tool customer, plus rincian SUID/SGID.
- Identitas node per VM (`nkp-machine-id-guard`), verifikasi generalize, gate machine-id.
- Dukungan NKP 2.18 (bootstrap file, namespace `kommander`, CRD `NKPCluster`).
- Tahap Kommander dengan uji PVC.
- Makefile memanggil script lewat `bash` (tidak bergantung permission executable).
- Pesan jelas untuk kegagalan DNS/koneksi/login Harbor.
- `make validate-audit` menyimpan rincian SUID/SGID per node; gagal bila ada binary SUID host tanpa audit rule.

Riwayat pengembangan di bawah.

---

## dev3 — perbaikan dari deploy dev2

### Identitas node (penyebab CSI salah VM)
- Temuan: ketiga node dev2 memakai machine-id VM KIB (`32c78367…`). CSI 3.x memakai
  machine-id untuk mencari VM node → di PC .138 VG di-attach ke VM KIB (attach "sukses",
  disk tidak muncul di node), di PC .196 CSI crash `VM_NOT_FOUND`.
- Role baru `node_identity`: `nkp-machine-id-guard.service` (sebelum cloud-init, containerd,
  kubelet) menyamakan `/etc/machine-id` dengan UUID VM bila berbeda. Dites ordering-nya
  dengan `systemd-analyze verify`.
- Generalize: verifikasi akhir (machine-id kosong, dbus symlink, host key, /var/lib/cloud,
  guard enabled) — build berhenti bila gagal; machine-id dikosongkan lagi tepat sebelum shutdown.
- Gate machine-id unik = UUID VM di `make cluster-wait`, `pivot`, `validate`, `kommander`.

### Prism Central
- `make doctor`: akun harus bisa membaca VM lewat API v4 (CSI 3.x); RBAC terbatas terdeteksi
  sebelum cluster dibuat.

### Tahap 8 — Kommander
- `make kommander`: gate self-managed, StorageClass default, CSI Running, PVC Bound, uji PVC
  nyata (pod + volume), lalu `nkp install kommander` (`KOMMANDER_EXTRA_FLAGS`, `KOMMANDER_CONFIG`).
  Error `object not found` (Git server Kommander) diberi diagnosis.
- `make kommander-config`: template installer.

### Lain-lain
- Nama default: `rn-rhel-harden-dev3`, `...-cis-dev3`, `rn-nkp-rhel-dev3`.
- Termasuk semua perbaikan dev-v2 sesudah rilis: array config (lib.sh), akun sistem nologin (2g),
  dukungan bootstrap NKP 2.18.

---

# Riwayat dev-v2 dan dev

## v2 — requirement customer bagian 1–10 + audit tool customer

Basis: paket dev yang sudah berhasil dideploy (cluster rn-nkp-rhel-dev). Semua
perubahan v2 ada di role baru `customer_req` (dijalankan setelah `post_baseline`),
tailoring, `k8s_reassert` (firewall/IPv6), preflight, dan validasi.

### Konfigurasi
- Input baru di `config/lab.env`: `NTP_SERVERS`, `SSH_ALLOWED_CIDRS` (wajib),
  `FIREWALL_DEFAULT_ZONE`, `FIREWALL_LOG_DENIED`, `DISABLE_IPV6`, `PASSWORD_MINLEN`,
  `LOGROTATE_WEEKS`, `PAM_REMEMBER_IN_SYSTEM_AUTH`.
- `make doctor` + preflight: IP bastion wajib berada di `SSH_ALLOWED_CIDRS`/`NODE_CIDR`
  (mencegah Ansible terkunci setelah firewall zona drop aktif).

### Tailoring OpenSCAP
- Nilai var mengikuti requirement: max/min age 90/1, minlen 8, remember 10,
  faillock deny 5 / unlock 900 / fail_interval 1800, ClientAliveInterval 300 / CountMax 0,
  server NTP customer.
- Rule tambahan (select): faillock interval, credit d/u/l/o, permission /var/log/audit,
  logrotate aktif, chronyd enabled, disable Ctrl-Alt-Del, IPv6 disable (bila `DISABLE_IPV6`).
- Validasi ID terhadap datastream: rule/var yang tidak ada di versi SSG node → warning + dilewati
  (hanya rule unselect yang hilang yang menghentikan build).

### Role customer_req (per bagian requirement)
- 1e chrony hanya ke `NTP_SERVERS`; 1g user node masuk `wheel` (postboot).
- 2 login.defs 90/1 + `chage` akun ber-password yang sudah ada; pwquality minlen/credit/minclass;
  pam_pwhistory `remember=10` di system-auth & password-auth lewat profil authselect custom
  `custom/nkp-hardening` (dites `su` sebelum dipakai; otomatis revert bila gagal).
- 2g akun sistem (UID < UID_MIN, selain root) memakai `/sbin/nologin` — termasuk bawaan RHEL
  `sync`, `shutdown`, `halt` yang ditandai FAIL oleh audit tool customer.
- 3 faillock deny/unlock_time/fail_interval.
- 4 guest dikunci; shutdown hanya `%wheel` via sudo (`/etc/sudoers.d/60-shutdown`);
  Ctrl-Alt-Del di-mask; `Defaults logfile="/var/log/sudo.log"` (0600).
- 5 default zone `drop`, `log-denied all`, SSH hanya dari `SSH_ALLOWED_CIDRS` (rich rule),
  service ssh dihapus dari zona.
- 6 audit rules object-access / privilege-use / system-events; audit.log 0600.
- 7 PasswordAuthentication no, PubkeyAuthentication yes, PermitRootLogin no,
  ClientAliveInterval 300 / CountMax 0 (tulis sebelum blok `Match`, validasi `sshd -t`);
  `/etc/hosts.allow` sebagai dokumentasi (tidak ditegakkan di RHEL 8).
- 8d IPv6 dimatikan via sysctl.
- 9 rsyslog `$FileCreateMode 0600`, log existing di-chmod 600, logrotate 13 minggu
  + rotasi sudo.log.
- 1f AIDE cek harian `/etc/cron.d/aide`.
- `nkp-node-postboot.service` (oneshot, setelah cloud-final): sinkron hostname ke `/etc/hosts`,
  user node ke `wheel`, `chage -M -1 -I -1` untuk user node (E-09), chmod dotfile home.

### Scan — dua laporan terpisah
- OpenSCAP tetap: `reports/<host>/report.html`, `arf.xml`, `fails.txt`.
- Audit tool customer (`audit/rhel_hardening_audit.sh`, tidak diubah):
  `reports/<host>/customer-audit.html` + `.txt`, dijalankan di akhir `make harden`/`make scan`.
- `reports/<host>/suid-sgid.txt`: SUID/SGID host, jumlah di path container, dan binary SUID
  host tanpa audit rule (harus kosong).
- `make validate` menjalankan audit customer di setiap node →
  `work/validate/<node>/customer-audit.html`; `make validate-audit` untuk bagian ini saja.
- `make validate` bagian nodes menambah cek nilai requirement (login.defs, pwquality, remember,
  faillock, zona, log-denied, IPv6, chrony, ClientAlive, wheel, aging user node, /etc/hosts,
  /var/log/secure 600, postboot aktif).

### NKP 2.18
- Bootstrap dikenali dari file `<cluster>-bootstrap.conf` di folder kerja (NKP 2.18), selain context
  di `~/.kube/config` (NKP lama). Override: `BOOTSTRAP_KUBECONFIG=/path`.
- `make cluster-wait`/`pivot`/`cleanup-cluster` memakai kubeconfig bootstrap itu; cluster di namespace
  `kommander` didukung (`nkp move --from-kubeconfig --namespace`).
- Pivot berhenti bila CRD `clusters.nkp.nutanix.com` belum ada di cluster tujuan (move NKPCluster gagal).
- Cleanup melepas objek `paused` sisa move yang gagal sebelum `nkp delete cluster`.

### Perbaikan dari run dev
- Generalize menghapus `/var/tmp/.ansible*`, `/tmp/.ansible*`, `/var/db/sudo/lectured/<build user>`.
- `/etc/skel` 0640.
- Validasi scan memakai `grep -Fvx` (bukan `comm`).
- Deteksi `NODE_SSH_PRIVKEY` yang menunjuk ke `.pub`.

### Trade-off yang perlu diketahui
- Profil authselect custom: `authselect current` menampilkan `custom/nkp-hardening`, bukan `sssd`.
- Root ikut aging 90 hari — simpan password break-glass dan perbarui berkala.
- Zona `drop`: bila trafik LoadBalancer/NodePort dari luar `NODE_CIDR` terblokir, set
  `FIREWALL_DEFAULT_ZONE=public` atau tambahkan port/source-nya.
- minlen 8 di bawah CIS (14) karena requirement customer — dicatat di exception register.

---

## dev — dibanding v6

Semua perubahan berasal dari error atau temuan nyata pada percobaan sebelumnya.

### Alur & tooling
- Config tunggal `config/lab.env`; inventory + `group_vars/all/10-lab.yml` dibuat otomatis.
- Script per tahap dengan gate: `make doctor`, `base-check`, `build-vm-check`, `image-b-check`,
  `cluster`, `cluster-wait`, `pivot`, `validate`, `cleanup-cluster`.
- `make ks-iso` membangun ISO OEMDRV + validasi `ksvalidator -v RHEL8` + cek label.
- Kickstart memasang `nkp-base-verify`: satu perintah di console untuk verifikasi layout lalu seal
  (menggantikan daftar perintah manual generalize base image).
- Log setiap langkah di `work/logs/`, termasuk log Ansible per target.

### Hardening (ansible/)
- `node_role: all` (default): satu image untuk control plane + worker, port kedua peran dibuka.
  Sebelumnya hanya ada `worker` | `controlplane`, padahal satu image dipakai untuk kedua peran.
- `cni_plugin: cilium` (default). Sebelumnya `calico` → port Calico terbuka padahal CNI Cilium.
- Preflight: gate IMAGE-A (kubelet ada), layout mount terpisah, tanpa swap — gagal di menit
  pertama, bukan setelah baseline 30 menit.
- k8s_reassert: bukti firewalld runtime = permanent untuk source trusted (kasus 6443 terblokir).
- Generalize: `/.autorelabel` diganti `fixfiles -F restore` saat build, sebelum host key dihapus.
  Node baru tidak lagi relabel + reboot tambahan saat provisioning.
- Scan: daftar rule fail disimpan ke `reports/<host>/fails.txt`.
- Interpreter Python target diambil dari facts (RHEL 8 tidak selalu punya `/usr/bin/python3`).
- `ansible.cfg`: `UserKnownHostsFile=/dev/null` — VM build dibuat ulang dengan IP yang sama.
- `make secrets` idempoten (memakai ulang secrets.yml yang ada).

### Cluster
- Tanpa `--self-managed`; pivot manual dengan pemeriksaan di tiap langkah
  (capi-components → tunggu Available → move → verifikasi Machine → Ready → delete bootstrap).
- Semua flag `nkp` dicek terhadap `--help` versi terpasang sebelum dijalankan.
- `--ssh-public-key-file` diturunkan otomatis dari private key (kasus .pem diberikan langsung).
- Nama IMAGE-B wajib memuat versi Kubernetes (preflight NutanixVMImageKubernetesVersion).
- Timeout CLI tidak lagi berarti gagal: script tetap menunggu status Machine/Node.
- `KUBECONFIG` di-unset dan context bootstrap dipilih eksplisit saat move.
