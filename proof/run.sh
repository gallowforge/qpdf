#!/bin/bash
# usage: run.sh <qpdf before> <qpdf after> <qpdf source tree> <results dir>
# Full-disk runs of two qpdf binaries. Everything is run twice.
set -u
export LC_ALL=C
BEFORE=$1 AFTER=$2 SRC=$3 OUT=$4
D=$SRC/qpdf/qtest/qpdf
mkdir -p "$OUT"
W=$(mktemp -d)
SMALL=$D/minimal.pdf
BIG=$D/inline-images.pdf
sha() { sha256sum < "$1" | cut -c1-16; }

echo "# sizes"; ls -l "$SMALL" "$BIG" | awk '{print $5,$9}'
"$BEFORE" --version | head -1

# --- (a) /dev/full
R=$OUT/devfull.tsv
printf 'run\tbinary\tinput\toptions\texit\tstderr\n' > "$R"
for run in 1 2; do for b in before after; do
  q=$BEFORE; [ $b = after ] && q=$AFTER
  for in in "$SMALL" "$BIG"; do
    for o in "" "--deterministic-id" "--linearize" "--linearize --deterministic-id" "--object-streams=generate" "--json-output"; do
      "$q" $o "$in" /dev/full 2> "$W/err" > /dev/null; rc=$?
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' $run $b "$(basename "$in")" "$o" $rc "$(tr '\n' '|' < "$W/err")" >> "$R"
    done
    "$q" "$in" - 2> "$W/err" > /dev/full; rc=$?
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' $run $b "$(basename "$in")" "(stdout > /dev/full)" $rc "$(tr '\n' '|' < "$W/err")" >> "$R"
  done
done; done

