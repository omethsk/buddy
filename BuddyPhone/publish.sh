#!/bin/zsh
# Builds the phone app and puts it where Buddy on the Mac offers it to your phone (and in Downloads).
# Bump versionCode in app/build.gradle.kts first, or phones won't see it as new.
set -e
cd "${0:A:h}"
[ -z "$JAVA_HOME" ] && JAVA_HOME=$(ls -d /private/tmp/claude-*/*/*/scratchpad/jdk/*/Contents/Home 2>/dev/null | tail -1)
export JAVA_HOME
./gradlew -q assembleRelease
code=$(grep -o 'versionCode = [0-9]*' app/build.gradle.kts | grep -o '[0-9]*')
name=$(grep -o 'versionName = "[^"]*"' app/build.gradle.kts | cut -d'"' -f2)
cp app/build/outputs/apk/release/app-release.apk ../Buddy.apk
cp ../Buddy.apk ~/Downloads/Buddy.apk
printf '{"versionCode": %s, "versionName": "%s"}\n' "$code" "$name" > ../Buddy.apk.json
echo "Published Buddy $name ($code)"
