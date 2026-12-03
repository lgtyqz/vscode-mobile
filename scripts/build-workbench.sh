#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
tag=1.96.4
revision=cd4ee3b1c348a13bafd8f9ad8060705f6d4b9cba
mkdir -p .build
src="${CODE_OSS_SOURCE:-$root/.build/code-oss-$tag}"
if [[ ! -d "$src/.git" ]]; then
    git clone --depth 1 --branch "$tag" https://github.com/microsoft/vscode.git "$src"
fi
[[ "$(git -C "$src" rev-parse HEAD)" == "$revision" ]] || { echo "Expected Code - OSS $tag ($revision)" >&2; exit 1; }
cd "$src"
if [[ ! -f node_modules/.bin/gulp || ! -f build/node_modules/esbuild/package.json ]]; then
    export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf GIT_CONFIG_VALUE_0=ssh://git@github.com/
    npm ci --ignore-scripts --no-audit
    npm ci --ignore-scripts --no-audit --prefix build
fi
mkdir -p .build/web/extensions
python3 "$root/scripts/prepare-workbench.py" "$root" "$src"
npm run gulp mobile-transpile
npm run gulp bundle-vscode-web

web="$root/.build/workbench"
stage="$(mktemp -d "$root/.build/workbench.XXXXXXXX")"
trap 'if [[ -n "${stage:-}" && -d "$stage" ]]; then find "$stage" -depth -delete; fi' EXIT
mkdir -p "$stage/out" "$stage/node_modules"
rsync -a --exclude='*.map' out-vscode-web/ "$stage/out/"
rsync -a .build/web/extensions/ "$stage/extensions/"
cp "$root"/Workbench/{index.html,compat.js,mobile.css,definition-worker.js} "$stage/"
cp node_modules/typescript/lib/typescript.js "$stage/typescript.js"
cp node_modules/typescript/LICENSE.txt "$stage/typescript-LICENSE.txt"
if [[ ! -f "$stage/out/nls.messages.js" ]]; then
    printf 'globalThis._VSCODE_NLS_LANGUAGE = "en";\n' > "$stage/out/nls.messages.js"
fi
cp LICENSE.txt "$stage/CODE-OSS-LICENSE.txt"
cp ThirdPartyNotices.txt "$stage/ThirdPartyNotices.txt"
node -p "Object.keys(require('./remote/web/package.json').dependencies).join('\n')" | while IFS= read -r package; do
    mkdir -p "$stage/node_modules/$(dirname "$package")"
    rsync -a --exclude='*.map' "node_modules/$package/" "$stage/node_modules/$package/"
done
if [[ -d "$web" ]]; then
    rsync -a --delete "$stage/" "$web/"
else
    mv "$stage" "$web"
fi
echo "Bundled Code - OSS in $web"
