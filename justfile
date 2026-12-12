set dotenv-load

export FROM_JUST := "1"

@default:
    just help

@build:
    odin run scripts -- build

@build-release:
    odin run scripts -- build-release

@build-web:
    odin run scripts -- build-web

@run:
    odin run scripts -- run

@run-release:
    odin run scripts -- run-release

@gen-itch:
    odin run scripts -- gen-itch

@publish-itch:
    odin run scripts -- publish-itch

@help:
    odin run scripts -- help
