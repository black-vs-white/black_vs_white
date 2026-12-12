// Cross-platform build runner for Black vs White.
//
// Usage:
//   odin run scripts -- <command>
//
// Run `odin run scripts -- help` for the list of available commands.
//
// Prerequisites (must be on your PATH):
//   - odin  (all commands)
//   - emcc  (web; from the emscripten SDK)
//   - cargo (gen-itch)
//   - butler (publish-itch)
package build_script

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Resolve the project root relative to this file,
// so the runner works no matter where it is invoked from.
PROJECT_ROOT :: #directory + ".."

EXE_NAME :: "black_vs_white.exe" when ODIN_OS == .Windows else "black_vs_white"

COMMON_FLAGS := []string {
	"-vet",
	"-vet-packages:main",
	"-strict-style",
	"-collection:sol=extern/sol",
}

// `filepath.join` that ignores allocation errors, for convenience
join :: proc(elems: ..string) -> string {
	joined, _ := filepath.join(elems)
	return joined
}

main :: proc() {
	if err := os.set_working_directory(PROJECT_ROOT); err != nil {
		fmt.eprintfln("Failed to change to project root %q: %v", PROJECT_ROOT, err)
		os.exit(1)
	}

	command := "" if len(os.args) < 2 else os.args[1]

	ok := false
	switch command {
	case "build":
		ok = build_desktop(debug = true)
	case "build-release":
		ok = build_desktop(debug = false)
	case "build-web":
		ok = build_web()
	case "run":
		ok = run_desktop(debug = true)
	case "run-release":
		ok = run_desktop(debug = false)
	case "gen-itch":
		ok = generate_itch_description()
	case "publish-itch":
		ok = publish_itch()
	case "help", "--help", "-h":
		usage()
		ok = true
	case "":
		usage()
	case:
		fmt.eprintfln("Unknown command: %q", command)
		usage()
	}

	os.exit(0 if ok else 1)
}

usage :: proc() {
	from_just := false
	if os.get_env("FROM_JUST", context.allocator) == "1" {
		from_just = true
	}

	fmt.printfln(
		`Black vs White build runner

Usage:
  %s <command>

Commands:
  build          Build a debug desktop executable into build/debug
  build-release  Build a release desktop executable (and copy assets) into build/release
  build-web      Build the release web version into build/web (requires emcc on your PATH)
  run            Build and run the debug desktop executable
  run-release    Build and run the release desktop executable
  gen-itch       Generate publish/GENERATED.html from the publish markdown files (requires cargo)
  publish-itch   Build and publish the web version to itch.io (requires emcc and butler)
  help           Show this help

Environment variables:
  ALLOW_CONFIG_OVERRIDE   Allow config overrides in release builds (default: false)
  ITCH_USER               itch.io account or organization
  ITCH_GAME               itch.io project name
  ITCH_TAG                Butler channel to publish to`,
		from_just ? "just" : "odin run scripts --",
	)
}

build_desktop :: proc(debug: bool) -> bool {
	out_dir := join("build", "debug" if debug else "release")
	make_dir(out_dir) or_return

	cmd := make([dynamic]string)
	append(&cmd, "odin", "build", "src/main_desktop")

	if debug {
		append(&cmd, "-debug", "-define:STA_FILTER_STDLIB=false")
	} else {
		allow_config_override := os.get_env("ALLOW_CONFIG_OVERRIDE", context.allocator)
		if allow_config_override == "" {
			allow_config_override = "false"
		}
		append(&cmd, "-o:speed")
		append(&cmd, fmt.aprintf("-define:ALLOW_CONFIG_OVERRIDE=%s", allow_config_override))
	}

	when ODIN_OS == .Windows {
		// hide the console window in release builds and use the faster RAD linker
		if debug {
			append(&cmd, "-subsystem:console")
		} else {
			append(&cmd, "-subsystem:windows", "-linker:radlink")
		}
	}

	append(&cmd, ..COMMON_FLAGS)
	append(&cmd, fmt.aprintf("-out:%s", join(out_dir, EXE_NAME)))

	run(..cmd[:]) or_return

	if !debug {
		// release builds get distributed, so bundle the assets next to the executable
		copy_dir(join(out_dir, "assets"), "assets") or_return
	}

	fmt.printfln("Desktop build created in %s", out_dir)
	return true
}

run_desktop :: proc(debug: bool) -> bool {
	build_desktop(debug) or_return
	exe_path := join("build", "debug" if debug else "release", EXE_NAME)
	return run(exe_path)
}

