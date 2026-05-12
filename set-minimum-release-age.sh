#!/usr/bin/env bash
# Interactive helper: set minimum package age / release-delay style options
# for npm, pnpm, Yarn Berry, pip (26+), and uv.

set -euo pipefail

DEFAULT_DAYS=14

if [[ -t 1 ]]; then
  BOLD='\033[1m'
  DIM='\033[2m'
  RED='\033[31m'
  GREEN='\033[32m'
  YELLOW='\033[33m'
  CYAN='\033[36m'
  RESET='\033[0m'
else
  BOLD='' DIM='' RED='' GREEN='' YELLOW='' CYAN='' RESET=''
fi

say() { printf '%b\n' "$*"; }
info() { say "${CYAN}${*}${RESET}"; }
ok() { say "${GREEN}${*}${RESET}"; }
warn() { say "${YELLOW}${*}${RESET}"; }
err() { say "${RED}${*}${RESET}" >&2; }
title() { say "${BOLD}${*}${RESET}"; }

prompt_default() {
  local __prompt="$1"
  local __default="$2"
  local __var="$3"
  local __input
  read -r -p "${__prompt} [${__default}]: " __input || true
  if [[ -z "${__input}" ]]; then
    printf -v "${__var}" '%s' "${__default}"
  else
    printf -v "${__var}" '%s' "${__input}"
  fi
}

is_positive_int() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

days_to_utc_iso() {
  local d="$1"
  if date --version >/dev/null 2>&1; then
    date -u -d "-${d} days" '+%Y-%m-%dT%H:%M:%SZ'
  else
    date -u -v-"${d}"d '+%Y-%m-%dT%H:%M:%SZ'
  fi
}

pip_user_config_path() {
  if [[ "$(uname -s)" == "Darwin" ]]; then
    local lib="${HOME}/Library/Application Support/pip"
    if [[ -d "${lib}" ]]; then
      echo "${lib}/pip.conf"
      return
    fi
  fi
  local xdg="${XDG_CONFIG_HOME:-${HOME}/.config}"
  echo "${xdg}/pip/pip.conf"
}

uv_user_config_path() {
  local xdg="${XDG_CONFIG_HOME:-${HOME}/.config}"
  echo "${xdg}/uv/uv.toml"
}

yarn_user_rc_path() {
  echo "${HOME}/.yarnrc.yml"
}

npm_user_config_path() {
  if command -v npm >/dev/null 2>&1; then
    npm config get userconfig 2>/dev/null || echo "${HOME}/.npmrc"
  else
    echo "${HOME}/.npmrc"
  fi
}

npm_global_config_path() {
  if command -v npm >/dev/null 2>&1; then
    npm config get globalconfig 2>/dev/null || true
  fi
}

pnpm_global_config_path() {
  if command -v pnpm >/dev/null 2>&1; then
    local gc
    gc="$(pnpm config get globalconfig 2>/dev/null || true)"
    if [[ -n "${gc}" && "${gc}" != "undefined" ]]; then
      echo "${gc}"
      return
    fi
  fi
  if [[ "$(uname -s)" == "Darwin" ]]; then
    echo "${HOME}/Library/Preferences/pnpm/rc"
  else
    local xdg="${XDG_CONFIG_HOME:-${HOME}/.config}"
    echo "${xdg}/pnpm/rc"
  fi
}

merge_ini_key() {
  local file="$1"
  local section="$2"
  local key="$3"
  local value="$4"
  mkdir -p "$(dirname "${file}")"
  if [[ ! -f "${file}" ]]; then
    cat >"${file}" <<EOF
[${section}]
${key} = ${value}
EOF
    return
  fi
  python3 - "${file}" "${section}" "${key}" "${value}" <<'PY'
import pathlib, re, sys
path, section, key, value = sys.argv[1:5]
p = pathlib.Path(path)
text = p.read_text(encoding="utf-8") if p.exists() else ""
lines = text.splitlines(keepends=True)
sec_header = f"[{section}]"
in_section = False
insert_at = None
key_re = re.compile(rf"^\s*{re.escape(key)}\s*=")
found = False
out = []
i = 0
while i < len(lines):
  line = lines[i]
  if line.strip().startswith("[") and line.strip().endswith("]"):
    if in_section and not found:
      out.append(f"{key} = {value}\n")
      found = True
    in_section = line.strip() == sec_header
    if in_section:
      insert_at = len(out)
    out.append(line)
    i += 1
    continue
  if in_section and key_re.match(line):
    out.append(f"{key} = {value}\n")
    found = True
    i += 1
    continue
  out.append(line)
  i += 1
if in_section and not found:
  out.append(f"{key} = {value}\n")
  found = True
if insert_at is None:
  if out and not out[-1].endswith("\n"):
    out[-1] += "\n"
  out.append(f"\n[{section}]\n{key} = {value}\n")
s = "".join(out)
p.parent.mkdir(parents=True, exist_ok=True)
p.write_text(s, encoding="utf-8")
PY
}

