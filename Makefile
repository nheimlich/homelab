.PHONY: all check clean setup generate bootstrap reset shutdown upgrade rebuild smoke-test help generate-manifests kubescape
.DEFAULT_GOAL := help

all: check clean setup generate bootstrap clean

help:
	# check: Validate all tools are installed
	# clean: Clean up all generated files
	# setup: Setup the environment
	# generate: Generate config patches (Talos)
	# bootstrap: Bootstrap a Talos cluster
	# reset: Reset Talos nodes
	# rebuild: Reset, discover DHCP IPs, generate, bootstrap, and smoke-test
	# smoke-test: Verify nodes, ArgoCD, WIF/ESO, Ceph, and HTTPS endpoints
	# shutdown: Shutdown Talos nodes
	# upgrade: Check available upgrades in current minor track (BUMP=1 for latest overall)
	# generate-manifests: Generate K8s manifests for all environments
	# kubescape: Run a Kubescape cluster scan (framework full)

check:
	@./scripts/common.sh check

clean:
	@./scripts/common.sh clean

generate:
	@./clusters/homelab/provision/generate.sh

setup:
	@./clusters/homelab/provision/setup.sh

bootstrap:
	@./clusters/homelab/provision/bootstrap.sh

reset:
	@./clusters/homelab/provision/reset.sh

rebuild:
	@./clusters/homelab/provision/rebuild.sh

smoke-test:
	@./clusters/homelab/provision/smoke-test.sh

shutdown:
	@talosctl shutdown -n 10.0.0.111,10.0.0.112,10.0.0.113 -e 10.0.0.115 --context k8s.nhlabs.local --wait=false --force

upgrade:
	@BUMP=$(BUMP) ./clusters/homelab/provision/upgrade.sh

generate-manifests:
	@./scripts/generate-manifests --all -f

kubescape:
	@kubescape scan framework AllControls
