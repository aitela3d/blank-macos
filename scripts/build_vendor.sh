#!/bin/bash
# Builds/fetches every bundled tool into Vendor/Tools (committed to git) and
# vendors ZIPFoundation source into Vendor/ZIPFoundation.
#
# Every download is verified against a pinned SHA-256. Every Mach-O is checked
# with `otool -L`: only /usr/lib and /System/Library are allowed.
#
# Usage: scripts/build_vendor.sh [all|perl|perl-copy|perl-clean|exiftool|ffmpeg|zipfoundation|licenses|verify]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/Vendor/.work"
DL="$WORK/downloads"
OUT="$ROOT/Vendor/Tools"
JOBS="$(sysctl -n hw.ncpu)"
MACOS_MIN="26.0"

PERL_VER="5.44.0"
PERL_URL="https://www.cpan.org/src/5.0/perl-$PERL_VER.tar.gz"
PERL_SHA="3b855066b92491cb40e86affb1ca57d1a388aa43e51b91c7806a32c2f65f96c3"

ARCHIVE_ZIP_VER="1.68"
ARCHIVE_ZIP_URL="https://cpan.metacpan.org/authors/id/P/PH/PHRED/Archive-Zip-$ARCHIVE_ZIP_VER.tar.gz"
ARCHIVE_ZIP_SHA="984e185d785baf6129c6e75f8eb44411745ac00bf6122fb1c8e822a3861ec650"

EXIFTOOL_VER="13.64"
# Official download link from exiftool.org (hosted on SourceForge); checksum from exiftool.org/checksums.txt
EXIFTOOL_URL="https://sourceforge.net/projects/exiftool/files/Image-ExifTool-$EXIFTOOL_VER.tar.gz/download"
EXIFTOOL_SHA="dcb9f6be1f6705ee826a92d1522e3fec1d0b3749cdc061b03c46873d5fe204fc"

FFMPEG_VER="9.0.2"
FFMPEG_BASE="https://ffmpeg.martin-riedl.de/download/macos/arm64/1789931890_9.0.2"
FFMPEG_SHA="c8ed4c4e6978a03c485edbfe4e0a5dc2380f8a30bba5150531b31b094492d924"
FFPROBE_SHA="fcbe839537485eaee7a7a8bc5cbc0f90d53617e80943e8a5b2e31cb851197ea6"

ZIPF_VER="0.9.20"
ZIPF_URL="https://codeload.github.com/weichsel/ZIPFoundation/tar.gz/refs/tags/$ZIPF_VER"
ZIPF_SHA="3ddad93f81480d141f15d9b8bdc276a21c5242446c179672c2e787799a423b5e"

GPL3_URL="https://www.gnu.org/licenses/gpl-3.0.txt"
GPL3_SHA="3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986"

# Note: Xcode 27 ships the macOS 27 SDK while this Mac runs macOS 26. Perl's Configure links
# against the SDK and would enable pipe2()/dup3() (macOS 27+ only) -> NULL call at runtime.
# They are disabled explicitly and any other unguarded newer API fails the build.

# Clean build environment: no Homebrew, no user overrides.
CLEAN_ENV=(env -i "HOME=$HOME" "PATH=/usr/bin:/bin:/usr/sbin:/sbin" "LANG=en_US.UTF-8" "TMPDIR=${TMPDIR:-/tmp}")

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

fetch() { # url file sha
  local url="$1" file="$DL/$2" sha="$3"
  mkdir -p "$DL"
  if [[ ! -f "$file" ]]; then
    log "Downloading $2"
    curl -sSfL --retry 3 --max-time 600 -o "$file.part" "$url"
    mv "$file.part" "$file"
  fi
  local got
  got="$(shasum -a 256 "$file" | awk '{print $1}')"
  [[ "$got" == "$sha" ]] || { rm -f "$file"; die "checksum mismatch for $2: $got"; }
}

check_macho_deps() { # file
  local f="$1" bad
  bad="$(otool -L "$f" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/Library/)' || true)"
  [[ -z "$bad" ]] || die "$f links non-system libraries: $bad"
}

is_macho() { file -b "$1" | grep -q 'Mach-O'; }

