#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
npm ci --ignore-scripts --no-audit --no-fund
node_modules/.bin/esbuild entry.mjs --bundle --minify --format=iife --target=safari18 --legal-comments=inline --outfile=../../Packages/AgentRuntime/Sources/AgentRuntime/Resources/CreativeRuntime/creative-runtime.js
cp node_modules/three/LICENSE ../../Packages/AgentRuntime/Sources/AgentRuntime/Resources/CreativeRuntime/THREE-LICENSE.txt
