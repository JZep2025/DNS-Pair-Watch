# Contributing to DNS Pair Watch

Thank you for wanting to help. DNS Pair Watch is a small project, so every bug report, idea and fix counts.

## Reporting a problem

Open an issue with the **Bug report** form. It asks for the details that are needed to find the cause: which Pi models you run, the Pi-hole and dashboard versions, and what you saw. The dashboard version is shown at the bottom of the page and in the Hardware section.

Leave your own addresses, PIN, host names and device names out of what you post. A screenshot with the addresses blurred is fine.

## Suggesting an idea

Open an issue with the **Feature request** form and describe the problem you want solved, not only the solution. Ideas that help people who run two Pi-holes side by side fit best. Things Pi-hole itself already does well are better suggested to the Pi-hole project.

## Changing the code

1. Fork the repository and make your change in `src/`.
2. Run `python3 build.py` to rebuild `install.sh`, and commit both.
3. Run the tests with `cd tests && python3 -m unittest`, and `shellcheck --severity=error install.sh src/bin/*.sh`. Test on a real Pi if you can. GitHub runs the unit tests and a full install on Ubuntu for every pull request.
4. Open a pull request that says what you changed and how you tested it.

A few rules keep the dashboard safe and simple:

* The web server runs as the unprivileged user `nobody`. Anything that needs administrator rights goes through the request files in `spool/` and a dedicated system service, never through the web server itself.
* Every action that changes a Pi needs a signed in operator or admin and is written to the audit trail, and every task that can interrupt DNS first checks that another Pi of the same site answers.
* The page has no build step and no outside libraries. It stays a single HTML file.
* Nothing leaves the Pis unless the owner switched it on: alerts, backup copies, syslog and the update check (made by the browser, not the Pi) are each opt in or limited to GitHub, and the DNS tests only ask the public resolvers a name.
* A change that touches the installer must pass the install test in `.github/workflows/install.yml`, which installs Pi-hole and DNS Pair Watch for real on a fresh machine.

## Good first issues

Issues labelled [good first issue](https://github.com/JZep2025/DNS-Pair-Watch/labels/good%20first%20issue) are small and well described, a good place to start.

## Licence

By contributing you agree that your contribution is released under the [MIT licence](LICENSE) of this project.

## Tests

Every push and pull request runs the checks in `.github/workflows/test.yml`: shellcheck on the scripts, the build, the security module and the web service end to end. Run them yourself before you open a pull request:

```bash
python3 build.py
python3 -m unittest discover -s tests -v
```

The committed `install.sh` must be exactly what `build.py` makes, so run the build and commit its output together with your change. Releases are signed with the maintainer's release key, so a pull request never needs a signature.

## Translations

Every text the dashboard shows in German, French or Italian is one line in `i18n/strings.py`: the English text, then the three translations. The Spanish texts are in `i18n/es.py` and the Greek ones in `i18n/el.py`, both keyed by the English text. Greek writes its question mark as U+037E, never as a semicolon. `{0}`, `{1}` stand for names, times and numbers and must appear in every translation. Run `python3 build.py`, which writes `src/www/i18n.js`, and `python3 -m unittest tests/test_i18n.py`. A text missing from the list simply stays in English. Technical terms are never translated, in the dashboard or the help: Dashboard, Failover, Backup, Query and Queries, Blocklist, Allowlist, Adlists, Upstream, Gravity, Regex, Token, Webhook, Heartbeat, Audit trail, Quarantine, Canary, Vulnerability scan, Threat Intelligence, Newly Registered Domains, Scopes and the link API stay in English, as do product and protocol names. Ordinary interface words such as sign in, password, settings or certificate are translated. `tests/test_i18n.py` and `tests/test_help.py` fail when a translated form of a kept term comes back. To add a language, add a file like `el.py`, the language to `build_i18n.py`, `help/build_help.py`, `src/www/help.js` and the switch in `src/www/index.html`, and a help page `help/<code>.md` with the same sections as `help/en.md`.

## The help

The manual is written in `help/en.md` and translated in `help/de.md`, `help/fr.md`, `help/it.md`, `help/es.md` and `help/el.md`. A change to one language is made in all six, with the same section ids and the same commands, which `tests/test_help.py` checks. `python3 build.py` turns them into the help pages.
