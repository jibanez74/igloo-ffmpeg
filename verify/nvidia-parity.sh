#!/usr/bin/env bash
# Runs on a host with an NVIDIA GPU: Igloo's NVIDIA capability probes and HLS
# session chains (capabilities.go, ffmpeg_hls.go) with two ffmpeg builds,
# timing each chain and sampling its picture. Writes only to /dev/null and to
# temporary samples beside this script. Skips the benchmarks while NVENC is in
# use, so it never competes with someone's playback. Fails when the candidate
# does not tone-map flat HDR black and white to the exact level in every sample.
#   nvidia-parity.sh <reference ffmpeg> <candidate ffmpeg> <ffprobe> <sdr file> <hdr file>...
# The files must run longer than 10 minutes, and the SDR one must be 8-bit and
# taller than 720 lines, or the sdr-720 case scales nothing. HDR files must be
# no wider than 16:9: at 2160 lines a wider one exceeds the 4096 pixels NVENC
# encodes in H.264, and its samples fail. Needs python3.
set -u
REF=$1; CAND=$2; PROBE=$3; SDR=$4; shift 4
here=$(cd "$(dirname "$0")" && pwd)
SP="setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709"
PQ="setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc"
TM="tonemap_cuda=format=yuv420p:p=bt709:t=bt709:m=bt709:tonemap=hable:desat=0"

# Sessions on every GPU: CUDA's default device need not be the first one listed.
counts=$(nvidia-smi --query-gpu=encoder.stats.sessionCount --format=csv,noheader 2>/dev/null) || counts=
if [[ -z $counts ]] || grep -qv '^[0-9][0-9]*$' <<< "$counts"; then
  echo "Cannot read the NVENC session count from nvidia-smi; not benchmarking."
  exit 2
fi
sessions=$(awk '{ total += $1 } END { print total }' <<< "$counts")
echo "GPU: $(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader | paste -sd';'); active NVENC sessions: $sessions"
if [[ $sessions != 0 ]]; then
  echo "NVENC is in use (someone may be watching); not benchmarking now."
  exit 2
fi

# run_probe <command...>: runs a probe for at most 20 s, prints "exit <status>"
# and the first two lines of its output, and returns the probe's status.
run_probe() {
  local out status
  out=$(timeout 20 "$@" 2>&1)
  status=$?
  echo "exit $status $(head -2 <<< "$out")"
  return "$status"
}
cuda_probe() { # <bin> <vf>
  run_probe "$1" -v error -init_hw_device cuda=igloo_cuda -filter_hw_device igloo_cuda \
    -f lavfi -i testsrc2=s=256x144:d=0.1 -frames:v 1 -vf "$2" -c:v h264_nvenc -f null -
}
nvenc_failed=0
for b in REF CAND; do bin=${!b}
  echo "== $b: $("$bin" -hide_banner -version | head -1 | cut -d' ' -f1-3)"
  out=$(run_probe "$bin" -v error -f lavfi -i testsrc2=s=256x144:d=0.1 -frames:v 1 -c:v h264_nvenc -f null -) || nvenc_failed=1
  echo "  nvenc probe: $out"
  echo "  cuda scale probe: $(cuda_probe "$bin" "format=nv12,hwupload,scale_cuda=w=-2:h=144:format=yuv420p")"
  echo "  cuda tonemap probe: $(cuda_probe "$bin" "$PQ,format=p010le,hwupload,scale_cuda=w=-2:h=144:format=p010,$TM")"
done
if [[ $nvenc_failed == 1 ]]; then
  echo "NVENC does not open on this host (see the probe errors); not benchmarking."
  exit 3
fi

failed=0
SAMPLE_AT=600 # seconds into the film, past black openings

session() { # <bin> <file> <height> <bitrate M> <vf> <seconds> <output...>
  local bin=$1 f=$2 h=$3 rate=$4 vf=$5 secs=$6; shift 6
  nice -n 10 "$bin" -hide_banner -nostdin -y -fflags +genpts -analyzeduration 5000000 -probesize 5000000 \
    -init_hw_device cuda=igloo_cuda -filter_hw_device igloo_cuda -hwaccel cuda ${SEEK:+-ss "$SEEK"} -i "$f" \
    -map 0:v:0 -map 0:a:0? -map_metadata -1 -map_chapters -1 \
    -c:v h264_nvenc -profile:v high -rc vbr -preset p4 -forced-idr 1 \
    -b:v "${rate}M" -maxrate "${rate}M" -bufsize "$((rate * 2))M" -vf "$vf" \
    -color_primaries bt709 -color_trc bt709 -colorspace bt709 \
    -g:v:0 96 -keyint_min:v:0 96 -force_key_frames:0 "expr:gte(t,n_forced*4)" \
    -c:a aac -ac 2 -b:a 320k -avoid_negative_ts make_zero -max_muxing_queue_size 1024 \
    -t "$secs" "$@"
}

# plane_means <8-bit 4:2:0 file> [input option...]: the mean of each plane.
plane_means() {
  local f=$1 w h; shift
  IFS=, read -r w h _ < <("$PROBE" -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 "$f")
  [[ -n ${h:-} ]] || { echo "no picture"; return 1; }
  "$CAND" -nostdin -v error "$@" -i "$f" -map 0:v:0 -f rawvideo -pix_fmt yuv420p - | python3 -I -c '
import sys
w, h = int(sys.argv[1]), int(sys.argv[2])
cw, ch = (w + 1) // 2, (h + 1) // 2
sizes, sums, frames = (w * h, cw * ch, cw * ch), [0, 0, 0], 0
while len(frame := sys.stdin.buffer.read(sum(sizes))) == sum(sizes):
    at, frames = 0, frames + 1
    for i, size in enumerate(sizes):
        sums[i] += sum(frame[at:at + size])
        at += size
if not frames:
    sys.exit("no picture decoded")
print(*(f"{n}={s / size / frames:.2f}" for n, s, size in zip(("Y", "U", "V"), sums, sizes)), f"({frames} frames)")
' "$w" "$h"
}

