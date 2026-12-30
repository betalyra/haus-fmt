#!/bin/sh
# The JVM binding's rules runner (test-suite/rules/formats.md, Appendix A): rule-runner.sh DIR N.
# It runs from the build's class directories; build them first:
#   (cd jvm && ./gradlew :haus:testClasses)
# Not part of the published library. HAUS_JVM_OPTIMIZE=1: with the JVM's full
# optimizer, for measuring; without, it starts faster.
here=$(cd "$(dirname "$0")/.." && pwd)
build="$here/haus/build"
tier=-XX:TieredStopAtLevel=1
[ -z "${HAUS_JVM_OPTIMIZE:-}" ] || tier=
exec "${JAVA_HOME:+$JAVA_HOME/bin/}java" -XX:+UseSerialGC $tier \
  -cp "$build/classes/java/main:$build/resources/main:$build/classes/java/test" org.hausfmt.RuleRunner "$@"
