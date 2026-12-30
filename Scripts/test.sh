#!/bin/bash
# A zero process exit code alone does not prove Swift Testing reached the end.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
scratch="$(mktemp -d "${TMPDIR:-/tmp}/TokenMeowTests.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export LC_ALL=C

reject() {
    echo "Test verification failed ($mode, $label): $1" >&2
    exit 1
}

verify_run() {
    local label="$1"
    shift
    local report="$scratch/$mode-$label.xml" valid count
    swift test --disable-automatic-resolution -c "$mode" --xunit-output "$report" "$@" || exit "$?"

    # Bash 3.2 can continue after a false standalone [[ ... ]] under set -e.
    # Check both the parser exit status and the XPath result explicitly.
    test -s "$report" || reject "missing or empty report"
    valid="$(/usr/bin/xmllint --nonet --xpath '
        boolean(/testsuites/testsuite/testcase)
        and count(//testcase) = count(/testsuites/testsuite/testcase)
        and not(//failure | //error | //skipped | //disabled)
        and not(//*[@failures != 0 or @errors != 0 or @skipped != 0 or @disabled != 0])
        and not(//testsuite[@tests != count(testcase)])
        and not(/testsuites[@tests != count(.//testcase)])
        and not(//testcase[not(normalize-space(@classname)) or not(normalize-space(@name))])
        and not(//testcase[@status="notrun" or @status="skipped" or @result="skipped"])
    ' "$report")" || reject "invalid XML or XPath error"
    test "$valid" = true || reject "failed, skipped or inconsistent xUnit report"

    # Read attribute values as XML, independently of order, quoting and wrapping.
    /usr/bin/xsltproc --nonet --novalid --nowrite - "$report" <<'XSL' > "$scratch/names" || reject "cannot extract test names"
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="text" encoding="UTF-8"/>
  <xsl:template match="/">
    <xsl:for-each select="/testsuites/testsuite/testcase">
      <xsl:if test="contains(concat(@classname, @name), '&#10;')">
        <xsl:message terminate="yes">Multiline test name</xsl:message>
      </xsl:if>
      <xsl:value-of select="concat(@classname, '/', @name, '&#10;')"/>
    </xsl:for-each>
  </xsl:template>
</xsl:stylesheet>
XSL
    sort "$scratch/names" > "$scratch/observed" || reject "cannot sort test names"
    swift test --disable-automatic-resolution -c "$mode" list --skip-build |
        sort > "$scratch/expected" || reject "test discovery failed"
    count="$(awk '!NF || seen[$0]++ { exit 1 } END { if (!NR) exit 1; print NR }' "$scratch/expected")" ||
        reject "empty or duplicate test list"
    diff -u "$scratch/expected" "$scratch/observed" || reject "test names differ from discovery"
    echo "$mode $label verified $count tests."
}

for mode in debug release; do
    verify_run default
    verify_run serial --skip-build --no-parallel
done
