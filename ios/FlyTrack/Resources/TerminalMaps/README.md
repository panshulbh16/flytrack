Bundled terminal maps (DEL.geojson, BOM.geojson, …) go here.

Generate them with `node scripts/build-terminal-maps.mjs` (needs access to overpass-api.de),
which writes data/terminal-maps/*.geojson and copies them into this folder.
Until then the app shows "Terminal map not available yet".

This file keeps the folder in git, because Xcode fails the build
("The file “TerminalMaps” couldn’t be opened") when the folder reference points nowhere.
