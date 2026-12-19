#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=.build/site
mkdir -p "$out/assets"
cp site/{.nojekyll,index.html,style.css,app.js,portside.png} "$out/"
cp Docs/{services,project,activity,ports,startup}.png "$out/assets/"
echo "Static site ready in $out"
