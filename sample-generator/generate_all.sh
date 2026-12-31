#!/usr/bin/env bash
set -euo pipefail

# DVD Test Disc Generator
# Generates 13 synthetic DVD-Video disc images for testing DVD player implementations.
# Requirements: ffmpeg, dvdauthor, spumux

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT_BASE="${OUTPUT_BASE:-$SCRIPT_DIR/output}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log()  { echo -e "${GREEN}[OK]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
err()  { echo -e "${RED}[ERR]${NC} $1" >&2; }

# Check dependencies
for cmd in ffmpeg dvdauthor spumux; do
  if ! command -v "$cmd" &>/dev/null; then
    err "Missing required tool: $cmd"
    exit 1
  fi
done

# Set default video format so dvdauthor doesn't complain about empty vmgm
export VIDEO_FORMAT=NTSC

# Generate a test clip: gen_clip <output.mpg> <color> <duration> <freq> <format>
# format: ntsc (default) or pal
gen_clip() {
  local out="$1" color="${2:-blue}" dur="${3:-8}" freq="${4:-1000}" fmt="${5:-ntsc}"
  local size rate target
  if [ "$fmt" = "pal" ]; then
    size="720x576"; rate="25"; target="pal-dvd"
  else
    size="720x480"; rate="29.97"; target="ntsc-dvd"
  fi
  ffmpeg -y -f lavfi -i "color=c=${color}:size=${size}:rate=${rate}" \
         -f lavfi -i "sine=frequency=${freq}:sample_rate=48000" \
         -t "$dur" -c:v mpeg2video -b:v 4000k \
         -c:a ac3 -b:a 192k -ar 48000 \
         -aspect 4:3 -target "$target" \
         "$out" 2>/dev/null
}

# Verify a disc: verify_disc <disc_dir>
verify_disc() {
  local disc_dir="$1"
  echo "  --- Verification ---"
  if [ -f "$disc_dir/VIDEO_TS/VIDEO_TS.IFO" ]; then
    local probe_out
    probe_out=$(ffprobe "$disc_dir/VIDEO_TS/VIDEO_TS.IFO" 2>&1 || true)
    echo "$probe_out" | head -5 | sed 's/^/  /'
  fi
  if [ -f "$disc_dir/VIDEO_TS/VTS_01_1.VOB" ]; then
    local vob_out
    vob_out=$(ffprobe "$disc_dir/VIDEO_TS/VTS_01_1.VOB" 2>&1 || true)
    echo "$vob_out" | grep -E "Stream|Duration" | sed 's/^/  /' || true
  fi
  echo "  Files:"
  ls -la "$disc_dir/VIDEO_TS/" | sed 's/^/    /'
}

########################################################################
# DISC 1: Minimal single-title, no menu
########################################################################
build_disc_01() {
  echo ""
  echo "============================================"
  echo "  Disc 1: minimal_single_title"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_01_minimal_single_title"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/title.mpg" blue 8

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/title.mpg" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 01 complete"
}

########################################################################
# DISC 2: VMG menu with button jumping to title
########################################################################
build_disc_02() {
  echo ""
  echo "============================================"
  echo "  Disc 2: vmg_menu_button"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_02_vmg_menu_button"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/menu.mpg" green 5
  gen_clip "$tmp_dir/title.mpg" blue 8

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm>
    <menus>
      <pgc>
        <vob file="$tmp_dir/menu.mpg" pause="inf" />
        <button> jump title 1; </button>
      </pgc>
    </menus>
  </vmgm>
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/title.mpg" />
        <post> call vmgm menu 1; </post>
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 02 complete"
}

########################################################################
# DISC 3: Multi-chapter title
########################################################################
build_disc_03() {
  echo ""
  echo "============================================"
  echo "  Disc 3: multi_chapter"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_03_multi_chapter"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/title.mpg" red 9

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/title.mpg" chapters="0,3,6" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 03 complete"
}

