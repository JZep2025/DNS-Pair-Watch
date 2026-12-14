# Making a release

Releases are built here and signed by the maintainer on his own computer, where the private release key lives. Nothing in this repository or in GitHub Actions can sign.

1. Set `VERSION` and `DATE` at the top of `build.py`, and add the version to `CHANGELOG.md` with what changed in words a Pi-hole owner understands.
2. Run `python3 build.py`, then `cd tests && python3 -m unittest`, and `shellcheck --severity=error install.sh src/bin/*.sh`.
3. Commit and push. Wait until both GitHub workflows are green: **Tests**, and **install**, which installs Pi-hole and DNS Pair Watch on fresh Ubuntu machines (x86 and ARM) and checks lookups, allow and deny rules, tasks, the audit trail, a reinstall, keepalived failover and the uninstall.
4. Install the new `install.sh` on one real Pi of a pair, run `sudo dnspairwatch-doctor` and the failover drill, then on the other Pi. A release that has never run on a Pi is not released.
5. Sign it on the computer that holds the key:

   ```
   tools/sign-release.sh install.sh
   ```

   It refuses a file that is not a DNS Pair Watch installer and checks the new signature against the public key before it finishes.
6. On GitHub, draft a release with the tag `v` and the version (for example `v32`), paste the changelog entry, and attach `install.sh` and `install.sh.sig`. Publish.
7. Check from any machine that the published files verify:

   ```
   curl -fsSLO https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh
   curl -fsSLO https://github.com/JZep2025/DNS-Pair-Watch/releases/latest/download/install.sh.sig
   echo "dpw-release namespaces=\"dpw-release\" $(cut -d' ' -f1,2 keys/release-signing.pub)" > allowed_signers
   ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
   ```

   Every open dashboard asks GitHub for the newest release when it loads and offers the update, and the **Update dashboard** button installs it only when this check passes on the Pi.

## The apt repository

Publishing the release starts the **apt** workflow. It downloads `install.sh` and `install.sh.sig` from the release, checks the signature against `keys/release-signing.pub`, wraps exactly that file into `dnspairwatch_<version>_all.deb`, keeps that package as a download of the workflow run for 90 days (published releases are immutable, so it cannot be attached afterwards), and adds it to the signed apt repository on the `apt` branch, keeping the three newest versions. It signs the repository with the key in the repository secret `APT_SIGNING_KEY`, whose public half is `keys/dnspairwatch-archive-keyring.gpg` (fingerprint `6E89 E5BE F971 7272 274E  D12A 4296 8A32 D87F 2F7C`). Without that secret the workflow stops and says so. To run it again for an existing release, start the workflow by hand with the tag.

## If the key is lost or exposed

Make a new key pair with `ssh-keygen -t ed25519 -f ~/.ssh/dpw-release -C "DNS Pair Watch release signing key"`, put the new public key in `keys/release-signing.pub` and in `tools/sign-release.sh`, rebuild, and publish a release signed with the old key if you still have it, so existing installations accept the change. With an exposed key, say so in a security advisory and ask everyone to install the next release by hand with `sudo bash install.sh`, because their dashboards would trust a file signed by whoever holds the old key.
