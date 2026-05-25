# mac-migrate

One-liner Windows → Mac M1 setup for personal projects.

## Usage

On the Mac (Terminal.app):

    bash <(curl -fsSL https://raw.githubusercontent.com/dpgrdy/mac-migrate/master/go.sh)

Three interactive prompts during the run:

1. GitHub OAuth in browser (gh auth login)
2. age decrypt password (the one set when packing on Windows)
3. su do password (for /etc/hosts entry — script will ask via the OS prompt)

The whole thing is one shot — no copy-paste between steps.
