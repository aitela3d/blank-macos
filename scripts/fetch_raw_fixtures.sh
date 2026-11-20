#!/bin/bash
# Downloads the RAW test samples (CC0 / public domain, https://raw.pixls.us) into TestFixtures/raw
# and verifies them against TestFixtures/raw/SHA256SUMS. Used by tests only; never bundled in the app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIR="$ROOT/TestFixtures/raw"
BASE="https://raw.pixls.us/data"
mkdir -p "$DIR"
while IFS='|' read -r name path; do
  [[ -z "$name" ]] && continue
  if [[ ! -f "$DIR/$name" ]]; then
    echo "Downloading $name"
    url="$BASE/$path"
    [[ "$path" == https://* ]] && url="$path"
    curl -sSfL --retry 3 --max-time 600 -o "$DIR/$name.part" "$url"
    mv "$DIR/$name.part" "$DIR/$name"
  fi
done <<'LIST'
Canon EOS 350D.CR2|Canon/EOS%20350D/IMG_1707.CR2
Canon EOS M50.CR3|Canon/EOS%20M50/Canon_EOS_M50_CRAW_ISO_100_nocrop_nodual.CR3
Nikon D40.NEF|Nikon/D40/DSC_1842.NEF
Sony DSLR-A100.ARW|Sony/DSLR-A100/_DSC0258.ARW
Leica M8.DNG|Leica/M8/L1030132.DNG
Fujifilm X-T2.RAF|https://raw.pixls.us/getfile.php/865/nice/Fujifilm%20-%20X-T2%20-%2014bit%2014bit%20compressed%20(3:2).RAF
Olympus E-M10 Mark III.ORF|https://raw.pixls.us/getfile.php/1787/nice/Olympus%20-%20E-M10%20Mark%20III%20-%2016bit%20(4:3).ORF
Panasonic DC-G9.RW2|https://raw.pixls.us/getfile.php/2348/nice/Panasonic%20-%20DC-G9%20-%204:3.RW2
LIST
if [[ -f "$DIR/SHA256SUMS" ]]; then
  (cd "$DIR" && shasum -a 256 -c SHA256SUMS)
else
  (cd "$DIR" && shasum -a 256 *.CR2 *.CR3 *.NEF *.ARW *.DNG *.RAF *.ORF *.RW2 > SHA256SUMS)
  echo "Pinned checksums written to $DIR/SHA256SUMS"
fi