build_perl() {
  fetch "$PERL_URL" "perl-$PERL_VER.tar.gz" "$PERL_SHA"
  fetch "$ARCHIVE_ZIP_URL" "Archive-Zip-$ARCHIVE_ZIP_VER.tar.gz" "$ARCHIVE_ZIP_SHA"
  local src="$WORK/perl-$PERL_VER" prefix="$WORK/perl-install"
  rm -rf "$src" "$prefix"
  tar -xzf "$DL/perl-$PERL_VER.tar.gz" -C "$WORK"
  log "Configuring Perl $PERL_VER (relocatable)"
  (cd "$src" && "${CLEAN_ENV[@]}" sh Configure -des \
      -Dprefix="$prefix" \
      -Duserelocatableinc \
      -Dman1dir=none -Dman3dir=none \
      -Dcc=clang \
      -Accflags="-mmacosx-version-min=$MACOS_MIN" \
      -Aldflags="-mmacosx-version-min=$MACOS_MIN" \
      -Alddlflags="-mmacosx-version-min=$MACOS_MIN" \
      -Dlocincpth=' ' -Dloclibpth=' ' \
      -Dnoextensions='DB_File GDBM_File NDBM_File ODBM_File' \
      -Ud_pipe2 -Ud_dup3 \
      -Accflags='-Werror=unguarded-availability-new' \
      -Uinstallusrbinperl > "$WORK/perl-configure.log" 2>&1) || die "Configure failed, see $WORK/perl-configure.log"
  log "Building Perl"
  (cd "$src" && "${CLEAN_ENV[@]}" make -j"$JOBS" NAMESPACEFLAGS= > "$WORK/perl-make.log" 2>&1) || die "make failed, see $WORK/perl-make.log"
  log "Testing Perl (log: $WORK/perl-test.log)"
  if (cd "$src" && "${CLEAN_ENV[@]}" TEST_JOBS="$JOBS" make test_harness NAMESPACEFLAGS= > "$WORK/perl-test.log" 2>&1); then
    echo "Perl test suite: PASS"
  else
    echo "WARNING: Perl test suite reported failures:"; grep -E '^(Failed|Result:|Files=)' "$WORK/perl-test.log" | tail -20 || true
  fi
  (cd "$src" && "${CLEAN_ENV[@]}" make install NAMESPACEFLAGS= > "$WORK/perl-install.log" 2>&1) || die "make install failed"

  log "Installing Archive::Zip $ARCHIVE_ZIP_VER (pure Perl, lets exiftool read DOCX/EPUB)"
  rm -rf "$WORK/Archive-Zip-$ARCHIVE_ZIP_VER"
  tar -xzf "$DL/Archive-Zip-$ARCHIVE_ZIP_VER.tar.gz" -C "$WORK"
  (cd "$WORK/Archive-Zip-$ARCHIVE_ZIP_VER" && "${CLEAN_ENV[@]}" "$prefix/bin/perl" Makefile.PL INSTALLDIRS=perl > /dev/null \
     && "${CLEAN_ENV[@]}" make > /dev/null && "${CLEAN_ENV[@]}" make test > "$WORK/archive-zip-test.log" 2>&1 \
     && "${CLEAN_ENV[@]}" make install > /dev/null) || die "Archive::Zip install failed"

  install_perl_bundle
}

# Copies the built Perl (with Archive::Zip) from the work dir into Vendor/Tools/perl.
install_perl_bundle() {
  local prefix="$WORK/perl-install"
  [[ -x "$prefix/bin/perl" ]] || die "build Perl first"
  log "Copying Perl into Vendor/Tools/perl"
  rm -rf "$OUT/perl"
  mkdir -p "$OUT"
  # -L: dereference symlinks so the bundle has plain files only.
  cp -RL "$prefix" "$OUT/perl"
  rm -rf "$OUT/perl/man" "$OUT/perl/share/man"
  # Ad-hoc sign every Mach-O (arm64 requires a valid signature to run).
  while IFS= read -r -d '' f; do
    if is_macho "$f"; then codesign -s - -f "$f" 2>/dev/null; check_macho_deps "$f"; fi
  done < <(find "$OUT/perl" -type f \( -perm -u+x -o -name '*.bundle' \) -print0)
  clean_perl
  mkdir -p "$OUT/licenses"
  install -m 644 "$WORK/perl-$PERL_VER/Artistic" "$OUT/licenses/perl-Artistic.txt"
  install -m 644 "$WORK/perl-$PERL_VER/Copying" "$OUT/licenses/perl-Copying.txt"
  install -m 644 "$WORK/Archive-Zip-$ARCHIVE_ZIP_VER/README.md" "$OUT/licenses/Archive-Zip-README.txt"
}