########################################################################
# DISC 4: Multiple audio tracks
########################################################################
build_disc_04() {
  echo ""
  echo "============================================"
  echo "  Disc 4: multi_audio"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_04_multi_audio"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  # Generate video-only
  ffmpeg -y -f lavfi -i "color=c=yellow:size=720x480:rate=29.97" \
         -t 8 -c:v mpeg2video -b:v 4000k -aspect 4:3 \
         "$tmp_dir/video.m2v" 2>/dev/null

  # Generate 3 audio tracks at different frequencies
  for freq_info in "440:audio1" "880:audio2" "1760:audio3"; do
    IFS=: read -r freq name <<< "$freq_info"
    ffmpeg -y -f lavfi -i "sine=frequency=${freq}:sample_rate=48000" \
           -t 8 -c:a ac3 -b:a 192k \
           "$tmp_dir/${name}.ac3" 2>/dev/null
  done

  # Mux video + 3 audio tracks into one MPEG-PS
  ffmpeg -y -i "$tmp_dir/video.m2v" \
         -i "$tmp_dir/audio1.ac3" \
         -i "$tmp_dir/audio2.ac3" \
         -i "$tmp_dir/audio3.ac3" \
         -map 0:v -map 1:a -map 2:a -map 3:a \
         -c copy -target ntsc-dvd \
         "$tmp_dir/title.mpg" 2>/dev/null

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <audio lang="en" />
      <audio lang="fr" />
      <audio lang="de" />
      <pgc>
        <vob file="$tmp_dir/title.mpg" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 04 complete"
}

########################################################################
# DISC 5: Subtitle/subpicture streams
########################################################################
build_disc_05() {
  echo ""
  echo "============================================"
  echo "  Disc 5: subtitles"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_05_subtitles"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/title_nosub.mpg" blue 8

  # Create subtitle PNG (simple colored rectangle)
  ffmpeg -y -f lavfi -i "color=c=white:size=720x80" \
         -frames:v 1 "$tmp_dir/sub.png" 2>/dev/null

  # Create spumux XML for 2 subtitle streams
  cat > "$tmp_dir/subs_en.xml" <<XMLEOF
<subpictures>
  <stream>
    <spu start="00:00:01.00" end="00:00:06.00"
         image="$tmp_dir/sub.png"
         xoffset="0" yoffset="400"
         transparent="000000" />
  </stream>
</subpictures>
XMLEOF

  cat > "$tmp_dir/subs_fr.xml" <<XMLEOF
<subpictures>
  <stream>
    <spu start="00:00:02.00" end="00:00:07.00"
         image="$tmp_dir/sub.png"
         xoffset="0" yoffset="380"
         transparent="000000" />
  </stream>
</subpictures>
XMLEOF

  # Mux subtitles into VOB stream
  spumux -s 0 "$tmp_dir/subs_en.xml" < "$tmp_dir/title_nosub.mpg" > "$tmp_dir/title_sub1.mpg" 2>/dev/null || {
    warn "spumux stream 0 had issues, trying without"
    cp "$tmp_dir/title_nosub.mpg" "$tmp_dir/title_sub1.mpg"
  }
  spumux -s 1 "$tmp_dir/subs_fr.xml" < "$tmp_dir/title_sub1.mpg" > "$tmp_dir/title.mpg" 2>/dev/null || {
    warn "spumux stream 1 had issues, using stream 0 only"
    cp "$tmp_dir/title_sub1.mpg" "$tmp_dir/title.mpg"
  }

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <subpicture lang="en" />
      <subpicture lang="fr" />
      <pgc>
        <vob file="$tmp_dir/title.mpg" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 05 complete"
}

########################################################################
# DISC 6: Multiple titles in one titleset
########################################################################
build_disc_06() {
  echo ""
  echo "============================================"
  echo "  Disc 6: multi_title"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_06_multi_title"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/title1.mpg" red 6
  gen_clip "$tmp_dir/title2.mpg" green 6
  gen_clip "$tmp_dir/title3.mpg" blue 6

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/title1.mpg" />
      </pgc>
      <pgc>
        <vob file="$tmp_dir/title2.mpg" />
      </pgc>
      <pgc>
        <vob file="$tmp_dir/title3.mpg" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 06 complete"
}

########################################################################
# DISC 7: Multiple titlesets
########################################################################
build_disc_07() {
  echo ""
  echo "============================================"
  echo "  Disc 7: multi_titleset"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_07_multi_titleset"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/vts1.mpg" red 6
  gen_clip "$tmp_dir/vts2.mpg" green 6
  gen_clip "$tmp_dir/vts3.mpg" yellow 6

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/vts1.mpg" />
      </pgc>
    </titles>
  </titleset>
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/vts2.mpg" />
      </pgc>
    </titles>
  </titleset>
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/vts3.mpg" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 07 complete"
}

