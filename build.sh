#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
app="$PWD/Better Git.app"
cli_links=()
if [[ ${1:-} == --install-cli ]]; then
    target="$app/Contents/Helpers/bettergit"
    cli_links=("$HOME/.local/bin/bettergit" "$HOME/.local/bin/bgit")
    for link in "${cli_links[@]}"; do
        if [[ -e "$link" || -L "$link" ]]; then
            if [[ ! -L "$link" || $(readlink "$link") != "$target" ]]; then
                printf 'Existing command left untouched at %s\n' "$link" >&2
                exit 1
            fi
        fi
    done
    mkdir -p "$HOME/.local/bin"
fi

sdk=$(xcrun --sdk macosx --show-sdk-version)
swift build -c release -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$sdk"
bin=$(swift build -c release --show-bin-path)
stage=$(mktemp -d "$PWD/.build/bundle.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
contents="$stage/Better Git.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Resources"
cp "$bin/BetterGitApp" "$contents/MacOS/bettergit"
cp "$bin/bettergit" "$contents/Helpers/bettergit"
codesign --force --sign - "$contents/Helpers/bettergit"
cp Info.plist "$contents/"
for bundle in "$bin"/bettergit_*.bundle(N); do
    cp -R "$bundle" "$contents/Resources/"
done
if [[ -f AppIcon.icns ]]; then
    cp AppIcon.icns "$contents/Resources/"
    plutil -replace CFBundleIconFile -string AppIcon "$contents/Info.plist"
fi
plutil -lint "$contents/Info.plist"
codesign --force --sign - "$stage/Better Git.app"
codesign --verify --strict "$stage/Better Git.app"
if [[ -e "$app" ]]; then
    [[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == local.bettergit.app ]]
    mv "$app" "$stage/previous.app"
fi
if ! mv "$stage/Better Git.app" "$app"; then
    [[ ! -e "$stage/previous.app" ]] || mv "$stage/previous.app" "$app"
    exit 1
fi
printf '%s\n' "$app"
for link in "${cli_links[@]}"; do
    [[ -L "$link" ]] || ln -s "$target" "$link"
    printf '%s\n' "$link"
done
