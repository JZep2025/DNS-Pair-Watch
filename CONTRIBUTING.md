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
3. Test on a real Pi if you can, or at least check the scripts with `bash -n` and the Python files with `python3 -m pyflakes`.
4. Open a pull request that says what you changed and how you tested it.

A few rules keep the dashboard safe and simple:

* The web server runs as the unprivileged user `nobody`. Anything that needs administrator rights goes through the request files in `spool/` and a dedicated system service, never through the web server itself.
* Every action that changes a Pi asks for the PIN, and every task that can interrupt DNS first checks that the other Pi answers.
* The page has no build step and no outside libraries. It stays a single HTML file.
* Nothing is sent to any outside service apart from the DNS tests the dashboard already makes.

## Good first issues

Issues labelled [good first issue](https://github.com/JZep2025/DNS-Pair-Watch/labels/good%20first%20issue) are small and well described, a good place to start.

## Licence

By contributing you agree that your contribution is released under the [MIT licence](LICENSE) of this project.
