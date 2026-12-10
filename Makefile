.PHONY: all debs test iso vm vm-installed clean

all: debs

debs:
	packaging/build-debs.sh

test:
	tests/run-tests.sh

iso:
	scripts/build-iso.sh

vm:
	scripts/run-vm.sh

vm-installed:
	scripts/run-vm.sh --no-cdrom

clean:
	rm -rf build