merge_npmrc_key() {
  local file="$1"
  local key="$2"
  local value="$3"
  mkdir -p "$(dirname "${file}")"
  if [[ ! -f "${file}" ]]; then
    echo "${key}=${value}" >"${file}"
    return
  fi
  if grep -qE "^[[:space:]]*#?[[:space:]]*${key}[[:space:]]*=" "${file}"; then
    local esc
    esc=$(printf '%s\n' "${key}" | sed 's/[][\\.*^$()+?{}|]/\\&/g')
    sed -i.bak "s/^[[:space:]]*#\\?[[:space:]]*${esc}[[:space:]]*=.*/${key}=${value}/" "${file}" && rm -f "${file}.bak"
  else
    printf '\n%s=%s\n' "${key}" "${value}" >>"${file}"
  fi
}

# pnpm global rc uses flat KEY=value (no INI sections), e.g. minimumReleaseAge=20160
merge_flat_kv() {
  local file="$1"
  local key="$2"
  local value="$3"
  mkdir -p "$(dirname "${file}")"
  if [[ ! -f "${file}" ]]; then
    echo "${key}=${value}" >"${file}"
    return
  fi
  if grep -qE "^[[:space:]]*${key}[[:space:]]*=" "${file}"; then
    local esc
    esc=$(printf '%s\n' "${key}" | sed 's/[][\\.*^$()+?{}|]/\\&/g')
    sed -i.bak "s/^[[:space:]]*${esc}[[:space:]]*=.*/${key}=${value}/" "${file}" && rm -f "${file}.bak"
  else
    printf '\n%s=%s\n' "${key}" "${value}" >>"${file}"
  fi
}

merge_yarn_npm_minimal_age_gate() {
  local file="$1"
  local gate="$2"
  mkdir -p "$(dirname "${file}")"
  if [[ ! -f "${file}" ]]; then
    echo "npmMinimalAgeGate: \"${gate}\"" >"${file}"
    return
  fi
  if grep -qE '^[[:space:]]*npmMinimalAgeGate[[:space:]]*:' "${file}"; then
    sed -i.bak "s/^[[:space:]]*npmMinimalAgeGate[[:space:]]*:.*/npmMinimalAgeGate: \"${gate}\"/" "${file}" && rm -f "${file}.bak"
  else
    printf '\nnpmMinimalAgeGate: \"%s\"\n' "${gate}" >>"${file}"
  fi
}

merge_uv_exclude_newer() {
  local file="$1"
  local spec="$2"
  mkdir -p "$(dirname "${file}")"
  python3 - "${file}" "${spec}" <<'PY'
import pathlib, sys, re
path, spec = sys.argv[1], sys.argv[2]
p = pathlib.Path(path)
text = p.read_text(encoding="utf-8") if p.exists() else ""
lines = text.splitlines(keepends=True)
key_line_re = re.compile(r'^(\s*)exclude-newer\s*=')
in_tool_uv = False
found = False
out = []
for line in lines:
  s = line.strip()
  if s == "[tool.uv]":
    in_tool_uv = True
    out.append(line)
    continue
  if s.startswith("[") and s.endswith("]") and s != "[tool.uv]":
    if in_tool_uv and not found:
      out.append(f'exclude-newer = "{spec}"\n')
      found = True
    in_tool_uv = False
    out.append(line)
    continue
  if in_tool_uv and key_line_re.match(line):
    indent = key_line_re.match(line).group(1)
    out.append(f'{indent}exclude-newer = "{spec}"\n')
    found = True
    continue
  out.append(line)
if in_tool_uv and not found:
  out.append(f'exclude-newer = "{spec}"\n')
  found = True
if not found:
  if out and not out[-1].endswith("\n"):
    out[-1] += "\n"
  if not any(l.strip() == "[tool.uv]" for l in out):
    out.append("\n[tool.uv]\n")
  out.append(f'exclude-newer = "{spec}"\n')
p.parent.mkdir(parents=True, exist_ok=True)
p.write_text("".join(out), encoding="utf-8")
PY
}

