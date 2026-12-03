#!/bin/sh
# usage: run.sh <kotlinc bin dir>
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$HERE/../../app/src/main/kotlin/com/fqapp/fqapp
OUT=$(mktemp -d)
mkdir "$OUT/stubs" "$OUT/classes"
javac -nowarn -d "$OUT/stubs" $(find "$HERE/stubs" -name '*.java')
"$1/kotlinc" -jvm-target 17 -d "$OUT/classes" -cp "$OUT/stubs" \
  "$SRC/GattOperationQueue.kt" "$SRC/BleLinkPolicy.kt" "$SRC/DirectBluetoothManager.kt" "$HERE/Harness.kt"
STD=$(dirname "$1")/lib/kotlin-stdlib.jar
java -cp "$OUT/classes:$OUT/stubs:$STD" com.fqapp.fqapp.HarnessKt
