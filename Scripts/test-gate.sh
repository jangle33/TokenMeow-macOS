#!/bin/bash
# Exercise the complete gate with a temporary SwiftPM stand-in. No package build.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
scratch="$(mktemp -d "${TMPDIR:-/tmp}/TokenMeowGate.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT

cat > "$scratch/swift" <<'RUNNER'
#!/bin/bash
set -eu
while [ "$#" -gt 0 ]; do
    case "$1" in
        list)
            case "$fixture" in
                empty-list) exit 0 ;;
                duplicate-list) printf 'Suite/a()\nSuite/a()\n'; exit 0 ;;
            esac
            printf 'Suite/a()\nSuite/b()\n'
            if [ "$fixture" = list-error ]; then exit 17; fi
            exit 0 ;;
        --xunit-output) report="$2"; break ;;
        *) shift ;;
    esac
done

a='<testcase classname="Suite" name="a()"/>'
b='<testcase name="b()" classname="Suite"/>'
summary='tests="2"'
case "$fixture" in
    absent) exit 0 ;;
    zero-bytes) : > "$report"; exit 0 ;;
    truncated) echo '<testsuites>' > "$report"; exit 0 ;;
    empty) a=; b=; summary='tests="0"' ;;
    missing) b=; summary='tests="1"' ;;
    duplicate|duplicate-list) b="$a" ;;
    unexpected) b='<testcase classname="Other" name="b()"/>' ;;
    nameless) b='<testcase classname="Suite"/>' ;;
    multiline) a='<testcase classname="Suite" name="a()&#10;Suite/b()"/>'; b=; summary='tests="1"' ;;
    not-run) b='<testcase classname="Suite" name="b()" status="notrun"/>' ;;
    failure|error|skipped)
        b="<testcase classname='Suite' name='b()'><$fixture/></testcase>" ;;
    summary-only) summary='tests="2" skipped="1"' ;;
    wrong-count) summary='tests="3"' ;;
esac
printf '<testsuites><testsuite %s>%s%s</testsuite></testsuites>\n' "$summary" "$b" "$a" > "$report"
if [ "$fixture" = runner-error ]; then exit 23; fi
exit 0
RUNNER
chmod 700 "$scratch/swift"

check() {
    local fixture="$1" expected="$2" status=0
    PATH="$scratch:$PATH" fixture="$fixture" /bin/bash ./Scripts/test.sh > "$scratch/output" 2>&1 || status=$?
    if [ "$status" -ne "$expected" ] || ! awk -v code="$status" '
        /verified/ { verified++ }
        END { exit (verified != (code == 0 ? 4 : 0)) }
    ' "$scratch/output"; then
        cat "$scratch/output" >&2
        echo "$fixture: expected exit $expected, got $status" >&2
        exit 1
    fi
    echo "$fixture: exit $status as expected"
}

check complete 0
for case_name in absent zero-bytes truncated empty missing duplicate unexpected nameless multiline not-run \
                 failure error skipped summary-only wrong-count empty-list duplicate-list list-error; do
    check "$case_name" 1
done
check runner-error 23
