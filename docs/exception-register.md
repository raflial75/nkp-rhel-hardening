# Exception Register — CIS RHEL 8 Level 2 Server pada Node Kubernetes (NKP)

| | |
|---|---|
| **Baseline** | CIS Red Hat Enterprise Linux 8 Benchmark — Level 2, Server (SSG profil cis) |
| **Sumber kontrol** | SCAP Security Guide, profil `xccdf_org.ssgproject.content_profile_cis` |
| **Ruang lingkup** | Node worker dan control plane Nutanix Kubernetes Platform |
| **Profil tailored** | `xccdf_com.helios_profile_cis_l2_nkp` |
| **Pemilik dokumen** | _(isi: nama, jabatan, tanggal)_ |
| **Disetujui oleh** | _(isi: security officer customer, tanggal)_ |

Dokumen ini mencatat kontrol CIS L2 yang **tidak diterapkan** pada node Kubernetes,
beserta alasan teknis dan kontrol pengganti. Setiap entri di sini punya pasangan
di `roles/cis_l2_baseline/defaults/main.yml`.

Prinsip yang dipakai: sebuah kontrol hanya dikecualikan bila penerapannya membuat
cluster **tidak berfungsi**, bukan sekadar merepotkan. Kontrol yang hanya menambah
kerja operasional tetap diterapkan.

---

## E-01 — IP forwarding

**Kontrol:** CIS 3.1.x — `net.ipv4.ip_forward = 0`
**Rule SSG:** `sysctl_net_ipv4_ip_forward`, `sysctl_net_ipv6_conf_all_forwarding`
**Status:** Dikecualikan

**Alasan.** Seluruh model jaringan Kubernetes bertumpu pada node yang meneruskan
paket antar pod. Dengan forwarding mati, CNI tidak dapat merutekan trafik lintas
node; pod tetap `Running` tetapi komunikasi antar service gagal total. Tidak ada
konfigurasi CNI yang bisa menggantikan ini.

**Kontrol pengganti.**

- NetworkPolicy (default-deny per namespace) membatasi trafik pada layer aplikasi
- Firewalld tetap aktif; hanya CIDR pod/service/node yang masuk zona `trusted`
- Node tidak memiliki interface publik; ingress melalui load balancer terpisah

**Risiko residual:** Rendah. Forwarding terbatas pada CIDR internal cluster.

---

## E-02 — Mount option pada /var

**Kontrol:** CIS 1.1.x — `/var` dengan `nodev,nosuid`
**Rule SSG:** `mount_option_var_noexec`, `mount_option_var_nosuid`
**Status:** Dikecualikan untuk path tertentu, diterapkan selebihnya

**Alasan.** Containerd menyimpan layer image di `/var/lib/containerd` dan kubelet
menyimpan volume pod di `/var/lib/kubelet`. Opsi `noexec` mematikan container
runtime sepenuhnya. Opsi `nosuid` merambat ke overlay mount, sehingga binary
setuid di dalam image container (`ping`, `passwd`, `sudo`) gagal dijalankan —
gejalanya muncul acak per workload dan sangat sulit didiagnosis.

**Kontrol pengganti.**

- `/var/lib/containerd` dan `/var/lib/kubelet` dibuat sebagai logical volume
  terpisah dengan opsi `defaults,nodev` — `nodev` tetap diterapkan
- `/var`, `/var/tmp`, `/var/log`, `/var/log/audit` tetap memenuhi CIS penuh
- Pod Security Admission pada level `restricted` menolak container yang meminta
  privilege escalation, menggantikan fungsi proteksi `nosuid`
- Image scanning di registry menolak image dengan binary setuid tak dikenal

**Risiko residual:** Sedang. Dimitigasi oleh PSA dan kontrol di sisi registry.

**Catatan implementasi.** Role `k8s_reassert` memeriksa opsi mount dan
**menghentikan build** bila path ini ter-mount `noexec`/`nosuid`. Ini tidak dapat
diperbaiki oleh playbook — partisi harus disiapkan di template VM sumber.

---

## E-03 — Aksi auditd saat disk penuh

**Kontrol:** CIS 4.1.2.x — `admin_space_left_action = halt`
**Rule SSG:** `auditd_data_retention_admin_space_left_action`,
`auditd_data_retention_space_left_action`, `auditd_data_retention_max_log_file_action`
**Status:** Dikecualikan

