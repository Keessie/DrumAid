#!/usr/bin/env bash
# Downloads the Bravura music font (SMuFL, SIL Open Font License) used by notation_mock.py and, later, the app's notation view.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p fonts
curl -fL -o fonts/Bravura.otf https://github.com/steinbergmedia/bravura/raw/master/redist/otf/Bravura.otf
curl -fL -o fonts/OFL.txt https://github.com/steinbergmedia/bravura/raw/master/redist/OFL.txt || echo "(license text: see https://github.com/steinbergmedia/bravura)"
echo "Bravura downloaded to tools/fonts/"