# Blank only starts bin/perl. The other scripts, the C headers and the install logs are not used and name the
# folder where Perl was built, and with it the user of this Mac. Safe to run again on a clean copy.
clean_perl() {
  local arch="$OUT/perl/lib/$PERL_VER/darwin-2level"
  log "Removing parts of Perl that Blank does not use"
  find "$OUT/perl/bin" -type f ! -name perl -delete
  rm -rf "$arch/CORE"
  find "$OUT/perl" -type f \( -name .packlist -o -name perllocal.pod \) -delete
  LC_ALL=C sed -i '' -E "s#/[^' ]*/Vendor/\.work/perl-install#/perl#g" "$arch/Config_heavy.pl"
  if grep -rlaF -e "$HOME/" "$OUT"; then die "paths of this Mac are left in the files above"; fi
}

build_exiftool() {
  fetch "$EXIFTOOL_URL" "Image-ExifTool-$EXIFTOOL_VER.tar.gz" "$EXIFTOOL_SHA"
  local src="$WORK/Image-ExifTool-$EXIFTOOL_VER"
  rm -rf "$src"
  tar -xzf "$DL/Image-ExifTool-$EXIFTOOL_VER.tar.gz" -C "$WORK"
  [[ -x "$OUT/perl/bin/perl" ]] || die "build Perl first"
  log "Running exiftool's own test suite with the bundled Perl"
  if (cd "$src" && "${CLEAN_ENV[@]}" "$OUT/perl/bin/perl" Makefile.PL > /dev/null && "${CLEAN_ENV[@]}" make test > "$WORK/exiftool-test.log" 2>&1); then
    echo "exiftool test suite: PASS"
  else
    echo "WARNING: exiftool tests reported failures:"; grep -E 'Failed|Result' "$WORK/exiftool-test.log" | tail -20 || true
  fi
  rm -rf "$OUT/exiftool"
  mkdir -p "$OUT/exiftool" "$OUT/licenses"
  cp "$src/exiftool" "$OUT/exiftool/exiftool"
  cp -R "$src/lib" "$OUT/exiftool/lib"
  chmod 755 "$OUT/exiftool/exiftool"
  install -m 644 "$src/README" "$OUT/licenses/exiftool-README.txt"
}

build_ffmpeg() {
  fetch "$FFMPEG_BASE/ffmpeg.zip" "ffmpeg-$FFMPEG_VER.zip" "$FFMPEG_SHA"
  fetch "$FFMPEG_BASE/ffprobe.zip" "ffprobe-$FFMPEG_VER.zip" "$FFPROBE_SHA"
  fetch "$GPL3_URL" "gpl-3.0.txt" "$GPL3_SHA"
  local tmp="$WORK/ffmpeg-unzip"
  rm -rf "$tmp" "$OUT/ffmpeg"
  mkdir -p "$tmp" "$OUT/ffmpeg" "$OUT/licenses"
  ditto -x -k "$DL/ffmpeg-$FFMPEG_VER.zip" "$tmp"
  ditto -x -k "$DL/ffprobe-$FFMPEG_VER.zip" "$tmp"
  for b in ffmpeg ffprobe; do
    [[ -f "$tmp/$b" ]] || die "$b missing in zip"
    file -b "$tmp/$b" | grep -q 'Mach-O 64-bit executable arm64' || die "$b is not an arm64 executable"
    check_macho_deps "$tmp/$b"
    codesign --verify "$tmp/$b" || die "$b signature invalid"
    cp "$tmp/$b" "$OUT/ffmpeg/$b"
    chmod 755 "$OUT/ffmpeg/$b"
    xattr -c "$OUT/ffmpeg/$b"
  done
  install -m 644 "$DL/gpl-3.0.txt" "$OUT/licenses/ffmpeg-GPLv3.txt"
  curl -sSfL --max-time 60 "$FFMPEG_BASE/versions.txt" -o "$OUT/licenses/ffmpeg-build-info.txt" \
    || "$OUT/ffmpeg/ffmpeg" -hide_banner -version > "$OUT/licenses/ffmpeg-build-info.txt"
}