**Alasan.** Kontrol ini dirancang untuk server tunggal di mana kehilangan jejak
audit lebih buruk daripada kehilangan layanan. Pada node Kubernetes, asumsinya
terbalik: partisi audit yang penuh akan **mematikan node** — bukan degradasi,
melainkan outage. Volume audit pada node container jauh lebih tinggi daripada
server konvensional, sehingga kondisi ini bukan skenario hipotetis.

Lebih jauh, `halt` pada beberapa node sekaligus dapat memicu kehilangan kuorum
etcd dan menjatuhkan seluruh cluster.

**Kontrol pengganti.**

- `space_left_action` dan `admin_space_left_action` diubah ke `syslog`
- `max_log_file_action = rotate`, `num_logs = 5`
- Log audit dikirim ke SIEM secara real-time; kehilangan lokal tidak berarti
  kehilangan jejak
- Alert monitoring pada utilisasi partisi audit di ambang 80%
- `/var/log/audit` berada pada LV terpisah, sehingga penuhnya tidak berdampak
  ke partisi lain

**Risiko residual:** Rendah, dengan syarat pengiriman ke SIEM benar-benar aktif
dan diverifikasi. **Bila SIEM belum tersedia, exception ini tidak boleh disetujui.**

---

## E-04 — Paket nfs-utils

**Kontrol:** CIS 2.2.x — hapus paket klien NFS
**Rule SSG:** `package_nfs-utils_removed`
**Status:** Dikecualikan **hanya bila** cluster memakai penyimpanan berbasis NFS

**Alasan.** Nutanix Data Services for Kubernetes dan sebagian CSI driver
memerlukan klien NFS di node untuk mount volume.

**Kontrol pengganti.**

- Layanan `nfs-server` tetap dinonaktifkan dan di-mask; hanya sisi klien yang ada
- Trafik NFS dibatasi ke alamat storage endpoint melalui firewalld
- Mount dilakukan dengan opsi `nodev,nosuid`

**Risiko residual:** Rendah.

**Catatan.** Bila cluster hanya memakai Nutanix Volumes (iSCSI) tanpa NFS,
**hapus exception ini** dan biarkan CIS membuang paketnya.

**RHEL 8:** rule ini tidak termasuk profil CIS RHEL 8, jadi exception ini **tidak berlaku** di RHEL 8. Yang ada di RHEL 8 adalah `service_nfs_disabled` dan `service_rpcbind_disabled` (keduanya tetap diterapkan). Bila CSI memakai NFSv3, `rpcbind` diperlukan dan `service_rpcbind_disabled` harus menjadi exception tersendiri.

---

## E-05 — IPv6

**Kontrol:** CIS 3.1.x — nonaktifkan IPv6
**Rule SSG:** `sysctl_net_ipv6_conf_all_disable_ipv6`, `sysctl_net_ipv6_conf_default_disable_ipv6`
**Status:** Dikecualikan **hanya** pada cluster dual-stack

**Alasan.** Cluster dual-stack memerlukan IPv6 aktif pada node.

**Kontrol pengganti.** Kontrol IPv6 lain (redirect, router advertisement,
source routing) tetap diterapkan penuh.

**Catatan.** Pada cluster single-stack IPv4 — mayoritas deployment —
**hapus exception ini**.

**v2:** requirement customer 8d diterapkan — `DISABLE_IPV6=true` (default) menyetel
`net.ipv6.conf.{all,default}.disable_ipv6 = 1` lewat sysctl (bukan `ipv6.disable=1`
di GRUB, agar modul IPv6 tetap ada untuk komponen yang membuka socket AF_INET6).
Exception ini **tidak dipakai** di v2 kecuali cluster dual-stack.

**RHEL 8:** kedua rule ini tidak termasuk profil CIS RHEL 8, jadi exception ini **tidak berlaku** di RHEL 8.

---

## E-06 — Update otomatis (requirement 1a)

**Status:** Dikecualikan (diganti proses patching image)

**Alasan.** `dnf-automatic` atau update paket di node yang sedang berjalan dapat
mengganti kernel/containerd/kubelet di bawah cluster, dan node tidak punya akses repo.

**Kontrol pengganti.** Patching dengan rebuild image (IMAGE-A → IMAGE-B) lalu rolling
replace nodepool terjadwal. Tanggal update terakhir: `rpm -qa --last | head`.

