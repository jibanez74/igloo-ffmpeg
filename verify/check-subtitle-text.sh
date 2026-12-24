#!/usr/bin/env bash
# Fails unless WebVTT made from a subtitle keeps text in angle brackets as text
# and markup as markup, no line or hard space of a cue gets lost, and SubRip made
# from one has no empty line (patch 0007).
#   check-subtitle-text.sh <ffmpeg>
set -euo pipefail
ffmpeg=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
status=0

# write <format> <cue text>: sets file to a subtitle with that cue and a second one.
write() {
  file=$work/in.$1
  case $1 in
    srt) printf '1\n00:00:01,000 --> 00:00:02,000\n%s\n\n2\n00:00:02,000 --> 00:00:03,000\nend\n\n' "$2" > "$file" ;;
    vtt) printf 'WEBVTT\n\n00:01.000 --> 00:02.000\n%s\n\n00:02.000 --> 00:03.000\nend\n\n' "$2" > "$file" ;;
    smi) printf '<SAMI><BODY>\n<SYNC Start=1000><P>%s\n<SYNC Start=2000><P>end\n<SYNC Start=3000><P>&nbsp;\n</BODY></SAMI>\n' "$2" > "$file" ;;
    ass)
      printf '%s\n' '[Script Info]' 'ScriptType: v4.00+' '' '[Events]' \
        'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text' \
        "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,$2" \
        'Dialogue: 0,0:00:02.00,0:00:03.00,Default,,0,0,0,,end' > "$file"
      ;;
  esac
}

# check <format> <cue text> <WebVTT cue text>: the second cue has to stay the only
# other one. The format "vtt-srt" goes by way of SubRip in Matroska.
check() {
  local got file
  write "${1%-srt}" "$2"
  if [[ $1 == *-srt ]]; then
    "$ffmpeg" -nostdin -v fatal -y -i "$file" -c:s srt -f matroska "$work/in.mkv" || status=1
    file=$work/in.mkv
  fi
  got=$("$ffmpeg" -nostdin -v fatal -i "$file" -c:s webvtt -f webvtt pipe:1) || got='ffmpeg failed'
  if [[ $got != $'WEBVTT\n\n00:01.000 --> 00:02.000\n'"$3"$'\n\n00:02.000 --> 00:03.000\nend' ]]; then
    printf '%s: %s\n  want %s\n  got  %s\n' "$1" "$2" "$3" "$got"
    status=1
  fi
}

