# AouateOS updater

Brings an already-installed AouateOS machine up to the latest fixes without
reinstalling. You only need this folder, not the whole repository:

```
git clone --depth 1 --filter=blob:none --sparse https://github.com/Aouate3-Dev/AouateOS.git
cd AouateOS
git sparse-checkout set updater
sudo ./updater/update.sh
```

To update again later, `git pull` in that folder and run it again.

What it does: downloads the repository, builds the AouateOS packages from
it, takes a restore point, and installs the packages that machine already has.
Settings you changed under `/etc` are kept. It needs the network, and first
boot must have finished.

Options: `--ref NAME` (another branch, tag or commit), `--build-only` (build
the packages into `./aouateos-debs` and stop).