---

## E-07 — Hostname FQDN (requirement 1d)

**Status:** Dikecualikan sebagian

**Alasan.** Hostname node = nama Machine CAPI dan menjadi nama node Kubernetes;
tidak boleh diubah manual.

**Kontrol pengganti (v2).** `nkp-node-postboot` memastikan hostname node ada di
`/etc/hosts` (resolusi lokal). FQDN via DNS/search domain.

---

## E-08 — sudo tanpa password untuk user node NKP

**Rule SSG:** `sudo_require_authentication` (fail hanya di node hasil deploy)
**Status:** Dikecualikan

**Alasan.** User operasional node (`NODE_SSH_USER`) dibuat cloud-init NKP tanpa
password (login SSH key saja) dengan `NOPASSWD`. Tanpa itu admin tidak bisa menjadi
root untuk troubleshooting. Operasi otomatis NKP tidak bergantung pada user ini.

**Kontrol pengganti.** Login hanya key; `AllowUsers`; SSH hanya dari `SSH_ALLOWED_CIDRS`
(v2, firewalld rich rule); semua sudo tercatat di `/var/log/sudo.log` (0600) dan auditd.

---

## E-09 — Password aging untuk user node NKP

**Status:** Dikecualikan untuk satu user

**Alasan.** User key-only tanpa password. Dengan `PASS_MAX_DAYS 90` password dianggap
expired setelah 90 hari → login SSH ditolak dan akun disable setelah INACTIVE.

**Kontrol pengganti (v2).** `nkp-node-postboot` menjalankan `chage -M -1 -I -1` hanya
untuk user node. Akun lain (termasuk root) mengikuti 90/1 hari.

---

## E-10 — chmod 700 /sbin/shutdown (requirement 4c)

**Status:** Diganti metode lain

**Alasan.** `/sbin/shutdown` adalah symlink ke `/usr/bin/systemctl`; chmod mengubah
permission systemctl untuk semua user.

**Kontrol pengganti (v2).** `/etc/sudoers.d/60-shutdown` — hanya `%wheel` boleh
shutdown/reboot/poweroff/halt via sudo; `ctrl-alt-del.target` di-mask; polkit default
menolak non-root.

---

## E-11 — Disk encryption TPM (requirement 10b)

**Status:** Dikecualikan di level OS

**Alasan.** LUKS di golden image = master key sama di semua node; vTPM/Clevis per node
butuh integrasi di luar NKP.

**Kontrol pengganti.** Nutanix Data-at-Rest Encryption di level cluster/storage container.
Audit tool customer akan menampilkan WARN pada 10.b.

---

## E-12 — Isi layer container & volume pod

**Rule SSG:** `audit_rules_privileged_commands`, `no_files_unowned_by_user`,
`file_permissions_ungroupowned`, `file_permissions_unauthorized_world_writable`,
`dir_perms_world_writable_sticky_bits` (fail hanya di node hasil deploy)
**Status:** Dikecualikan untuk `/var/lib/containerd` dan `/var/lib/kubelet`

**Alasan.** Rule memindai seluruh filesystem lokal termasuk layer image container dan
volume pod. File di sana milik UID/GID container, sebagian SUID/world-writable sesuai
isi image aplikasi, dan path-nya berubah setiap image di-pull.

**Kontrol pengganti.** Filesystem host di luar kedua path bersih; binary SUID host
teraudit (v2: `reports/<host>/suid-sgid.txt` bagian "TANPA audit rule" harus kosong);
image scanning di Harbor; PSA restricted; LV terpisah `nodev`.
Audit tool customer 4.e menghitung SUID di seluruh filesystem, jadi jumlahnya di node
lebih besar daripada di image.

---

## E-13 — rp_filter (Cilium)

**Rule SSG:** `sysctl_net_ipv4_conf_all_rp_filter` (fail hanya di node hasil deploy)
**Status:** Dikecualikan

**Alasan.** Cilium menyetel rp_filter tidak strict; strict memutus jaringan pod.

**Kontrol pengganti.** Sama dengan E-01.

---

## Deviasi dari CIS karena requirement customer (v2)

Bukan exception — nilai customer menang atas CIS, dicatat agar auditor CIS tidak bingung.