########################################################################
# DISC 8: Pre/post PGC commands
########################################################################
build_disc_08() {
  echo ""
  echo "============================================"
  echo "  Disc 8: pre_post_commands"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_08_pre_post_commands"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/menu.mpg" green 5
  gen_clip "$tmp_dir/title.mpg" blue 8

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm>
    <menus>
      <pgc>
        <vob file="$tmp_dir/menu.mpg" pause="inf" />
        <button> jump title 1; </button>
      </pgc>
    </menus>
  </vmgm>
  <titleset>
    <titles>
      <pgc>
        <pre> g0 = 1; </pre>
        <vob file="$tmp_dir/title.mpg" />
        <post> if (g0 eq 1) call vmgm menu 1; </post>
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 08 complete"
}

########################################################################
# DISC 9: GPRM conditional branch
########################################################################
build_disc_09() {
  echo ""
  echo "============================================"
  echo "  Disc 9: gprm_conditional"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_09_gprm_conditional"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/menu.mpg" green 5
  gen_clip "$tmp_dir/title1.mpg" red 6
  gen_clip "$tmp_dir/title2.mpg" blue 6

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm>
    <menus>
      <pgc>
        <vob file="$tmp_dir/menu.mpg" pause="inf" />
        <button> jump title 1; </button>
      </pgc>
    </menus>
  </vmgm>
  <titleset>
    <titles>
      <pgc>
        <pre> g0 = 42; </pre>
        <vob file="$tmp_dir/title1.mpg" />
        <post> jump title 2; </post>
      </pgc>
      <pgc>
        <pre> if (g0 eq 42) call vmgm menu 1; </pre>
        <vob file="$tmp_dir/title2.mpg" />
        <post> call vmgm menu 1; </post>
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 09 complete"
}

########################################################################
# DISC 10: Multi-angle VOB (interleaved with post-processing)
########################################################################
build_disc_10() {
  echo ""
  echo "============================================"
  echo "  Disc 10: multi_angle (interleaved)"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_10_multi_angle"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  # Generate angle clips with fixed GOP size and CBR for synchronized VOBUs
  for angle_info in "blue:440:angle1" "red:880:angle2" "green:1760:angle3"; do
    IFS=: read -r color freq name <<< "$angle_info"
    ffmpeg -y -f lavfi -i "color=c=${color}:size=720x480:rate=29.97" \
           -f lavfi -i "sine=frequency=${freq}:sample_rate=48000" \
           -t 6 -c:v mpeg2video -g 15 -bf 2 \
           -b:v 4000k -minrate 4000k -maxrate 4000k -bufsize 1835k \
           -c:a ac3 -b:a 192k -ar 48000 \
           -aspect 4:3 -target ntsc-dvd \
           "$tmp_dir/${name}.mpg" 2>/dev/null
  done

  # Author with dvdauthor as 3-cell PGC (sequential)
  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/angle1.mpg" />
        <vob file="$tmp_dir/angle2.mpg" />
        <vob file="$tmp_dir/angle3.mpg" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'

  # Remove any extra VTS files dvdauthor may have created
  rm -f "$disc_dir/VIDEO_TS/VTS_02_"* "$disc_dir/VIDEO_TS/VTS_03_"*

  # Post-process: interleave VOBUs and patch IFO for true multi-angle
  echo "  --- Multi-angle interleaving ---"
  python3 "$SCRIPT_DIR/interleave_angles.py" "$disc_dir" 2>&1 | sed 's/^/  /'

  verify_disc "$disc_dir"
  log "Disc 10 complete (true interleaved multi-angle)"
}

