#!/bin/sh
# sprt test the working tree against a base commit
#
#   scripts/sprt.sh                  working tree vs HEAD
#   scripts/sprt.sh abc123           working tree vs abc123
#   scripts/sprt.sh HEAD -5 0        non regression test
#   scripts/sprt.sh HEAD 0 10        looser bounds when expecting a big gain
#
# FASTCHESS, TC and CONCURRENCY can be set to change the defaults

set -e

base=${1:-HEAD}
elo0=${2:-0}
elo1=${3:-5}
fastchess=${FASTCHESS:-fastchess}
tc=${TC:-8+0.08}
concurrency=${CONCURRENCY:-10}

# unbalanced openings, white starts a bit better. each one is played with both colors
# so it evens out, and far fewer games end in a draw which makes tests much shorter
book=books/UHO_Lichess_4852_v1.epd

if [ ! -f $book ]
then
    mkdir -p books
    curl -sSLf -o books/book.zip https://github.com/official-stockfish/books/raw/master/UHO_Lichess_4852_v1.epd.zip
    unzip -oq books/book.zip -d books
    rm books/book.zip
fi

# build the base from a clean copy of that commit so local changes don't leak in
rm -rf build/sprt
mkdir -p build/sprt/base_src
git archive $base | tar -x -C build/sprt/base_src
make -s -C build/sprt/base_src
cp build/sprt/base_src/build/clever-girl2 build/sprt/base

make -s
cp build/clever-girl2 build/sprt/new

# < /dev/null so an old build without bench doesn't sit waiting for uci input
echo "base ($base) bench: $(build/sprt/base bench < /dev/null)"
echo "new bench:          $(build/sprt/new bench < /dev/null)"

$fastchess \
    -engine cmd=build/sprt/new name=new \
    -engine cmd=build/sprt/base name=base \
    -each tc=$tc option.Hash=16 \
    -openings file=$book format=epd order=random \
    -rounds 100000 -repeat -concurrency $concurrency -recover \
    -sprt elo0=$elo0 elo1=$elo1 alpha=0.05 beta=0.05 \
    -pgnout file=build/sprt/games.pgn \
    -config outname=build/sprt/config.json
