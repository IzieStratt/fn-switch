#!/bin/sh
# Checks rule matching with stand-in processes. Changes no settings. Close Minecraft first.
set -u
cd "$(dirname "$0")"
./build.sh >/dev/null 2>&1 || { echo "build failed"; exit 1; }
bin=build/FnSwitch.app/Contents/MacOS/FnSwitch
tmp=$(mktemp -d)
pid=
failed=0
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$tmp"' EXIT

printf '#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n' > "$tmp/stub.c"
cc "$tmp/stub.c" -o "$tmp/java"

# expect <name> <wanted output> <config> <java arguments...>
expect() {
    name=$1 wanted=$2
    printf '%s' "$3" > "$tmp/config.json"
    shift 3
    "$tmp/java" "$@" &
    pid=$!
    sleep 0.5
    got=$(FNSWITCH_CONFIG="$tmp/config.json" "$bin" --check)
    kill "$pid"
    wait "$pid" 2>/dev/null
    pid=
    case $got in
        "$wanted"*) echo "ok   $name" ;;
        *) echo "FAIL $name: $got"; failed=1 ;;
    esac
}

mc='{"standardFunctionKeys":false,"rules":[{"name":"MC","minecraft":true}]}'
off='{"standardFunctionKeys":false,"rules":[{"name":"MC","minecraft":true,"enabled":false}]}'
# Made at run time, so no other process has them on its command line.
a="first$$" b="second$$"
cmd="{\"standardFunctionKeys\":false,\"rules\":[{\"name\":\"Cmd\",\"command\":[\"$a\",\"$b\"]}]}"
typo='{"standardFunctionKeys":false,"rules":[{"name":"MC","minecraft":true,"when":"focussed"}]}'

expect "Modrinth"           "active: MC"     "$mc" com.modrinth.theseus.MinecraftLaunch
expect "Prism"              "active: MC"     "$mc" org.prismlauncher.EntryPoint
expect "official launcher"  "active: MC"     "$mc" net.minecraft.client.main.Main
expect "Fabric"             "active: MC"     "$mc" net.fabricmc.loader.impl.launch.knot.KnotClient
expect "other launcher"     "active: MC"     "$mc" -cp lwjgl.jar:com/mojang/x.jar Main
expect "server ignored"     "no rule active" "$mc" -jar minecraft_server.jar nogui
expect "other Java ignored" "no rule active" "$mc" -jar something.jar
expect "disabled rule"      "no rule active" "$off" net.minecraft.client.main.Main
expect "command rule"       "active: Cmd"    "$cmd" "$a" "$b"
expect "command needs all"  "no rule active" "$cmd" "$a"
expect "typo rejected"      "Couldn't read"   "$typo" x
exit $failed
