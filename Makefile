SHELL := /bin/bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c

ROOT    := $(abspath .)
CONFIG  := $(ROOT)/config/lab.env
VENV    := $(shell bash -c 'source $(CONFIG) 2>/dev/null; v=$${ANSIBLE_VENV:-~/venv-ansible216}; echo $${v/#\~/$$HOME}')
AP_BIN  := $(VENV)/bin/ansible-playbook
A_BIN   := $(VENV)/bin/ansible
# Baseline CIS mencabut NOPASSWD sudo di tengah jalan → Ansible selalu
# meminta password sudo user build (BECOME password).
BECOME  ?= --ask-become-pass
SECRETS  = $(if $(wildcard ansible/secrets.yml),-e @secrets.yml,)
STAMP    = $(shell date +%Y%m%d-%H%M%S)
define AP
	cd ansible && ANSIBLE_LOG_PATH=$(ROOT)/work/logs/ansible-$(1)-$(STAMP).log \
	  $(AP_BIN) --limit image_build $(BECOME) $(SECRETS) $(2)
endef

.PHONY: help doctor ks-iso base-check image-a build-vm-userdata build-vm-check \
        secrets ping tailoring list-rules harden resume scan generalize image-b-check \
        cluster cluster-wait pivot validate validate-audit kommander kommander-config cleanup-cluster package

help:
	@cat <<'EOF'
	nkp-hardening-rhel v1.0 — urutan lengkap (lihat README.md):

	  make doctor              cek bastion + config/lab.env
	  ── Tahap 0 ── base image
	  make ks-iso              bangun work/ks.iso (kickstart, label OEMDRV)
	  make base-check          cek BASE_IMAGE_NAME di Prism
	  ── Tahap 1 ── IMAGE-A
	  make image-a             nkp create image nutanix (KIB)
	  ── Tahap 2 ── VM build
	  make build-vm-userdata   cloud-init user harden → work/harden-cloud-init.yaml
	  make build-vm-check      cek VM build + tulis inventory Ansible
	  ── Tahap 3 ── hardening
	  make secrets             hash password root break-glass + GRUB (sekali)
	  make tailoring           tailoring + playbook CIS L2 (dibuat di VM build)
	  make harden              preflight → CIS L2 → k8s_reassert → post_baseline → scan
	  make resume              ulang dari k8s_reassert (baseline sudah selesai)
	  make scan                scan ulang saja
	  ── Tahap 4 ── IMAGE-B
	  make generalize          DESTRUKTIF: hapus user build, relabel, shutdown
	  make image-b-check       cek IMAGE_B_NAME di Prism
	  ── Tahap 5–7 ── cluster
	  make cluster             nkp create cluster + tunggu node Ready
	  make cluster-wait        tunggu/cek ulang status cluster (aman diulang)
	  make pivot               capi-components → move → delete bootstrap
	  make validate            hardening node, jaringan pod, CSI, scan OpenSCAP + audit customer
	  make validate PART=x     satu bagian: nodes|net|pvc|scan|audit
	  make validate-audit      audit tool customer saja (laporan terpisah dari OpenSCAP)
	  ── Tahap 8 ── Kommander
	  make kommander-config    (opsional) template installer → work/kommander.yaml
	  make kommander           gate (self-managed, CSI, uji PVC) → nkp install kommander
	  make cleanup-cluster     hapus cluster (+ bootstrap) untuk redeploy
	EOF

doctor:
	@bash bin/doctor.sh

ks-iso:
	@bash bin/00-ks-iso.sh

base-check:
	@bash bin/01-image-a.sh base-check

image-a:
	@bash bin/01-image-a.sh build

build-vm-userdata:
	@bash bin/02-build-vm.sh userdata

build-vm-check:
	@bash bin/02-build-vm.sh check

ansible/inventory/hosts.yml:
	@echo "ERROR: jalankan 'make build-vm-check' dulu (menulis inventory)." >&2; exit 1

ansible/generated/cis-hardening.yml:
	@echo "ERROR: jalankan 'make tailoring' dulu." >&2; exit 1

ansible/secrets.yml:
	@echo "ERROR: jalankan 'make secrets' dulu." >&2; exit 1

secrets:
	@bash bin/make-secrets.sh

ping: ansible/inventory/hosts.yml
	cd ansible && $(A_BIN) image_build -m ansible.builtin.ping -e ansible_become=false

tailoring: ansible/inventory/hosts.yml
	$(call AP,tailoring,tailoring.yml)

list-rules: ansible/inventory/hosts.yml
	mkdir -p ansible/reports
	$(call AP,list-rules,list-rules.yml)

harden: ansible/inventory/hosts.yml ansible/generated/cis-hardening.yml ansible/secrets.yml
	$(call AP,harden,site.yml)

resume: ansible/inventory/hosts.yml ansible/generated/cis-hardening.yml ansible/secrets.yml
	$(call AP,resume,site.yml --tags reassert,scan)

scan: ansible/inventory/hosts.yml ansible/generated/cis-hardening.yml
	$(call AP,scan,site.yml --tags scan)

generalize: ansible/inventory/hosts.yml ansible/secrets.yml
	@read -rp "VM build akan di-generalize dan DIMATIKAN; user build dihapus. Lanjut? [y/N] " a
	[[ "$$a" == "y" || "$$a" == "Y" ]] || { echo "batal."; exit 0; }
	$(call AP,generalize,generalize.yml)

image-b-check:
	@bash bin/04-image-b.sh

cluster:
	@bash bin/05-cluster.sh create

cluster-wait:
	@bash bin/05-cluster.sh wait

pivot:
	@bash bin/06-pivot.sh

validate:
	@bash bin/07-validate.sh $(PART)

validate-audit:
	@bash bin/07-validate.sh audit

kommander:
	@bash bin/08-kommander.sh

kommander-config:
	@bash bin/08-kommander.sh config

cleanup-cluster:
	@bash bin/99-cleanup.sh $(NAME)

package:
	@d=$$(basename "$$PWD"); cd .. && tar --exclude="$$d/work/*" --exclude="$$d/config/lab.env" \
	  --exclude="$$d/ansible/secrets.yml" --exclude="$$d/ansible/reports" \
	  --exclude="$$d/ansible/generated/*.yml" --exclude="$$d/ansible/generated/*.xml" \
	  --exclude="$$d/ansible/inventory/hosts.yml" --exclude="$$d/ansible/group_vars/all/10-lab.yml" \
	  -czf "$$d.tar.gz" "$$d" && echo "../$$d.tar.gz"
