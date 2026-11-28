#!/usr/bin/env bash
# rbx_check.sh - the pre-commit / pre-publish gate for pfs-roblox (docs/ARCHITECTURE.md section 7).
#
# Order: tools -> stylua -> selene -> sourcemap + luau-lsp -> lune tests -> rojo build -> safety
# gates -> mesh gate -> agent copies -> summary. Any FAIL makes the exit code non-zero.
#
# Usage (bash, Git Bash, WSL):
#   bash scripts/rbx_check.sh                   # everything, all games except games/_*
#   bash scripts/rbx_check.sh --fast            # skip rojo build
#   bash scripts/rbx_check.sh --game <slug>     # analyze/build only games/<slug> (+ packages)
#   bash scripts/rbx_check.sh --include-templates
#   bash scripts/rbx_check.sh --fix             # stylua writes instead of --check
#
# Tools come from rokit (shims on PATH inside the repo) or from a PATH you export yourself.
# The script never installs anything. Python 3.11+ is needed for the safety, mesh and agent-copy gates.

set -u
set -o pipefail

FAST=0
GAME=""
INCLUDE_TEMPLATES=0
FIX=0
while [ $# -gt 0 ]; do
	case "$1" in
	--fast) FAST=1 ;;
	--game)
		shift
		GAME="${1:-}"
		;;
	--game=*) GAME="${1#--game=}" ;;
	--include-templates) INCLUDE_TEMPLATES=1 ;;
	--fix) FIX=1 ;;
	-h | --help)
		sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
		exit 0
		;;
	*)
		echo "unknown flag: $1" >&2
		exit 2
		;;
	esac
	shift
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2

# ---------------------------------------------------------------------------------------------
# reporting helpers
# ---------------------------------------------------------------------------------------------
STEP_NAMES=()
STEP_STATUS=()
STEP_NOTES=()
FAILS=0
START_ALL=$(date +%s)

record() { # name status note
	STEP_NAMES+=("$1")
	STEP_STATUS+=("$2")
	STEP_NOTES+=("$3")
	case "$2" in
	FAIL) FAILS=$((FAILS + 1)) ;;
	esac
	printf '%-5s %-28s %s\n' "$2" "$1" "$3"
}

have() { command -v "$1" >/dev/null 2>&1; }

PY=""
if have python3; then PY=python3; elif have python; then PY=python; elif have py; then PY="py -3"; fi

