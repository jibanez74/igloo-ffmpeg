#!/usr/bin/env bash
# Fails unless WebVTT made from a subtitle keeps text in angle brackets as text
# and markup as markup (patch 0007).
#   check-subtitle-text.sh <ffmpeg>
set -euo pipefail
ffmpeg=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
status=0

# check <format> <cue text> <WebVTT cue text>: a second cue follows, which has to
# stay the only other one
check() {
  local got file=$work/in.$1
  case $1 in
    srt) printf '1\n00:00:01,000 --> 00:00:02,000\n%s\n\n2\n00:00:02,000 --> 00:00:03,000\nend\n\n' "$2" > "$file" ;;
    vtt) printf 'WEBVTT\n\n00:01.000 --> 00:02.000\n%s\n\n00:02.000 --> 00:03.000\nend\n\n' "$2" > "$file" ;;
    smi) printf '<SAMI><BODY>\n<SYNC Start=1000><P>%s\n<SYNC Start=2000><P>end\n</BODY></SAMI>\n' "$2" > "$file" ;;
    ass)
      printf '%s\n' '[Script Info]' 'ScriptType: v4.00+' '' '[Events]' \
        'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text' \
        "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,$2" \
        'Dialogue: 0,0:00:02.00,0:00:03.00,Default,,0,0,0,,end' > "$file"
      ;;
  esac
  got=$("$ffmpeg" -v error -i "$file" -c:s webvtt -f webvtt pipe:1 | sed 's/^00:0[1-3]\.000 -->.*/--/')
  if [[ $got != "WEBVTT"$'\n\n--\n'"$3"$'\n\n--\nend' ]]; then
    printf '%s: %s\n  want %s\n  got  %s\n' "$1" "$2" "$3" "$got"
    status=1
  fi
}

# Words in angle brackets
check srt 'I <3 you > all' 'I &lt;3 you &gt; all'
check srt 'x <y> z' 'x &lt;y&gt; z'
check srt 'a <b and c> d' 'a &lt;b and c&gt; d'
check srt '1 < 2 & 3 > 2' '1 &lt; 2 & 3 &gt; 2'
check srt '<<Le Cirque>> <<c>>' '&lt;&lt;Le Cirque&gt;&gt; &lt;&lt;c&gt;&gt;'
check srt 'at <12:30> sharp, <00:01.500 or so>' 'at &lt;12:30&gt; sharp, &lt;00:01.500 or so&gt;'
check srt 'a --> b' 'a --&gt; b'
check srt 'see <i.e.> the <c.f.> <<b.loud>> bank' 'see &lt;i.e.&gt; the &lt;c.f.&gt; &lt;&lt;b.loud&gt;&gt; bank'
check srt "<y>$(printf 'x%.0s' {1..1100})</y>" "&lt;y&gt;$(printf 'x%.0s' {1..1100})"

# SubRip's own markup, and HTML it does not know
check srt '<i>a</i> <B>b</B> <font color="red">c</font>' '<i>a</i> <b>b</b> c'
check srt '<i>open' '<i>open</i>'
check srt '<b >a</b> <i class="x">b</i>' '<b>a</b> <i>b</i>'
check srt '<em>a</em> <span class="x">b <P>c <center>d' 'a b c d'
check srt $'<ul><li>a\n<li>b</ul> <y>c</y>' $'a\nb c'
check srt 'a</p> <i>b<i/>' 'a <i>b</i>'

# WebVTT's tags in a SubRip file
check srt '<c.yellow>a</c> <v Bob>b <00:00:01.500>c<01:01.500> d' 'a b c d'
check srt $'<c>a</c> <b.loud>b</b> <lang en>c</lang> <v\tBob>d' 'a <b>b</b> c d'
check srt '<ruby>a<rt>b</rt></ruby>' 'ab'

# Text that spells markup, where the format can tell the two apart
check vtt 'Name the &lt;i&gt; tag' 'Name the &lt;i&gt; tag'
check vtt '<i>a</i> &lt;c.yellow&gt; b --&gt; c' '<i>a</i> &lt;c.yellow&gt; b --&gt; c'
check ass 'a <b and c> {\i1}d{\i0}' 'a &lt;b and c&gt; <i>d</i>'

# SAMI is HTML, so a tag it does not know is still a tag
check smi 'x <y>z</y> <I>a</I> <i.e.> b' 'x z <i>a</i> &lt;i.e.&gt; b'

exit "$status"
