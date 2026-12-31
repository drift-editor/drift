import os

version       = "0.2.6"
author        = "DriftTeam"
description   = "Drift - Lightweight IDE / text editor"
license       = "AGPL-3.0 or Commercial"
srcDir        = "src"
bin           = @["drift"]

requires "nim >= 2.2.12"
requires "chronos >= 4.2"
requires "https://github.com/elcritch/thetos >= 0.18.0"
requires "https://github.com/bung87/lsp_client >= 0.5.1"
requires "pixie >= 5.0.0"
requires "yaml"
requires "darwin"
requires "https://github.com/nim-lang/uirelays#724be1f303379d5be9fb0b1fb1a63ec25588b837"
requires "https://github.com/elcritch/dmon-nim#d46c83bdf268fa147f7fd111d7ff41374bb0a5bd"
requires "tinyfiledialogs"
requires "markdown >= 0.8.0"
requires "jsony >= 1.0.0"
requires "puppy >= 2.1"
requires "QRgen >= 3.1.0"
requires "unicodedb >= 0.14.0"
