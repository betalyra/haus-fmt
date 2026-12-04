#!/bin/sh
# The JVM binding's rules runner (spec/rules.md Appendix A): rule-runner.sh DIR N.
# It runs from the build's class directories; build them first:
#   (cd jvm && ./gradlew :haus:testClasses)
# Not part of the published library.
here=$(cd "$(dirname "$0")/.." && pwd)
build="$here/haus/build"
exec "${JAVA_HOME:+$JAVA_HOME/bin/}java" -XX:+UseSerialGC -XX:TieredStopAtLevel=1 \
  -cp "$build/classes/java/main:$build/resources/main:$build/classes/java/test" org.hausfmt.RuleRunner "$@"
