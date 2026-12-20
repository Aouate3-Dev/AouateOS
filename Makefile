.PHONY: wizard doctor e2e e2e-desktop all debs test iso vm vm-installed clean

all: debs

debs:
	packaging/build-debs.sh

test:
	tests/run-tests.sh

# Check that this machine can build the ISO (WSL 2, Debian, Ubuntu); add FIX=1 to install missing packages.
doctor:
	scripts/check-build-env.sh $(if $(FIX),--fix)

# Interactive ISO builder: asks everything (unattended answers, offline packages), then builds.
wizard:
	scripts/iso-wizard.sh

iso:
	scripts/build-iso.sh

vm:
	scripts/run-vm.sh

vm-installed:
	scripts/run-vm.sh --no-cdrom

clean:
	rm -rf build

# Unattended install in QEMU + boot + service checks (needs KVM for speed).
e2e:
	tests/qemu-e2e.sh headless

e2e-desktop:
	tests/qemu-e2e.sh desktop