build_web :: proc() -> bool {
	out_dir := join("build", "web")
	make_dir(out_dir) or_return

	cmd := make([dynamic]string)
	append(
		&cmd,
		"odin",
		"build",
		"src/main_web",
		"-o:speed",
		"-target:js_wasm32",
		"-build-mode:obj",
		// Note RAYLIB_WASM_LIB=env.o -- env.o is an internal WASM object file. You can
		// see how RAYLIB_WASM_LIB is used inside <odin>/vendor/raylib/raylib.odin.
		//
		// The emcc call will be fed the actual raylib library file. That stuff will end
		// up in env.o
		"-define:RAYLIB_WASM_LIB=env.o",
		"-define:RAYGUI_WASM_LIB=env.o",
	)
	append(&cmd, ..COMMON_FLAGS)
	append(&cmd, fmt.aprintf("-out:%s", join(out_dir, "game")))

	run(..cmd[:]) or_return

	odin_root := capture("odin", "root") or_return
	odin_root = strings.trim_space(odin_root)

	copy_file(
		join(out_dir, "odin.js"),
		join(odin_root, "core", "sys", "wasm", "js", "odin.js"),
	) or_return

	wasm_obj := join(out_dir, "game.wasm")

	// index_template.html contains the javascript code that calls the procedures in
	// src/main_web/main_web.odin
	//
	// For debugging: Add `-g` to `emcc` (gives better error callstack in chrome)
	run(
		"emcc",
		"-O3",
		"-o",
		join(out_dir, "index.html"),
		wasm_obj,
		join(odin_root, "vendor", "raylib", "wasm", "libraylib.web.a"),
		join(odin_root, "vendor", "raylib", "wasm", "libraygui.a"),
		"-sUSE_GLFW=3",
		"-sEXPORTED_RUNTIME_METHODS=requestFullscreen",
		"-sWARN_ON_UNDEFINED_SYMBOLS=0",
		"-sASSERTIONS",
		"--shell-file",
		"src/main_web/index_template.html",
		"--preload-file",
		"assets",
		"-sALLOW_MEMORY_GROWTH=1",
		"-sINITIAL_HEAP=16777216",
		"-sSTACK_SIZE=65536",
	) or_return

	if err := os.remove(wasm_obj); err != nil {
		fmt.eprintfln("Failed to remove %q: %v", wasm_obj, err)
		return false
	}

	fmt.printfln("Web build created in %s", out_dir)
	return true
}

generate_itch_description :: proc() -> bool {
	run(
		"cargo",
		"run",
		"--manifest-path",
		"publish/helper/Cargo.toml",
		"--",
		"-a",
		"assets/ATTRIBUTIONS.txt",
		"-o",
		"publish/GENERATED.html",
		"publish/DISCLAIMER.md",
		"publish/DESCRIPTION.md",
	) or_return

	fmt.println("Generated publish/GENERATED.html")
	return true
}

publish_itch :: proc() -> bool {
	itch_user := os.get_env("ITCH_USER", context.allocator)
	itch_game := os.get_env("ITCH_GAME", context.allocator)
	itch_tag := os.get_env("ITCH_TAG", context.allocator)

	missing := make([dynamic]string)
	if itch_user == "" {
		append(&missing, "ITCH_USER")
	}
	if itch_game == "" {
		append(&missing, "ITCH_GAME")
	}
	if itch_tag == "" {
		append(&missing, "ITCH_TAG")
	}
	if len(missing) > 0 {
		fmt.eprintfln("Missing required environment variables: %s", strings.join(missing[:], ", "))
		fmt.eprintln(`Create a .env file in the project root containing:
ITCH_USER=your-itch-username
ITCH_GAME=your-game-name
ITCH_TAG=your-butler-channel`)
		fmt.eprintln("Run this command through `just publish-itch` to load the .env file.")
		return false
	}

	build_web() or_return
	destination := fmt.aprintf("%s/%s:%s", itch_user, itch_game, itch_tag)
	return run("butler", "push", "build/web", destination)
}

// Runs a command, forwarding its output to the console.
run :: proc(command: ..string) -> bool {
	name := command[0]
	fmt.printfln("> %s", strings.join(command, " "))

	command := command
	when ODIN_OS == .Windows {
		// some tools (e.g. emcc) are batch files, which can only be started through cmd
		full := make([dynamic]string)
		append(&full, "cmd", "/c")
		append(&full, ..command)
		command = full[:]
	}

	process, start_err := os.process_start(
		{command = command, stdout = os.stdout, stderr = os.stderr},
	)
	if start_err != nil {
		fmt.eprintfln(
			"Failed to start %q: %v (is it installed and on your PATH?)",
			name,
			start_err,
		)
		return false
	}

	state, wait_err := os.process_wait(process)
	if wait_err != nil {
		fmt.eprintfln("Failed to wait for %q: %v", name, wait_err)
		return false
	}
	if state.exit_code != 0 {
		fmt.eprintfln("%q failed with exit code %v", name, state.exit_code)
		return false
	}
	return true
}

// Runs a command and returns its standard output.
capture :: proc(command: ..string) -> (output: string, ok: bool) {
	state, stdout, stderr, err := os.process_exec({command = command}, context.allocator)
	if err != nil {
		fmt.eprintfln("Failed to run %q: %v (is it installed and on your PATH?)", command[0], err)
		return "", false
	}
	if state.exit_code != 0 {
		fmt.eprintfln("%q failed with exit code %v:", command[0], state.exit_code)
		fmt.eprintln(string(stderr))
		return "", false
	}
	return string(stdout), true
}

make_dir :: proc(path: string) -> bool {
	if err := os.make_directory_all(path); err != nil && err != .Exist {
		fmt.eprintfln("Failed to create directory %q: %v", path, err)
		return false
	}
	return true
}

copy_file :: proc(dst, src: string) -> bool {
	if err := os.copy_file(dst, src); err != nil {
		fmt.eprintfln("Failed to copy %q to %q: %v", src, dst, err)
		return false
	}
	return true
}

copy_dir :: proc(dst, src: string) -> bool {
	make_dir(dst) or_return

	infos, err := os.read_all_directory_by_path(src, context.allocator)
	if err != nil {
		fmt.eprintfln("Failed to read directory %q: %v", src, err)
		return false
	}

	for info in infos {
		dst_path := join(dst, info.name)
		if info.type == .Directory {
			copy_dir(dst_path, info.fullpath) or_return
		} else {
			copy_file(dst_path, info.fullpath) or_return
		}
	}
	return true
}