########################################################################
# DISC 11: Seamless chapter loop (cell linking stress test)
########################################################################
build_disc_11() {
  echo ""
  echo "============================================"
  echo "  Disc 11: chapter_loop"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_11_chapter_loop"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/menu.mpg" green 5
  gen_clip "$tmp_dir/title.mpg" yellow 6

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm>
    <menus>
      <pgc>
        <vob file="$tmp_dir/menu.mpg" pause="inf" />
        <button> jump title 1; </button>
      </pgc>
    </menus>
  </vmgm>
  <titleset>
    <titles>
      <pgc>
        <pre> g0 = g0 + 1; if (g0 ge 3) call vmgm menu 1; </pre>
        <vob file="$tmp_dir/title.mpg" />
        <post> jump cell 1; </post>
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 11 complete"
}

########################################################################
# DISC 12: PAL variant
########################################################################
build_disc_12() {
  echo ""
  echo "============================================"
  echo "  Disc 12: pal"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_12_pal"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_clip "$tmp_dir/title.mpg" red 8 1000 pal

  # Override format for this disc only
  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm />
  <titleset>
    <titles>
      <pgc>
        <vob file="$tmp_dir/title.mpg" />
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  VIDEO_FORMAT=PAL dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 12 complete"
}

########################################################################
# DISC 13: Real menus with highlights, audio choice, cell commands, resume
########################################################################

# gen_menu <output.mpg> <tmp_prefix> <color> [duration]: menu with three stacked buttons
gen_menu() {
  local out="$1" prefix="$2" color="$3" dur="${4:-1}"
  local n y boxes="" outlines="" sep=""
  for n in 0 1 2; do
    y=$((120 + n * 90))
    boxes="${boxes}${sep}drawbox=x=160:y=${y}:w=400:h=60:color=white:t=fill"
    outlines="${outlines}${sep}drawbox=x=160:y=${y}:w=400:h=60:color=COLOR:t=8:replace=1"
    sep=","
  done
  ffmpeg -y -f lavfi -i "color=c=${color}:size=720x480:rate=29.97,${boxes}" \
         -f lavfi -i "sine=frequency=300:sample_rate=48000" -t "$dur" \
         -aspect 4:3 -target ntsc-dvd "${prefix}_plain.mpg" 2>/dev/null
  local state
  for state in "highlight:yellow" "select:red"; do
    ffmpeg -y -f lavfi -i "color=c=black@0:size=720x480,format=rgba,${outlines//COLOR/${state#*:}}" \
           -frames:v 1 "${prefix}_${state%%:*}.png" 2>/dev/null
  done
  cat > "${prefix}.xml" <<XMLEOF
<subpictures format="NTSC">
  <stream>
    <spu start="00:00:00.00" force="yes" transparent="000000"
         highlight="${prefix}_highlight.png" select="${prefix}_select.png">
      <button name="1" x0="160" y0="120" x1="560" y1="180" up="3" down="2" left="1" right="1" />
      <button name="2" x0="160" y0="210" x1="560" y1="270" up="1" down="3" left="2" right="2" />
      <button name="3" x0="160" y0="300" x1="560" y1="360" up="2" down="1" left="3" right="3" />
    </spu>
  </stream>
</subpictures>
XMLEOF
  spumux -m dvd "${prefix}.xml" < "${prefix}_plain.mpg" > "$out" 2> "${prefix}.log" || {
    err "spumux failed:"; cat "${prefix}.log" >&2; return 1
  }
}