# --- (b) small file systems with N bytes free
avail() { stat -f -c '%a %S' "$1" | awk '{print $1*$2}'; }
fill() { # dir bytes-to-leave
  sync -f "$1"
  local a; a=$(avail "$1")
  [ "$a" -gt "$2" ] && head -c $((a - $2)) /dev/zero > "$1/filler" 2>/dev/null
  sync -f "$1"
}
R=$OUT/fs.tsv
printf 'run\tfs\tbinary\tcommand\tfree\texit\tresult\tbytes\twant\tstray\tstderr\n' > "$R"
one() { # run fs dir binary name free_kib
  local run=$1 fs=$2 d=$3 b=$4 name=$5 free=$6 q=$BEFORE target res rc want src=$BIG
  [ $b = after ] && q=$AFTER
  find "$d" -mindepth 1 -maxdepth 1 ! -name lost+found -delete
  local ref=$W/ref-$name
  local new; new=$(sha "$ref")
  case $name in
    replace-small) cp "$SMALL" "$d/f.pdf"; target=$d/f.pdf; src=$SMALL;;
    replace*) cp "$BIG" "$d/f.pdf"; target=$d/f.pdf;;
    json) target=$d/out.json;;
    json-files) target=$d/s-4;;
    split) target=$d/out-1.pdf;;
    *) target=$d/out.pdf;;
  esac
  fill "$d" "$free"; local real; real=$(avail "$d")
  case $name in
    replace-small|replace) "$q" --static-id --replace-input "$d/f.pdf";;
    replace-det) "$q" --deterministic-id --replace-input "$d/f.pdf";;
    replace-lin) "$q" --static-id --linearize --replace-input "$d/f.pdf";;
    plain)       "$q" --static-id "$BIG" "$target";;
    plain-det)   "$q" --deterministic-id "$BIG" "$target";;
    plain-lin)   "$q" --static-id --linearize "$BIG" "$target";;
    plain-small) "$q" --static-id "$SMALL" "$target";;
    json)        "$q" --json-output "$BIG" "$target";;
    json-files)  "$q" --json-output --json-stream-data=file --json-stream-prefix="$d/s" "$SMALL" "$W/j.json";;
    split)       "$q" --static-id --split-pages "$SMALL" "$d/out.pdf";;
    stdout)      "$q" --static-id "$BIG" - > "$target";;
  esac 2> "$W/err"; rc=$?
  want=$(stat -c %s "$ref")
  if [ ! -e "$target" ]; then res=MISSING
  elif [ "$(sha "$target")" = "$new" ]; then res=complete
  elif [ ! -s "$target" ]; then res=EMPTY
  elif [ "$(sha "$target")" = "$(sha "$src")" ]; then res=original
  else res=CUT; fi
  local stray; stray=$(cd "$d" && ls -A | grep -v -x -e filler -e lost+found -e "$(basename "$target")" | tr '\n' ' ')
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' $run $fs $b $name "$real" $rc $res \
    "$(stat -c %s "$target" 2>/dev/null)" "$want" "${stray:--}" "$(tr '\n' '|' < "$W/err")" >> "$R"
}
"$BEFORE" --static-id "$BIG" "$W/ref-replace"; cp "$W/ref-replace" "$W/ref-plain"; cp "$W/ref-replace" "$W/ref-stdout"
"$BEFORE" --deterministic-id "$BIG" "$W/ref-replace-det"; cp "$W/ref-replace-det" "$W/ref-plain-det"
"$BEFORE" --static-id --linearize "$BIG" "$W/ref-replace-lin"; cp "$W/ref-replace-lin" "$W/ref-plain-lin"
"$BEFORE" --json-output "$BIG" "$W/ref-json"
"$BEFORE" --static-id "$SMALL" "$W/ref-replace-small"; cp "$W/ref-replace-small" "$W/ref-plain-small"
"$BEFORE" --static-id --split-pages "$SMALL" "$W/split.pdf"; mv "$W/split-1.pdf" "$W/ref-split"
"$BEFORE" --json-output --json-stream-data=file --json-stream-prefix="$W/s" "$SMALL" "$W/j.json"; ls "$W" | grep '^s-'; mv "$W/s-4" "$W/ref-json-files"
mkdir -p "$W/tmpfs" "$W/ext4"
sudo mount -t tmpfs -o size=8M,uid=$(id -u) tmpfs "$W/tmpfs"
truncate -s 32M "$W/img"; mkfs.ext4 -q -m 0 "$W/img"; sudo mount -o loop "$W/img" "$W/ext4"; sudo chown "$(id -u)" "$W/ext4"
stat -f "$W/tmpfs" "$W/ext4"
for run in 1 2; do for fs in tmpfs ext4; do for b in before after; do
  for name in replace-small replace replace-det replace-lin plain-small plain plain-det plain-lin json json-files split stdout; do
    s=$(stat -c %s "$W/ref-$name")
    for free in 0 4096 65536 $((s / 2 / 4096 * 4096)) $(((s - 1) / 4096 * 4096)) $((s + 262144)); do
      one $run $fs "$W/$fs" $b $name $free
    done
  done
done; done; done
sudo umount "$W/tmpfs" "$W/ext4"

# --- control: output of normal runs is the same before and after
R=$OUT/identical.tsv
printf 'file\toptions\tsame\texit before\texit after\n' > "$R"
same=0 diff=0
for f in minimal 11-pages inline-images lin2 good13 form-filled-by-acrobat pclm-in fax-decode-parms digitally-signed large-inline-image V4-aes; do
  [ -e "$D/$f.pdf" ] || { echo "no $f"; continue; }
  for o in "--static-id" "--deterministic-id" "--static-id --linearize" "--static-id --qdf" "--static-id --object-streams=generate" "--deterministic-id --linearize" "--json-output"; do
    for b in before after; do q=$BEFORE; [ $b = after ] && q=$AFTER
      pw=; [ $f = V4-aes ] && pw=--static-aes-iv
      "$q" $pw $o "$D/$f.pdf" "$W/o-$b" > "$W/log-$b" 2>&1; eval "rc_$b=$?"
    done
    if [ ! -s "$W/o-before" ]; then echo "no output: $f $o"; fi
    if cmp -s "$W/o-before" "$W/o-after"; then s=yes; same=$((same+1)); else s=NO; diff=$((diff+1)); fi
    printf '%s\t%s\t%s\t%s\t%s\n' $f "$o" $s $rc_before $rc_after >> "$R"
    rm -f "$W/o-before" "$W/o-after"
  done
done
echo "identical outputs: $same, different: $diff"
