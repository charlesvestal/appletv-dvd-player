#!/usr/bin/env bash
# Generates test DVD ISO fixtures for E2E tests.
# Requires: ffmpeg, dvdauthor, mkisofs/genisoimage (install via Homebrew)
set -euo pipefail

FIXTURE_DIR="Packages/DVDPlaybackCore/Tests/Fixtures"
mkdir -p "$FIXTURE_DIR"

echo "Checking dependencies..."
for cmd in ffmpeg dvdauthor mkisofs; do
    if ! command -v "$cmd" &>/dev/null; then
        echo "WARNING: $cmd not found. Install with: brew install $cmd"
        echo "Skipping fixture generation."
        exit 0
    fi
done

if [ ! -f "$FIXTURE_DIR/sample_menu.iso" ]; then
    echo "Generating sample_menu.iso..."
    TMPDIR=$(mktemp -d)
    trap "rm -rf $TMPDIR" EXIT

    # Create 5 seconds of NTSC color bars
    ffmpeg -y -f lavfi -i "smptebars=duration=5:size=720x480:rate=29.97" \
           -target ntsc-dvd "$TMPDIR/title.mpg" 2>/dev/null

    # Create dvdauthor XML
    cat > "$TMPDIR/dvd.xml" <<XML
<dvdauthor dest="$TMPDIR/dvd">
  <vmgm>
    <menus>
      <pgc>
        <vob file="$TMPDIR/title.mpg"/>
        <button>jump title 1;</button>
      </pgc>
    </menus>
  </vmgm>
  <titleset>
    <titles>
      <pgc>
        <vob file="$TMPDIR/title.mpg"/>
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XML

    dvdauthor -o "$TMPDIR/dvd" -x "$TMPDIR/dvd.xml"
    mkisofs -dvd-video -o "$FIXTURE_DIR/sample_menu.iso" "$TMPDIR/dvd"
    echo "Created sample_menu.iso"
fi

echo "Fixtures ready in $FIXTURE_DIR"