# Games to analyze/build. Skip games/_* unless --include-templates; honor --game.
GAMES=()
if [ -d games ]; then
	for d in games/*/; do
		[ -d "$d" ] || continue
		slug="$(basename "$d")"
		[ -f "$d/default.project.json" ] || continue
		case "$slug" in
		_*) [ "$INCLUDE_TEMPLATES" = 1 ] || continue ;;
		esac
		if [ -n "$GAME" ] && [ "$slug" != "$GAME" ]; then
			case "$slug" in _*) [ "$INCLUDE_TEMPLATES" = 1 ] || continue ;; *) continue ;; esac
		fi
		GAMES+=("$slug")
	done
fi

echo "== pfs-roblox rbx_check  (root: $ROOT)"
echo "   games: ${GAMES[*]:-<none>}   fast=$FAST fix=$FIX templates=$INCLUDE_TEMPLATES"
echo

# ---------------------------------------------------------------------------------------------
# a. tool presence + versions
# ---------------------------------------------------------------------------------------------
TOOLS_OK=1
for t in rojo luau-lsp selene stylua lune; do
	if have "$t"; then
		v="$("$t" --version 2>/dev/null | head -n1)"
		printf '      %-9s %s\n' "$t" "$v"
	else
		printf '      %-9s MISSING (run: rokit install)\n' "$t"
		TOOLS_OK=0
	fi
done
if [ -n "$PY" ]; then
	printf '      %-9s %s\n' python "$($PY --version 2>&1 | head -n1)"
else
	printf '      %-9s MISSING (safety + mesh gates need Python 3.11+)\n' python
	TOOLS_OK=0
fi
if [ "$TOOLS_OK" = 1 ]; then record "tools" PASS "all present"; else record "tools" FAIL "missing tools"; fi

# ---------------------------------------------------------------------------------------------
# b. stylua
# ---------------------------------------------------------------------------------------------
STYLUA_TARGETS=()
for p in packages games scripts; do [ -d "$p" ] && STYLUA_TARGETS+=("$p"); done
STYLUA_GLOBS=(--glob '**/*.luau' --glob '!**/vendor/**')
if [ -f .styluaignore ]; then
	while IFS= read -r line; do
		line="${line%%#*}"
		line="$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
		[ -n "$line" ] && STYLUA_GLOBS+=(--glob "!$line")
	done <.styluaignore
fi
if have stylua && [ ${#STYLUA_TARGETS[@]} -gt 0 ]; then
	if [ "$FIX" = 1 ]; then
		if stylua "${STYLUA_GLOBS[@]}" "${STYLUA_TARGETS[@]}"; then record "stylua (write)" PASS "formatted"; else record "stylua (write)" FAIL "stylua error"; fi
	else
		out="$(stylua --check --output-format Summary "${STYLUA_GLOBS[@]}" "${STYLUA_TARGETS[@]}" 2>&1)"
		rc=$?
		if [ $rc -eq 0 ]; then
			record "stylua --check" PASS "clean"
		else
			echo "$out" | head -n 40
			record "stylua --check" FAIL "unformatted files (run --fix)"
		fi
	fi
else
	record "stylua --check" SKIP "stylua or targets missing"
fi

# ---------------------------------------------------------------------------------------------
# c. selene (root std roblox for packages/games; lune std for scripts + core tests)
# ---------------------------------------------------------------------------------------------
run_selene() { # label dir-to-cd targets...
	local label="$1" dir="$2"
	shift 2
	local targets=()
	for t in "$@"; do [ -e "$dir/$t" ] && targets+=("$t"); done
	if [ ${#targets[@]} -eq 0 ]; then
		record "$label" SKIP "nothing to lint yet"
		return
	fi
	local out rc
	out="$(cd "$dir" && selene --display-style=Quiet --no-summary "${targets[@]}" 2>&1 | grep -v 'Roblox standard library\|Using the cached one')"
	rc=$?
	# selene exits 1 on warnings too; vendor/ warnings are tolerated, anything else fails.
	local real
	real="$(echo "$out" | grep -E '^[^ ].*:[0-9]+:[0-9]+: (error|warning)' | grep -v '/vendor/' || true)"
	if [ -z "$real" ]; then
		record "$label" PASS "0 lints (vendor warnings ignored)"
	else
		echo "$real" | head -n 60
		record "$label" FAIL "$(echo "$real" | wc -l | tr -d ' ') lints"
	fi
}
if have selene; then
	ROBLOX_TARGETS=(packages/core/src packages/ui/src)
	for g in "${GAMES[@]}"; do ROBLOX_TARGETS+=("games/$g/src"); done
	run_selene "selene (roblox std)" . "${ROBLOX_TARGETS[@]}"
	run_selene "selene scripts (lune)" scripts .
	run_selene "selene core tests (lune)" packages/core/tests .
else
	record "selene" SKIP "selene missing"
fi

# ---------------------------------------------------------------------------------------------
# d. sourcemap + luau-lsp analyze
# ---------------------------------------------------------------------------------------------
DEFS=".luau/globalTypes.d.luau"
if have rojo && have luau-lsp && [ -f "$DEFS" ]; then
	if rojo sourcemap --absolute packages/core/default.project.json -o sourcemap.json >/dev/null 2>&1; then
		CORE_TARGETS=()
		for p in packages/core/src packages/ui/src; do
			if [ -d "$p" ] && find "$p" -name '*.luau' -not -path '*/vendor/*' | grep -q .; then CORE_TARGETS+=("$p"); fi
		done
		if [ ${#CORE_TARGETS[@]} -gt 0 ]; then
			out="$(luau-lsp analyze --definitions="$DEFS" --sourcemap=sourcemap.json --base-luaurc=.luaurc --ignore '**/vendor/**' "${CORE_TARGETS[@]}" 2>&1)"
			rc=$?
			out="$(echo "$out" | grep -v '^\[INFO\]\|^\[WARN\] client does not allow')"
			if [ $rc -eq 0 ]; then
				record "luau-lsp core+ui" PASS "typecheck clean"
			else
				echo "$out" | head -n 60
				record "luau-lsp core+ui" FAIL "$(echo "$out" | grep -c 'Error\|Unknown\|Lint') diagnostics"
			fi
		else
			record "luau-lsp core+ui" SKIP "no non-vendor .luau yet"
		fi
	else
		record "luau-lsp core+ui" FAIL "rojo sourcemap failed for packages/core/default.project.json"
	fi
	for g in "${GAMES[@]}"; do
		gd="games/$g"
		if ! find "$gd/src" -name '*.luau' 2>/dev/null | grep -q .; then
			record "luau-lsp $g" SKIP "no .luau under $gd/src"
			continue
		fi
		# run from inside the game dir so sourcemap-relative paths resolve for luau-lsp
		out="$(cd "$gd" && rojo sourcemap --absolute default.project.json -o sourcemap.json 2>&1)"
		if [ $? -ne 0 ]; then
			echo "$out" | head -n 20
			record "luau-lsp $g" FAIL "rojo sourcemap failed"
			continue
		fi
		out="$(cd "$gd" && luau-lsp analyze --definitions="../../$DEFS" --sourcemap=sourcemap.json --base-luaurc=../../.luaurc --ignore '**/vendor/**' src 2>&1)"
		rc=$?
		out="$(echo "$out" | grep -v '^\[INFO\]\|^\[WARN\] client does not allow')"
		if [ $rc -eq 0 ]; then record "luau-lsp $g" PASS "typecheck clean"; else
			echo "$out" | head -n 60
			record "luau-lsp $g" FAIL "diagnostics"
		fi
	done
else
	record "luau-lsp" SKIP "rojo/luau-lsp/$DEFS missing"
fi

# ---------------------------------------------------------------------------------------------
# e. lune tests
# ---------------------------------------------------------------------------------------------
if have lune && [ -f scripts/test.luau ]; then
	out="$(lune run scripts/test 2>&1)"
	rc=$?
	echo "$out" | tail -n 20
	if [ $rc -eq 0 ]; then record "lune tests" PASS "$(echo "$out" | grep -m1 '^tests:' )"; else record "lune tests" FAIL "$(echo "$out" | grep -m1 '^tests:' )"; fi
else
	record "lune tests" SKIP "lune or scripts/test.luau missing"
fi

# ---------------------------------------------------------------------------------------------
# f. rojo build each game
# ---------------------------------------------------------------------------------------------
if [ "$FAST" = 1 ]; then
	record "rojo build" SKIP "--fast"
elif have rojo; then
	mkdir -p build
	if [ ${#GAMES[@]} -eq 0 ]; then record "rojo build" SKIP "no games with default.project.json"; fi
	for g in "${GAMES[@]}"; do
		out="$(rojo build "games/$g/default.project.json" -o "build/$g.rbxl" 2>&1)"
		if [ $? -eq 0 ] && [ -s "build/$g.rbxl" ]; then
			record "rojo build $g" PASS "build/$g.rbxl ($(wc -c <"build/$g.rbxl") bytes)"
		else
			echo "$out" | head -n 20
			record "rojo build $g" FAIL "see output"
		fi
	done
else
	record "rojo build" SKIP "rojo missing"
fi

# ---------------------------------------------------------------------------------------------
# g. safety gates
# ---------------------------------------------------------------------------------------------
if [ -n "$PY" ]; then
	SG_ARGS=()
	[ "$INCLUDE_TEMPLATES" = 1 ] && SG_ARGS+=(--include-templates)
	[ -n "$GAME" ] && SG_ARGS+=(--game "$GAME")
	out="$($PY -I scripts/checks/safety_gate.py "${SG_ARGS[@]}" 2>&1)"
	rc=$?
	echo "$out" | grep -v '^safety_gate:' | head -n 80
	summary="$(echo "$out" | grep '^safety_gate:' | sed 's/^safety_gate: //')"
	if [ $rc -eq 0 ]; then record "safety gates" PASS "$summary"; else record "safety gates" FAIL "$summary"; fi
else
	record "safety gates" SKIP "python missing"
fi

# ---------------------------------------------------------------------------------------------
# h. mesh triangle gate
# ---------------------------------------------------------------------------------------------
if [ -n "$PY" ]; then
	if [ -d assets ]; then
		out="$($PY -I scripts/checks/mesh_gate.py assets 2>&1)"
		rc=$?
		echo "$out" | grep -v '^mesh_gate:' | head -n 40
		summary="$(echo "$out" | grep '^mesh_gate:' | sed 's/^mesh_gate: //')"
		if [ $rc -eq 0 ]; then record "mesh gate" PASS "$summary"; else record "mesh gate" FAIL "$summary"; fi
	else
		record "mesh gate" SKIP "no assets/ directory"
	fi
else
	record "mesh gate" SKIP "python missing"
fi

# ---------------------------------------------------------------------------------------------
# i. agent copies: AGENTS.md, .agents/skills and .codex/agents match their Claude originals
# ---------------------------------------------------------------------------------------------
if [ -n "$PY" ]; then
	out="$($PY -I scripts/checks/agent_mirror.py 2>&1)"
	rc=$?
	echo "$out" | grep -v '^agent_mirror:' | head -n 60
	summary="$(echo "$out" | grep '^agent_mirror:' | sed 's/^agent_mirror: //')"
	if [ $rc -eq 0 ]; then record "agent copies" PASS "$summary"; else record "agent copies" FAIL "$summary"; fi
else
	record "agent copies" SKIP "python missing"
fi

# ---------------------------------------------------------------------------------------------
# j. summary
# ---------------------------------------------------------------------------------------------
echo
echo "== summary ($(( $(date +%s) - START_ALL ))s)"
printf '   %-6s %-28s %s\n' STATUS STEP NOTE
i=0
while [ $i -lt ${#STEP_NAMES[@]} ]; do
	printf '   %-6s %-28s %s\n' "${STEP_STATUS[$i]}" "${STEP_NAMES[$i]}" "${STEP_NOTES[$i]}"
	i=$((i + 1))
done
echo
if [ "$FAILS" -eq 0 ]; then
	echo "RESULT: PASS"
	exit 0
else
	echo "RESULT: FAIL ($FAILS step(s))"
	exit 1
fi