vendor_zipfoundation() {
  fetch "$ZIPF_URL" "ZIPFoundation-$ZIPF_VER.tar.gz" "$ZIPF_SHA"
  local src="$WORK/ZIPFoundation-$ZIPF_VER" dst="$ROOT/Vendor/ZIPFoundation"
  rm -rf "$src" "$dst"
  tar -xzf "$DL/ZIPFoundation-$ZIPF_VER.tar.gz" -C "$WORK"
  mkdir -p "$dst"
  cp -R "$src/Sources" "$dst/Sources"
  cp "$src/LICENSE" "$dst/LICENSE"
  # Library-only manifest (upstream manifest also declares test targets we do not vendor).
  cat > "$dst/Package.swift" <<'SWIFT'
// swift-tools-version:6.0
// Vendored ZIPFoundation 0.9.20 (MIT), sources unchanged. See LICENSE.
import PackageDescription

let package = Package(
    name: "ZIPFoundation",
    platforms: [.macOS("26.0")],
    products: [.library(name: "ZIPFoundation", targets: ["ZIPFoundation"])],
    targets: [.target(name: "ZIPFoundation")],
    swiftLanguageModes: [.v5]
)
SWIFT
  mkdir -p "$OUT/licenses"
  install -m 644 "$src/LICENSE" "$OUT/licenses/ZIPFoundation-LICENSE.txt"
}

write_manifest() {
  cat > "$OUT/licenses/README.txt" <<EOF
Bundled third-party components (all run locally, no network access):

  Perl $PERL_VER        built from $PERL_URL (relocatable, -Duserelocatableinc)
                        License: GPL v1+ or Artistic (perl-Copying.txt, perl-Artistic.txt)
  Archive::Zip $ARCHIVE_ZIP_VER  $ARCHIVE_ZIP_URL — License: same as Perl
  ExifTool $EXIFTOOL_VER     $EXIFTOOL_URL — by Phil Harvey, License: same as Perl (exiftool-README.txt)
  FFmpeg $FFMPEG_VER       static arm64 build from https://ffmpeg.martin-riedl.de
                        License: GPL v3 (ffmpeg-GPLv3.txt); libraries in ffmpeg-build-info.txt
                        Source: https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VER.tar.xz,
                        build script with all libraries: https://git.martin-riedl.de/ffmpeg/build-script
  ZIPFoundation $ZIPF_VER (compiled into the app) — MIT (ZIPFoundation-LICENSE.txt)
EOF
}

verify_all() {
  log "Verifying bundled tools"
  local perl="$OUT/perl/bin/perl"
  "${CLEAN_ENV[@]}" "$perl" -e 'print "perl $^V ok\n"; for (@INC) { die "absolute build path in \@INC: $_\n" if m{/\.work/}; }'
  "${CLEAN_ENV[@]}" "$perl" -MArchive::Zip -e 'print "Archive::Zip $Archive::Zip::VERSION ok\n"'
  echo "exiftool $("${CLEAN_ENV[@]}" "$perl" "$OUT/exiftool/exiftool" -ver)"
  "$OUT/ffmpeg/ffmpeg" -hide_banner -version | head -1
  "$OUT/ffmpeg/ffprobe" -hide_banner -version | head -1
  local n=0
  while IFS= read -r -d '' f; do
    if is_macho "$f"; then check_macho_deps "$f"; codesign --verify "$f" || die "bad signature: $f"; n=$((n+1)); fi
  done < <(find "$OUT" -type f \( -perm -u+x -o -name '*.bundle' \) -print0)
  echo "Mach-O files checked: $n (system libraries only, signatures valid)"
  # Relocation check: copy perl elsewhere and run it.
  local reloc="$WORK/reloc-test"
  rm -rf "$reloc"; mkdir -p "$reloc"; cp -R "$OUT/perl" "$reloc/p e r l"
  "${CLEAN_ENV[@]}" "$reloc/p e r l/bin/perl" -MPOSIX -MEncode -MCompress::Zlib -e 'print "relocated perl ok: $INC[0]\n"'
  rm -rf "$reloc"
  du -sh "$OUT"/* | sed 's/^/  /'
}

step="${1:-all}"
case "$step" in
  perl) build_perl ;;
  perl-copy) install_perl_bundle ;;
  exiftool) build_exiftool ;;
  perl-clean) clean_perl; verify_all ;;
  ffmpeg) build_ffmpeg ;;
  zipfoundation) vendor_zipfoundation ;;
  licenses) write_manifest ;;
  verify) verify_all ;;
  all) vendor_zipfoundation; build_ffmpeg; build_perl; build_exiftool; write_manifest; verify_all ;;
  *) die "unknown step: $step" ;;
esac
log "Done: $step"
