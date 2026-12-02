# nkp-hardening-rhel v1.0.1

Pipeline image node NKP berbasis **RHEL 8.10** dengan hardening **CIS Level 2 Server**
plus **requirement hardening customer (bagian 1–10)**, sampai cluster NKP
self-managed dan Kommander:

```
base image (kickstart) → IMAGE-A (KIB) → hardening + scan → IMAGE-B (generalize)
  → nkp create cluster → pivot (self-managed) → validasi → Kommander
```

Terverifikasi di lab: NKP 2.18, Kubernetes 1.35.2, Cilium, Nutanix CSI 3.7.
Hasil cluster terakhir (v1.0, audit tool versi lama): **0 FAIL** di semua node (94%),
dan `make validate` lulus semua cek. v1.0.1 menyesuaikan image dengan audit tool
**Rev09** (lihat CHANGELOG); hasil Rev09 perlu dikonfirmasi ulang di lab.

## Cara pakai singkat

```bash
cp config/lab.env.example config/lab.env
vim config/lab.env                      # satu-satunya file yang diisi
read -rsp 'Prism: ' NUTANIX_PASSWORD; echo; export NUTANIX_PASSWORD
read -rsp 'Harbor: ' REGISTRY_MIRROR_PASSWORD; echo; export REGISTRY_MIRROR_PASSWORD
make doctor                             # harus: semua cek lulus
make help                               # daftar tahap
```

| Tahap | Target | Hasil |
|---|---|---|
| 0 | `make ks-iso`, (Prism), `make base-check` | base image |
| 1 | `make image-a` | IMAGE-A |
| 2 | `make build-vm-userdata`, (Prism), `make build-vm-check` | VM build + inventory |
| 3 | `make secrets`, `make tailoring`, `make harden` | `ansible/reports/<host>/`: OpenSCAP + audit customer |
| 4 | `make generalize`, (Prism), `make image-b-check` | IMAGE-B |
| 5 | `make cluster` (`make cluster-wait` bila terputus) | cluster Ready |
| 6 | `make pivot` | cluster self-managed |
| 7 | `make validate` / `make validate-audit` | bukti hardening, jaringan, CSI, scan node, audit customer |
| 8 | `make kommander` | gate + uji PVC → `nkp install kommander` |
| — | `make cleanup-cluster [NAME=...]` | hapus cluster untuk redeploy |

## Yang diisi di `config/lab.env`

Lingkungan: Prism Central, cluster PE, subnet, image, VIP, rentang LB, Harbor,
user/key SSH node. Requirement customer:

| Variabel | Req. | Keterangan |
|---|---|---|
| `NTP_SERVERS=(...)` | 1e | Server NTP customer; `pool`/`server` lain dihapus |
| `SSH_ALLOWED_CIDRS=(...)` | 7d/7e | Satu-satunya sumber SSH (firewalld rich rule). **IP bastion wajib termasuk** — doctor & preflight menolak bila tidak |
| `FIREWALL_DEFAULT_ZONE` | 5b | Default `drop` (fallback `public` bila trafik LB dari luar NODE_CIDR terblokir) |
| `FIREWALL_LOG_DENIED` | 5d | Default `all` |
| `DISABLE_IPV6` | 8d | Default `true` (sysctl) |
| `PASSWORD_MINLEN` | 2a | Default `8` |
| `LOGROTATE_WEEKS` | 9b | Default `13` (±90 hari) |
| `KOMMANDER_EXTRA_FLAGS` | — | Air-gapped: `(--airgapped)` |

Array boleh ditulis `(a b)`, `"a b"`, atau `"a,b"`. Nilai requirement lain (umur
password 90/1, remember 10, faillock 5/900/1800, ClientAliveInterval 300, log 0600,
sudo log, audit rules, AIDE harian, akun sistem nologin) adalah default di
`ansible/group_vars/all/00-defaults.yml`.

**Akun Prism Central** (`NUTANIX_USER`) dipakai KIB, CAPX, dan CSI. Akun ini harus
bisa melihat VM lewat API v4; `make doctor` mengeceknya. Akun dengan role terbatas
membuat CSI crash `VM_NOT_FOUND`.

## Laporan kepatuhan (terpisah)

| Alat | Image (Tahap 3) | Node (Tahap 7) |
|---|---|---|
| OpenSCAP, profil tailored CIS L2 | `ansible/reports/<host>/report.html`, `arf.xml`, `fails.txt` | `work/validate/<node>/` + perbandingan fail image vs node |
| Audit tool customer `audit/rhel_hardening_audit.sh` (Rev09, tidak diubah) | `ansible/reports/<host>/customer-audit.html/.txt` | `work/validate/<node>/customer-audit.html/.txt` |
| Rincian SUID/SGID (4e) | `ansible/reports/<host>/suid-sgid.txt` | `work/validate/<node>/suid-sgid.txt` (host vs container, host tanpa audit rule = 0) |

