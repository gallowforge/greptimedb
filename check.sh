#!/bin/bash
# Compares results.txt with what is expected: every check passes where
# "pass" is expected and every check fails where "fail" is expected.
set -u
bad=0
while read -r line; do
    eval "$line"
    for v in "$verify" "$curl_strict" "$curl_k" "$test"; do
        [ "$v" = skipped ] && continue
        if [ "$expected" = pass ] && [ "$v" != 0 ]; then bad=1; echo "NOT AS EXPECTED: $line"; break; fi
        if [ "$expected" = fail ] && [ "$v" = 0 ]; then bad=1; echo "NOT AS EXPECTED: $line"; break; fi
    done
done < "$RUNNER_TEMP/out/results.txt"
cat "$RUNNER_TEMP/out/results.txt"
[ "$bad" = 0 ] && echo "all cells as expected"
exit $bad