build_disc_13() {
  echo ""
  echo "============================================"
  echo "  Disc 13: menus"
  echo "============================================"
  local disc_dir="$OUTPUT_BASE/disc_13_menus"
  local tmp_dir="$disc_dir/tmp"
  mkdir -p "$tmp_dir"

  gen_menu "$tmp_dir/main.mpg" "$tmp_dir/main" navy
  gen_menu "$tmp_dir/root.mpg" "$tmp_dir/root" darkgreen
  gen_menu "$tmp_dir/audio.mpg" "$tmp_dir/audio" maroon
  gen_clip "$tmp_dir/title2.mpg" gray 6 660

  # Title 1: moving picture and two audio tracks
  ffmpeg -y -f lavfi -i "testsrc2=size=720x480:rate=29.97" \
         -f lavfi -i "sine=frequency=440:sample_rate=48000" \
         -f lavfi -i "sine=frequency=880:sample_rate=48000" \
         -map 0:v -map 1:a -map 2:a -t 9 -aspect 4:3 -target ntsc-dvd \
         "$tmp_dir/title1.mpg" 2>/dev/null

  cat > "$tmp_dir/dvd.xml" <<XMLEOF
<dvdauthor dest="$disc_dir">
  <vmgm>
    <fpc> g0 = 1; jump vmgm menu entry title; </fpc>
    <menus>
      <pgc entry="title">
        <vob file="$tmp_dir/main.mpg" pause="inf" />
        <button name="1"> jump title 1; </button>
        <button name="2"> jump titleset 1 menu entry root; </button>
        <button name="3"> g1 = 7; jump title 2; </button>
      </pgc>
    </menus>
  </vmgm>
  <titleset>
    <menus>
      <pgc entry="root">
        <pre> button = 2048; </pre>
        <vob file="$tmp_dir/root.mpg" pause="inf" />
        <button name="1"> audio = 1; resume; </button>
        <button name="2"> jump menu entry audio; </button>
        <button name="3"> jump title 1 chapter 2; </button>
      </pgc>
      <pgc entry="audio">
        <vob file="$tmp_dir/audio.mpg" pause="2" />
        <button name="1"> audio = 0; jump menu entry root; </button>
        <button name="2"> audio = 1; jump menu entry root; </button>
        <button name="3"> g2 = g2 + 1; </button>
        <post> if (g2 gt 1) jump menu entry root; g2 = g2 + 1; jump cell 1; </post>
      </pgc>
    </menus>
    <titles>
      <audio lang="en" />
      <audio lang="fr" />
      <pgc>
        <vob file="$tmp_dir/title1.mpg" chapters="0,3,6" />
        <post> call menu entry root; </post>
      </pgc>
      <pgc>
        <vob file="$tmp_dir/title2.mpg">
          <cell start="0" end="3" chapter="1"> g1 = g1 - 7; </cell>
          <cell start="3" end="-1" />
        </vob>
        <post> if (g1 eq 0) { g1 = 5; call vmgm menu entry title; } exit; </post>
      </pgc>
    </titles>
  </titleset>
</dvdauthor>
XMLEOF

  dvdauthor -x "$tmp_dir/dvd.xml" 2>&1 | sed 's/^/  /'
  verify_disc "$disc_dir"
  log "Disc 13 complete"
}

########################################################################
# MAIN
########################################################################

echo "=========================================="
echo "  DVD Test Disc Generator"
echo "  Generating 13 test discs..."
echo "=========================================="

# Clean previous output
rm -rf "$OUTPUT_BASE"
mkdir -p "$OUTPUT_BASE"

# Discs do not depend on each other. Build a few at a time to share the CPU.
pids=()
failed=0
for n in 01 02 03 04 05 06 07 08 09 10 11 12 13; do
  "build_disc_$n" > "$OUTPUT_BASE/disc_$n.log" 2>&1 &
  pids+=("$!")
  if [ "${#pids[@]}" -eq 4 ]; then
    for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
    pids=()
  fi
done
for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid" || failed=1; done
if [ "$failed" -ne 0 ]; then
  err "A disc failed to build. See $OUTPUT_BASE/disc_*.log"
  exit 1
fi

# Clean up temporary source files (regenerated each run)
for tmp in "$OUTPUT_BASE"/disc_*/tmp; do
  rm -rf "$tmp"
done

if pkg-config --exists dvdnav dvdread 2>/dev/null; then
  "$SCRIPT_DIR/../tools/dvdnav-reference/make-traces.sh" "$OUTPUT_BASE"
else
  warn "libdvdnav is not installed, so TraceTests will be skipped"
fi

echo ""
echo "=========================================="
echo "  All discs generated!"
echo "  Output: $OUTPUT_BASE/"
echo "=========================================="
echo ""
echo "Disc summary:"
for d in "$OUTPUT_BASE"/disc_*/VIDEO_TS; do
  disc_name="$(basename "$(dirname "$d")")"
  ifo_count=$(ls "$d"/*.IFO 2>/dev/null | wc -l | tr -d ' ')
  vob_count=$(ls "$d"/*.VOB 2>/dev/null | wc -l | tr -d ' ')
  bup_count=$(ls "$d"/*.BUP 2>/dev/null | wc -l | tr -d ' ')
  echo "  $disc_name: ${ifo_count} IFO, ${vob_count} VOB, ${bup_count} BUP"
done
