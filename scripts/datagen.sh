#!/bin/sh
# run self-play datagen on several processes at once
#
#   scripts/datagen.sh gen1 20000          20000 games per process into data/gen1/
#
# each process gets its own seed and file. PROCESSES changes how many run (default 10).
# running it again with the same name and settings adds the same games again, so
# give every run its own name

set -e

name=$1
games=${2:-20000}
processes=${PROCESSES:-10}

if [ -z "$name" ]
then
    echo "usage: scripts/datagen.sh <name> [games per process]"
    exit 1
fi

make -s
mkdir -p data/$name
cp build/clever-girl2 data/$name/clever-girl2

i=1
while [ $i -le $processes ]
do
    # seeds differ per run name so two runs never play the same games
    seed=$(printf '%s %s' "$name" "$i" | cksum | cut -d ' ' -f 1)
    data/$name/clever-girl2 datagen data/$name/part$i.txt $games $seed > data/$name/log$i.txt &
    i=$((i + 1))
done

wait
cat data/$name/part*.txt | wc -l
