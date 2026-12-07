#!/usr/bin/env bash
# Verifies the build prerequisites and prints the fix for each failure, instead
# of a 200-line Zig build dump.
#
# Usage: scripts/doctor.sh [--quiet]   (--quiet prints only failures). Exit 1 on any.
set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"

quiet=0
[ "${1:-}" = "--quiet" ] && quiet=1

failures=0

# Fall back to the absolute path; mise is often missing from non-login shells.
mise_bin="mise"
command -v mise >/dev/null 2>&1 || mise_bin="${HOME}/.local/bin/mise"
has_mise() { command -v "${mise_bin}" >/dev/null 2>&1 || [ -x "${mise_bin}" ]; }

pass() { [ "${quiet}" -eq 1 ] || printf '  \033[32m✓\033[0m %s\n' "$1"; }
fail() {
  failures=$((failures + 1))
  printf '  \033[31m✗\033[0m %s\n' "$1" >&2
  printf '      fix: %s\n' "$2" >&2
}

[ "${quiet}" -eq 1 ] || printf '\033[1msupacode doctor\033[0m\n'

# 1. mise on PATH
if command -v mise >/dev/null 2>&1; then
  pass "mise on PATH"
elif [ -x "${HOME}/.local/bin/mise" ]; then
  fail "mise installed but not on PATH (~/.local/bin/mise)" \
    "echo 'eval \"\$(~/.local/bin/mise activate zsh)\"' >> ~/.zshrc && exec zsh"
else
  fail "mise not installed" "curl https://mise.run | sh"
fi

# 2. submodules
missing_sub=()
[ -f "${repo_root}/ThirdParty/ghostty/build.zig" ] || missing_sub+=("ThirdParty/ghostty")
[ -f "${repo_root}/ThirdParty/zmx/build.zig" ] || missing_sub+=("ThirdParty/zmx")
[ -f "${repo_root}/Resources/git-wt/wt" ] || missing_sub+=("Resources/git-wt")
if [ "${#missing_sub[@]}" -ne 0 ]; then
  fail "git submodules missing: ${missing_sub[*]}" "git submodule update --init --recursive"
elif submodule_status="$(git -C "${repo_root}" submodule status 2>/dev/null)" &&
  grep -q '^[+U]' <<<"${submodule_status}"; then
  # `+` is a checkout off its pin (e.g. after a pull moved it); `U` is a conflict.
  fail "git submodules out of date" "git submodule sync --recursive && git submodule update --init --recursive"
else
  pass "git submodules initialized"
fi

# 3. Xcode
developer_dir="$("${script_dir}/select-developer-dir.sh" 2>/dev/null)" || developer_dir=""
if [ -n "${developer_dir}" ]; then
  sdk="$(DEVELOPER_DIR="${developer_dir}" xcrun --sdk macosx --show-sdk-path 2>/dev/null)"
  pass "Xcode: ${developer_dir} ($(basename "${sdk:-unknown}"))"
elif installed_xcode="$(ls -d /Applications/Xcode*.app 2>/dev/null | head -1)" && [ -n "${installed_xcode}" ]; then
  installed_dir="${installed_xcode}/Contents/Developer"
  if installed_sdk="$(DEVELOPER_DIR="${installed_dir}" xcrun --sdk macosx --show-sdk-version 2>/dev/null)"; then
    fail "${installed_xcode} ships the macOS ${installed_sdk} SDK; the build needs 26.0 or newer" \
      "install a current Xcode from the App Store"
  else
    fail "${installed_xcode} is installed but not set up (license or first launch)" \
      "sudo DEVELOPER_DIR=${installed_dir} xcodebuild -license accept && sudo DEVELOPER_DIR=${installed_dir} xcodebuild -runFirstLaunch"
  fi
else
  fail "no Xcode found" "install Xcode from the App Store"
fi

# 4 and 5 need an Xcode to point at.
if [ -n "${developer_dir}" ]; then
  # 4. license / first launch
  if DEVELOPER_DIR="${developer_dir}" xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
    pass "Xcode license accepted & first launch complete"
  else
    fail "Xcode needs license / first launch (DEVELOPER_DIR alone won't work until done)" \
      "sudo DEVELOPER_DIR=${developer_dir} xcodebuild -license accept && sudo DEVELOPER_DIR=${developer_dir} xcodebuild -runFirstLaunch"
  fi

  # 5. Metal Toolchain. xcrun caches a negative tool lookup, so a freshly
  # downloaded toolchain can read as missing until the cache is killed.
  metal_installed() { DEVELOPER_DIR="${developer_dir}" xcrun metal --version >/dev/null 2>&1; }
  if metal_installed || { DEVELOPER_DIR="${developer_dir}" xcrun --kill-cache >/dev/null 2>&1; metal_installed; }; then
    pass "Metal Toolchain installed"
  else
    fail "Metal Toolchain missing (ghostty compiles Metal shaders)" \
      "sudo DEVELOPER_DIR=${developer_dir} xcodebuild -downloadComponent MetalToolchain"
  fi
fi

# 6. pinned mise tools
if has_mise; then
  missing_tools=()
  if [ -n "$("${mise_bin}" ls --missing --no-header zig)" ]; then
    missing_tools+=("zig")
  fi
  for tool in tuist swiftlint xcbeautify swift-format; do
    "${mise_bin}" which "${tool}" >/dev/null 2>&1 || missing_tools+=("${tool}")
  done
  if [ "${#missing_tools[@]}" -eq 0 ]; then
    pass "mise tools installed (zig, tuist, swiftlint, xcbeautify, swift-format)"
  else
    fail "mise tools missing: ${missing_tools[*]}" "mise install"
  fi
fi

# 7. msgfmt (GNU gettext). Ghostty shells out to msgfmt to compile its .po
# catalogs, which macOS does not ship. Run it, not just probe PATH, so a
# broken shim or a non-GNU command named msgfmt can't read as installed.
if msgfmt --version 2>/dev/null | grep -q "GNU gettext"; then
  pass "msgfmt available (GNU gettext)"
else
  fail "msgfmt missing or not GNU gettext (ghostty compiles .po catalogs)" \
    "brew install gettext && brew link --force gettext (or, without Homebrew: nix profile install nixpkgs#gettext)"
fi

# 8. fish. The remote-shell quoting tests run the generated ssh command through
# a real fish parser, because fish is the shell whose single-quote handling the
# quoting contract exists for.
if command -v fish >/dev/null 2>&1; then
  pass "fish available (remote-shell quoting tests)"
else
  fail "fish missing (make test runs the remote-shell quoting tests against it)" \
    "brew install fish (or, without Homebrew: nix profile install nixpkgs#fish)"
fi

if [ "${failures}" -gt 0 ]; then
  printf '\n\033[31m%d check(s) failed.\033[0m Fix the above, then re-run `make doctor`.\n' "${failures}" >&2
  exit 1
fi
[ "${quiet}" -eq 1 ] || printf '\n\033[32mAll checks passed.\033[0m\n'
exit 0