pip_major_minor() {
  command -v pip >/dev/null 2>&1 || return 1
  pip --version 2>/dev/null | sed -n 's/^pip \([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p'
}

version_ge() {
  python3 - "$1" "$2" <<'PY'
import sys

def parse(v):
  out = []
  for p in v.split(".")[:2]:
    if not p.isdigit():
      return (0, 0)
    out.append(int(p))
  while len(out) < 2:
    out.append(0)
  return tuple(out)

a, b = parse(sys.argv[1]), parse(sys.argv[2])
print("1" if a >= b else "0")
PY
}

setup_npm() {
  local days="$1"
  if ! command -v npm >/dev/null 2>&1; then
    warn "npm not found in PATH; skipping."
    return 1
  fi
  local path
  path="$(npm_user_config_path)"
  title "npm"
  info "User config file: ${path}"
  local g
  g="$(npm_global_config_path || true)"
  if [[ -n "${g}" ]]; then
    info "System globalconfig (not modified by default): ${g}"
  fi
  if npm config set "min-release-age=${days}" --location=user 2>/dev/null; then
    ok "Set min-release-age=${days} (days) via npm config (user)."
  else
    warn "npm config set failed; writing ${path} directly."
    merge_npmrc_key "${path}" "min-release-age" "${days}"
    ok "Wrote min-release-age=${days} to ${path}"
  fi
}

setup_pnpm() {
  local days="$1"
  local minutes=$((days * 24 * 60))
  if ! command -v pnpm >/dev/null 2>&1; then
    warn "pnpm not found in PATH; skipping."
    return 1
  fi
  local path
  path="$(pnpm_global_config_path)"
  title "pnpm"
  info "Global config file: ${path}"
  if pnpm config set "minimumReleaseAge=${minutes}" --global 2>/dev/null; then
    ok "Set minimumReleaseAge=${minutes} minutes (${days} days) via pnpm config --global."
  else
    warn "pnpm config set --global failed; merging ${path}."
    mkdir -p "$(dirname "${path}")"
    merge_flat_kv "${path}" "minimumReleaseAge" "${minutes}"
    ok "Wrote minimumReleaseAge=${minutes} to ${path}"
  fi
}

yarn_major() {
  command -v yarn >/dev/null 2>&1 || return 1
  yarn --version 2>/dev/null | cut -d. -f1
}

setup_yarn() {
  local days="$1"
  if ! command -v yarn >/dev/null 2>&1; then
    warn "yarn not found in PATH; skipping."
    return 1
  fi
  local maj
  maj="$(yarn_major || echo 0)"
  title "Yarn"
  if [[ "${maj}" == "1" ]]; then
    warn "Yarn Classic (v1) has no npmMinimalAgeGate. Install Yarn Berry (>=2) for release-age gating: https://yarnpkg.com/getting-started/install"
    return 0
  fi
  local path
  path="$(yarn_user_rc_path)"
  info "User config: ${path}"
  merge_yarn_npm_minimal_age_gate "${path}" "${days}d"
  ok "Set npmMinimalAgeGate: \"${days}d\" in ${path}"
}

setup_pip() {
  local days="$1"
  if ! command -v pip >/dev/null 2>&1; then
    warn "pip not found in PATH; skipping."
    return 1
  fi
  local ver
  ver="$(pip_major_minor)" || true
  title "pip"
  if [[ "$(version_ge "${ver:-0.0}" "26.0")" != "1" ]]; then
    warn "pip ${ver:-unknown} does not support upload-time filtering (need pip 26+). Upgrade pip, or rely on uv exclude-newer."
    return 1
  fi
  local cutoff
  cutoff="$(days_to_utc_iso "${days}")"
  local path
  path="$(pip_user_config_path)"
  info "User config: ${path}"
  info "Using install.uploaded-prior-to = ${cutoff} (packages must have been uploaded before this instant ≈ ${days} day cooldown)."
  warn "This value is absolute UTC time; re-run this script later to refresh the cutoff, or use uv for a relative exclude-newer string."
  merge_ini_key "${path}" "install" "uploaded-prior-to" "${cutoff}"
  ok "Updated [install] uploaded-prior-to in ${path}"
}