Hasil audit customer yang **diharapkan** di node (semua punya penjelasan di
`docs/exception-register.md`):

| Baris | Status | Sebab |
|---|---|---|
| 4.e SUID/SGID | WARN | Script menghitung isi image container (E-12). Host: 21 binary standar RHEL, semuanya teraudit |
| 7.c PasswordAuthentication | WARN | Script menandai `no` sebagai WARN; `no` = key-based only sesuai requirement |
| 10.b TPM | WARN | E-11 — enkripsi di level Nutanix DARE (kecuali vTPM AHV diaktifkan) |
| 1.e Time sync | WARN | Hanya bila NTP customer tidak terjangkau dari segmen node |

Rev09 membaca rule audit yang **ter-load** (`auditctl -l`): 6.b butuh key `shadow_audit` +
`passwd_audit`, 6.c `privileged-actions`, 6.d string `modules`. Image v1.0.1 memasang
key itu, memverifikasinya saat build, dan `make validate` mengeceknya di setiap node.

## Pengaman yang lahir dari uji lapangan

- **Identitas node.** machine-id golden image yang terbawa ke node membuat CSI
  attach volume ke VM KIB (disk tidak pernah muncul di node) atau crash
  `VM_NOT_FOUND`. `nkp-machine-id-guard.service` menyamakan machine-id dengan
  UUID VM sebelum kubelet start; generalize memverifikasi identitas bersih; gate
  machine-id unik di `cluster-wait`, `pivot`, `validate`, `kommander`.
- **NKP 2.18.** Bootstrap = file `<cluster>-bootstrap.conf`; cluster di namespace
  `kommander`; `nkp move` memakai `--from-kubeconfig --namespace` dan menunggu
  CRD `NKPCluster` di tujuan; cleanup melepas objek paused sisa move gagal.
- **Kommander** hanya dipasang setelah uji PVC nyata lulus; error Git server
  (`object not found`) diberi diagnosis.
- **SSH tidak terkunci.** IP bastion dicek terhadap `SSH_ALLOWED_CIDRS` sebelum
  zona `drop` aktif.
- **Harbor.** Gagal DNS/koneksi/login dibedakan dengan pesan yang jelas.

## Prinsip

- **Satu config.** Inventory dan variabel Ansible dibuat otomatis dari `config/lab.env`.
- **Gate sebelum aksi.** Setiap target mengecek prasyaratnya dan berhenti dengan
  pesan yang menyebut perbaikannya.
- **Aman diulang.** `cluster`, `cluster-wait`, `pivot`, `validate`, `kommander`
  melanjutkan dari langkah yang sudah selesai.
- **Password tidak ditulis ke disk** kecuali hash (`ansible/secrets.yml`,
  `work/harden-cloud-init.yaml`, mode 600).
- **Log** setiap langkah di `work/logs/`.

## Struktur

```
config/lab.env.example        template config
bin/                          script per tahap (dipanggil Makefile lewat bash)
ks/ks.cfg.tmpl                kickstart base image (+ nkp-base-verify)
ansible/                      pipeline hardening
  roles/preflight             gate VM build (layout, swap, SSH bastion)
  roles/cis_l2_baseline       tailoring + remediasi OpenSCAP CIS L2
  roles/k8s_reassert          prasyarat Kubernetes, firewalld, IPv6
  roles/post_baseline         root/GRUB password, quota, perbaikan scan
  roles/customer_req          requirement customer bagian 1–10
  roles/node_identity         machine-id per VM
  roles/compliance_scan       OpenSCAP + audit customer + SUID/SGID
  roles/image_generalize      bersihkan identitas, shutdown
audit/rhel_hardening_audit.sh audit tool customer Rev09 (tidak diubah)
docs/exception-register.md    E-01..E-13 + deviasi CIS karena requirement customer
work/                         output lokal (ks.iso, kubeconfig, log, validasi)
```

## Prasyarat bastion

`python3`, `curl`, `openssl`, `ssh`, `xorriso`, `grub-common`, `nkp` (2.18),
`kubectl`, docker/podman, DNS yang me-resolve Harbor, dan venv ansible-core 2.16:

```bash
python3 -m venv ~/venv-ansible216
~/venv-ansible216/bin/pip install 'ansible>=9,<10'
# ANSIBLE_VENV di config/lab.env menunjuk ke venv ini
```

Opsional: `pip install pykickstart` agar `make ks-iso` memvalidasi kickstart.