# check_subrip <format> <cue text> <SubRip cue text>: compares the packets themselves,
# since FFmpeg's SubRip decoder leaves empty lines out. "mov_text" is WebVTT put in MP4.
check_subrip() {
  local got file
  write "${1/mov_text/vtt}" "$2"
  if [[ $1 == mov_text ]]; then
    "$ffmpeg" -nostdin -v fatal -y -i "$file" -c:s mov_text -f mp4 "$work/in.mp4" || status=1
    file=$work/in.mp4
  fi
  got=$("$ffmpeg" -nostdin -v fatal -i "$file" -c:s srt -f rawvideo pipe:1) || got='ffmpeg failed'
  if [[ $got != "$3end" ]]; then
    printf '%s to SubRip: %s\n  want %s\n  got  %s\n' "$1" "$2" "$3end" "$got"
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
check srt 'open <c.h>, <i.e> and <b.txt>' 'open &lt;c.h&gt;, &lt;i.e&gt; and &lt;b.txt&gt;'
check srt 'press <c> or <v>, <yes/no>' 'press &lt;c&gt; or &lt;v&gt;, &lt;yes/no&gt;'
check srt 'I <3 = love> <Jean-Luc> <12:30>' 'I &lt;3 = love&gt; &lt;Jean-Luc&gt; &lt;12:30&gt;'
check srt '<2 + 2 = 4>, <3 x = 6>, <a + b = c>, <if x == 1>' '&lt;2 + 2 = 4&gt;, &lt;3 x = 6&gt;, &lt;a + b = c&gt;, &lt;if x == 1&gt;'
check srt 'press <c> or <y><!-- </c> </y> -->' 'press &lt;c&gt; or &lt;y&gt;'
check srt 'if a < b > c, <<i>>' 'if a &lt; b &gt; c, &lt;&lt;i&gt;&gt;'
check srt $'use x<v\nfor low, x>v for high <![CDATA[x]]>' $'use x&lt;v\nfor low, x&gt;v for high &lt;![CDATA[x]]&gt;'
check srt $'use x<v for the low setting.\n<i>keep it</i>' $'use x&lt;v for the low setting.\n<i>keep it</i>'
check srt '<<!-- a -->> <!-- b <y> </y>' '&lt;&gt; &lt;!-- b'
check srt 'x <y> <b.txt> </y z </b. z' 'x &lt;y&gt; &lt;b.txt&gt; &lt;/y z &lt;/b. z'
check srt 'a <i.e> b </i.>' 'a &lt;i.e&gt; b &lt;/i.&gt;'
check srt "<y>$(printf 'x%.0s' {1..1000})</y>" "$(printf 'x%.0s' {1..1000})"
check srt "<y>$(printf 'x%.0s' {1..1100})</y>" "&lt;y&gt;$(printf 'x%.0s' {1..1100})"

# SubRip's own markup, and HTML it does not know
check srt '<i>a</i> <B>b</B> <font color="red">c</font>' '<i>a</i> <b>b</b> c'
check srt '<i>open' '<i>open</i>'
check srt '<b >a</b> <i class="x">b</i> <u class = "x">c' '<b>a</b> <i>b</i> <u>c</u>'
check srt '<em>a</em> <span class="x">b <P>c <center>d' 'a b c d'
check srt $'<ul><li>a\n<li>b</ul> <y>c</y>' $'a\nb c'
check srt '<html><head><body><p>a</html>' 'a'
check srt '<y class = "x">a <y	id=x>b' 'a b'
check srt '< i >a< /i > <b>b< /B> < i>c</ i> x < /usr >' '<i>a</i> <b>b</b> <i>c</i> x &lt; /usr &gt;'
check srt 'use x<v.min, x>0, <lang.en>, <y> </ y> and <field value=>' 'use x&lt;v.min, x&gt;0, &lt;lang.en&gt;, &lt;y&gt; &lt;/ y&gt; and &lt;field value=&gt;'
check srt 'en<lang.x ja>a</lang> <lang.y>b</lang> x<v.red >0 <lang.red> < /i and y > z' 'ena b x&lt;v.red &gt;0 &lt;lang.red&gt; &lt; /i and y &gt; z'
check srt '<v.loud Bob>a</v> <v.min Ann>b <lang.x en>c' 'a b c'
check srt $'a <\nb = c > d' $'a &lt;\nb = c &gt; d'
check srt $'if (a <v && b > d) <v | x>\n<v &Co>c <v &&>d' $'if (a &lt;v && b &gt; d) &lt;v | x&gt;\nc d'
check srt $'a\n< i>b < b> c' $'a\n<i>b &lt; b&gt; c</i>'
check srt $'< b > c\n<< i>>' $'&lt; b &gt; c\n&lt;&lt; i&gt;&gt;'
check srt '<when x = 5>a < i>b</i>' 'a <i>b</i>'
check srt $'<font\ncolor="red">a</font> <i\nclass="x">b</i>' 'a <i>b</i>'
check srt '<table><colgroup><col><tr><td>a <td>b</table>' 'a b'
check srt 'a</p> <i>b<i/> <x />c' 'a <i>b c</i>'
check srt $'<i\tclass="x">a</i>\n<!-- <b> -->\nb<o:p></o:p>' $'<i>a</i>\nb'

# WebVTT's tags in a SubRip file
check srt '<c.yellow>a</c> <v Bob>b <00:00:01.500>c<01:01.500> d' 'a b c d'
check srt $'<c >a</c > <b.loud>b</b> <lang en>c</lang> <v\tBob>d' 'a <b>b</b> c d'
check srt '<c.yellow.bg_blue>a <b.lime>b</b.lime> <c.hot>c</c.hot>' 'a <b>b</b> c'
check srt "en<lang ja>$(printf 'x%.0s' {1..1100})</LANG>" "en$(printf 'x%.0s' {1..1100})"
check srt "<b.loud>$(printf 'x%.0s' {1..1100})</b>" "<b>$(printf 'x%.0s' {1..1100})</b>"
check srt '<ruby>a<rt.small>b</rt></ruby> <v.loud Bob>c' 'ab c'
check srt 'a<v Bob>b</v> -<v Ann>c' 'ab -c'
check srt $'<v\nBob>a <v Support <Tier-2>b' 'a &lt;v Support &lt;Tier-2&gt;b'

# A line left empty, which would end the cue
check srt $'<00:01.200>\na\n<00:01.500>\n<span>\nb' $'a\nb'
check srt $'\t\nFirst\n \n \t \n<i>Second</i>\n \n\tLast\t.\n \n\t\t' $'First\n<i>Second</i>\nLast\t.'
check ass 'a\N\N{\i1}b{\i0}' $'a\n<i>b</i>'
check ass 'a\nb' $'a\nb'

# The same in SubRip, where a player such as Android's Media3 ends the cue there
check_subrip vtt $' \nFirst\nLast' $'First\nLast'
check_subrip vtt $'<c></c>\n<c></c>\nFirst\n<c></c>\n<c></c>\nLast' $'First\nLast'
check_subrip vtt $'First\n \n<i>Last</i>' $'First\n \n<i>Last</i>'
check_subrip vtt $'<c></c>\n<c></c>' ''
check_subrip mov_text $'<c></c>\nFirst\n<c></c>\n<c></c>\n<i>Second</i>\nLast' $'First\n<i>Second</i>\nLast'

# Text that spells markup, where the format can tell the two apart
check vtt 'Name the &lt;i&gt; tag' 'Name the &lt;i&gt; tag'
check vtt '<i>a</i> &lt;c.yellow&gt; b --&gt; c' '<i>a</i> &lt;c.yellow&gt; b --&gt; c'
# Live captions escape twice, and read right because "&" is written as it is
check vtt '&amp;gt;&amp;gt; D&amp;amp;D, I&amp;apos;m' '&gt;&gt; D&amp;D, I&apos;m'
check ass 'a <b and c> {\i1}d{\i0}' 'a &lt;b and c&gt; <i>d</i>'

# A hard space, which SubRip has no code for
check vtt-srt $'a&nbsp;b\n&nbsp;\nC:\\home&nbsp;' $'a\xc2\xa0b\n\xc2\xa0\nC:\\\xe2\x81\xa0home\xc2\xa0'

# SAMI is HTML, so a tag it does not know is still a tag
check smi 'x <y>z</y> <I>a</I> <i.e.> b' 'x z <i>a</i> &lt;i.e.&gt; b'
check smi '<i>type < /i > here</i>' '<i>type &lt; /i &gt; here</i>'
check smi 'go <-- back --> at <12:30>' 'go &lt;-- back --&gt; at &lt;12:30&gt;'
check smi 'x<?xml:namespace prefix = o ns = "urn:schemas-microsoft-com:office:office" /><![if !a]>.<![endif]> y' 'x. y'
check smi 'x<o:p></o:p> <my-tag>y</my-tag><!-- <b> -->' 'x y'

# Three cues of 900 KB, which take a minute when the time grows with the square
{
  text=$(printf 'some words %.0s' {1..80000})
  for i in 1 2 3; do printf '%s\n00:00:0%s,000 --> 00:00:0%s,500\n%s\n\n' "$i" "$i" "$i" "$text"; done
} > "$work/long.srt"
SECONDS=0
"$ffmpeg" -nostdin -v fatal -i "$work/long.srt" -c:s webvtt -f webvtt pipe:1 > "$work/long.vtt" || status=1
if ((SECONDS > 10)) || (($(wc -c < "$work/long.vtt") < 2600000)); then
  echo "long cues: ${SECONDS} s for $(wc -c < "$work/long.vtt") bytes"
  status=1
fi

exit "$status"