setup_uv() {
  local days="$1"
  if ! command -v uv >/dev/null 2>&1; then
    warn "uv not found in PATH; skipping."
    return 1
  fi
  local path spec
  path="$(uv_user_config_path)"
  spec="${days} days"
  title "uv"
  info "User config: ${path}"
  merge_uv_exclude_newer "${path}" "${spec}"
  ok "Set [tool.uv] exclude-newer = \"${spec}\" in ${path}"
}

print_other_managers() {
  title "Other ecosystems to consider"
  cat <<'EOF'
  - Bun: follow Bun releases for registry/install policies; pin versions in package.json and use lockfiles.
  - Deno: use deno.lock, import maps, and pinned specifiers; Deno has no built-in PyPI-style release-age gate.
  - RubyGems: combine version pinning with a private mirror or vetting workflow; no first-class global release delay.
  - Cargo (Rust): pin versions in Cargo.lock; consider cargo-vet / cargo-audit and dependency review rather than registry delay.
  - Go modules: use GOPROXY you trust, MVS, and tagged versions; no standard global minimum-age knob.
  - NuGet (.NET): use locked restore, private feeds, and org policy; age gates are typically org-specific.
  - Composer (PHP): pin composer.lock; use private Packagist or security review.
  - Swift Package Manager: pin revisions/versions; rely on registry + code review.
  - Conda / Mamba: prefer channels you control and strict channel priority; combine with hash pinning where supported.
  - Nix / Guix: supply-chain stance is reproducible hashes and curated channels rather than upload cooldowns.
  - Helm / OCI charts: mirror charts and verify signatures/provenance (Sigstore).
EOF
}

main_menu() {
  title "Minimum package age setup"
  say "${DIM}Sets registry cooldown–style defaults where the tool supports it.${RESET}"
  say ""
  say "  ${BOLD}1${RESET}  npm   (${DIM}min-release-age, days${RESET})"
  say "  ${BOLD}2${RESET}  pnpm  (${DIM}minimumReleaseAge, minutes${RESET})"
  say "  ${BOLD}3${RESET}  yarn  (${DIM}Yarn Berry: npmMinimalAgeGate e.g. 14d${RESET})"
  say "  ${BOLD}4${RESET}  pip   (${DIM}pip 26+: install.uploaded-prior-to UTC${RESET})"
  say "  ${BOLD}5${RESET}  uv    (${DIM}[tool.uv] exclude-newer${RESET})"
  say "  ${BOLD}6${RESET}  all of the above (skip missing tools)"
  say "  ${BOLD}0${RESET}  quit"
  say ""
}

main() {
  local days choice
  main_menu
  prompt_default "Choose option (0-6)" "6" choice
  case "${choice}" in
    0) say "Bye."; exit 0 ;;
    1|2|3|4|5|6) ;;
    *)
      err "Invalid choice."
      exit 1
      ;;
  esac

  prompt_default "Minimum age in full days (npm/yarn-style delay)" "${DEFAULT_DAYS}" days
  if ! is_positive_int "${days}"; then
    err "Days must be a positive integer."
    exit 1
  fi

  local failed=0
  run_one() {
    case "$1" in
      npm) setup_npm "${days}" || failed=$((failed + 1)) ;;
      pnpm) setup_pnpm "${days}" || failed=$((failed + 1)) ;;
      yarn) setup_yarn "${days}" || failed=$((failed + 1)) ;;
      pip) setup_pip "${days}" || failed=$((failed + 1)) ;;
      uv) setup_uv "${days}" || failed=$((failed + 1)) ;;
    esac
    say ""
  }

  case "${choice}" in
    1) run_one npm ;;
    2) run_one pnpm ;;
    3) run_one yarn ;;
    4) run_one pip ;;
    5) run_one uv ;;
    6)
      run_one npm
      run_one pnpm
      run_one yarn
      run_one pip
      run_one uv
      ;;
  esac

  if [[ "${choice}" == "6" ]] && [[ "${failed}" -gt 0 ]]; then
    warn "${failed} target(s) could not be configured (missing tool or unsupported version; see messages above)."
  fi

  say ""
  print_other_managers
}

main "$@"
