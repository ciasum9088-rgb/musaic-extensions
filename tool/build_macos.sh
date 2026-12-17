#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
lab=$(cd "$root/../musaic/musaic_extension" && pwd)
mkdir -p "${1:-$root/dist}"
dist=$(cd "${1:-$root/dist}" && pwd)

(cd "$lab" && dart pub get)
for id in bodian spotify ytm netease kugou qq qishui; do
    project="$root/extensions/$id"
    package="$dist/$id.musaic"
    echo "Building $id"
    case "$id" in
        ytm)
            (cd "$lab" && dart run bin/extension.dart build "$project/source" "$package")
            ;;
        qishui)
            (cd "$lab" && dart run bin/extension.dart build "$project/direct_source" "$package")
            ;;
        bodian)
            (cd "$project" && dart pub get && dart run bin/extension.dart "$lab" "$package")
            ;;
        spotify)
            (cd "$project" && dart pub get && dart run bin/build.dart "$lab" token "$package")
            ;;
        *)
            (cd "$project" && dart pub get && dart run bin/build.dart "$lab" direct "$package")
            ;;
    esac
    (cd "$lab" && dart run bin/extension.dart inspect "$package")
done
echo "Verified all seven packages in $dist"