| Item | CIS L2 | Customer / v2 | Catatan |
|---|---|---|---|
| Panjang password minimal | 14 | **8** (`PASSWORD_MINLEN`) | Override di tailoring `var_password_pam_minlen`; rule CIS tetap PASS karena dinilai terhadap nilai tailored |
| Password history | 24 (SSG 0.1.72) | **10** | pam_pwhistory `remember=10` di system-auth & password-auth (profil authselect custom `custom/nkp-hardening`) + `/etc/security/pwhistory.conf` |
| faillock | deny 5, unlock 900 | deny 5, unlock 900, **fail_interval 1800** | |
| ClientAliveInterval | SSG default | **300**, CountMax 0 | Di OpenSSH 8.0 (RHEL 8) CountMax 0 berarti sesi idle diputus setelah 300 detik |
| hosts.allow (7e) | — | Ditulis, **tidak ditegakkan** | sshd RHEL 8 tidak dibangun dengan tcp_wrappers. Penegakan nyata: firewalld rich rule dari `SSH_ALLOWED_CIDRS` |
| Default zone firewalld (5b) | — | **drop** (`FIREWALL_DEFAULT_ZONE`) | Port K8s dibuka di zona drop; CIDR pod/service/node di zona trusted. Fallback `public` bila trafik LB/NodePort dari luar NODE_CIDR bermasalah |
| PasswordAuthentication (7c) | no | **no** | Audit tool customer memberi WARN untuk nilai `no` (logika script terbalik terhadap requirement); nilai `no` sesuai requirement "key-based only" |

---

## Kontrol yang TETAP diterapkan penuh

Dicatat di sini karena sering diasumsikan keliru sebagai tidak kompatibel:

| Kontrol | Keterangan |
|---|---|
| SELinux enforcing | Berfungsi normal dengan containerd + paket `container-selinux` |
| firewalld aktif | Diterapkan; port Kubernetes dibuka secara eksplisit per peran node |
| AIDE | Diterapkan, dengan pengecualian direktori layer container (alasan performa, bukan keamanan) |
| Partisi terpisah | Diterapkan penuh, ditambah LV khusus untuk runtime |
| Hardening SSH | Diterapkan penuh; cloud-init dikunci agar tidak menimpanya |
| auditd aktif | Diterapkan; hanya aksi disk-full yang diubah (E-03) |
| Kebijakan kata sandi | Diterapkan dengan nilai requirement customer (lihat tabel deviasi) |
| crypto-policies | Diterapkan penuh (RHEL 8: `DEFAULT`) |
| sudo wajib password | Diterapkan di image. User build yang memakai NOPASSWD dihapus total saat generalize; user node NKP lihat E-08 |
| Quota `/home` | Diterapkan; diaktifkan lewat fstab + reboot karena XFS tidak bisa mengaktifkan quota lewat remount |
| Password root | Diterapkan (role `post_baseline`). KIB mengunci root; password break-glass dipasang ulang, disimpan di vault customer |
| Password GRUB | Diterapkan (role `post_baseline`). Boot normal tidak meminta password; hanya mengedit entri boot |
| Pembatasan user SSH | Diterapkan: `AllowUsers` hanya user SSH node NKP |
| File world-writable | Diterapkan. Temuan dari KIB (`/usr/local/bin/containerd`, `ctr`) diperbaiki |
| Daemon ter-confine SELinux | Diterapkan. `containerd` dilabel ulang `container_runtime_exec_t` |

---

## Yang berada DI LUAR cakupan dokumen ini

Dokumen ini hanya mencakup **CIS RHEL 8 Benchmark** — pengerasan sistem operasi.

Pengerasan layer Kubernetes diatur oleh **CIS Kubernetes Benchmark** dan berada
di konfigurasi cluster, bukan di image: flag API server, permission file etcd,
RBAC, Pod Security Admission, NetworkPolicy, audit logging, dan enkripsi secret
saat tersimpan.

Verifikasi lapisan tersebut dengan `kube-bench run --targets node,master`.
Customer yang meminta "cluster yang hardened" hampir selalu memerlukan keduanya.

---

## Riwayat revisi

| Versi | Tanggal | Perubahan | Oleh |
|---|---|---|---|
| 1.0 | _(isi)_ | Versi awal | _(isi)_ |
| 2.0 | _(isi)_ | E-06..E-13 dari hasil deploy dev; deviasi requirement customer (v2) | _(isi)_ |