run_case() { # <label> <file> <height> <bitrate> <vf>
  local label=$1 f=$2 h=$3 rate=$4 vf=$5 b bin speed means
  session "$REF" "$f" "$h" "$rate" "$vf" 20 -f null - > /dev/null 2>&1  # warm the page cache
  for round in 1 2; do
    for b in REF CAND; do bin=${!b}
      speed=$(session "$bin" "$f" "$h" "$rate" "$vf" 60 -f null - 2>&1 | tr '\r' '\n' | grep -oE 'speed=[ 0-9.]+x|Error.*|Impossible.*' | tail -1)
      echo "  $label round$round $b: $speed"
    done
  done
  # 2 s samples for a picture check: tags and mean luma/chroma. An SDR sample
  # should be within a few tenths of the source; a whole level is a tint.
  if [[ $label == sdr-* ]]; then
    means=$(plane_means "$f" -ss "$SAMPLE_AT" -t 2 2>&1) || failed=1
    echo "  $label source: $means"
  fi
  for b in REF CAND; do bin=${!b}
    rm -f "$here/sample.$b.mp4"
    SEEK=$SAMPLE_AT session "$bin" "$f" "$h" "$rate" "$vf" 2 -v error -f mp4 "$here/sample.$b.mp4" 2>&1 | head -3
    means=$(plane_means "$here/sample.$b.mp4" 2>&1) || failed=1
    echo "  $label $b sample: $("$PROBE" -v error -select_streams v:0 -show_entries stream=width,height,pix_fmt,color_primaries,color_transfer,color_space -of csv=p=0 "$here/sample.$b.mp4" 2>/dev/null) $means"
  done
  rm -f "$here"/sample.*.mp4
}

# hdr_level <REF|CAND> <label> <color> <tonemap_cuda options> <expected levels>:
# a flat HDR color through the tone-map chain, encoded losslessly; every sample
# of a plane must have the expected level. Comparing builds cannot show a fault
# both have, and a mean hides a few wrong samples.
hdr_level() {
  local b=$1 label=$2 color=$3 options=$4 want=$5 bin=${!1} out="$here/sample.$1.mkv" levels
  rm -f "$out"
  timeout 20 "$bin" -nostdin -y -v error -init_hw_device cuda=igloo_cuda -filter_hw_device igloo_cuda \
    -f lavfi -i "color=c=$color:s=3840x2160" -frames:v 5 \
    -vf "$PQ,format=p010le,hwupload,scale_cuda=w=-2:h=1080:format=p010,$TM$options" \
    -c:v h264_nvenc -preset p4 -tune lossless "$out" 2>&1 | head -3
  # No -pix_fmt: it would convert the full-range case to limited range.
  levels=$("$CAND" -nostdin -v error -i "$out" -f rawvideo - | python3 -I -c '
import sys
luma, seen = 1920 * 1080, [set(), set(), set()]
data = sys.stdin.buffer.read()
if len(data) != 5 * luma * 3 // 2:
    sys.exit("not five whole frames")
for at in range(0, len(data), luma * 3 // 2):
    for plane, start, size in ((0, 0, luma), (1, luma, luma // 4), (2, luma * 5 // 4, luma // 4)):
        seen[plane].update(data[at + start:at + start + size])
print(*(f"{n}={min(s)}" + (f"..{max(s)}" if len(s) > 1 else "") for n, s in zip("YUV", seen)))
' 2>&1)
  rm -f "$out"
  if [[ $levels == "$want" ]]; then
    echo "  $label $b: $levels"
  else
    echo "  $label $b: $levels, WRONG: should be $want"
    return 1
  fi
}

echo "== HDR levels (CUDA tone-map chain)"
for b in REF CAND; do
  wrong=0
  hdr_level "$b" black black "" "Y=16 U=128 V=128" || wrong=1
  hdr_level "$b" white white "" "Y=235 U=128 V=128" || wrong=1
  # White above the peak in full range, where dither can pass the top code.
  hdr_level "$b" "clipped full-range white" white ":peak=100:r=pc" "Y=255 U=128 V=128" || wrong=1
  # An older reference may have a fault; only the candidate must be right.
  [[ $b == CAND && $wrong == 1 ]] && failed=1
done
echo "== SDR (CUDA scale chain): $(basename "$SDR")"
run_case sdr-1080 "$SDR" 1080 8 "format=nv12,$SP,hwupload,scale_cuda=w=-2:h=1080:format=yuv420p"
run_case sdr-720 "$SDR" 720 4 "format=nv12,$SP,hwupload,scale_cuda=w=-2:h=720:format=yuv420p"
for HDR in "$@"; do
  echo "== HDR (CUDA tone-map chain): $(basename "$HDR")"
  for h in 2160 1080; do
    rate=16; [[ $h == 1080 ]] && rate=8
    run_case "hdr-$h" "$HDR" "$h" "$rate" "format=p010le,hwupload,scale_cuda=w=-2:h=$h:format=p010,$TM"
  done
done
if [[ $failed == 1 ]]; then
  echo "A picture sample failed, or an HDR level was wrong."
  exit 1
fi
