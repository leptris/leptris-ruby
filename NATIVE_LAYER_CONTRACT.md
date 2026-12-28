# The native-layer contract (leptris / yeptris / teptris)

The three ruby suites ship one native story. This document is the
contract; every suite's loader, packaging, and CI gates derive from
it. Divergence is a bug — file it against this repo.

## 1. The FFI face (always present)

The FFI surface is the fallback of last resort and the only face on
unsupported platforms. Its library resolution order is normative:

1. `ENV["<PKG>_LIB_PATH"]` — an explicit full path (or directory).
2. The vendored tree: `lib/<pkg>/vendor/<platform>/libleptris.{dylib,so,dll}`.
3. The flat layout: `lib/libleptris.{dylib,so,dll}` (linux platform
   gems pack utf8proc flat here too).
4. System paths: `/usr/local/lib/libleptris.{dylib,so}`.
5. The bare soname (`leptris`) — the system linker search, last.

The candidate list is a SINGLE SOURCE OF TRUTH shared by every face
that loads the library. Two differently-pathed copies load as two
images with split per-document state — never resolve through a
second list.

utf8proc (when vendored) is dlopen'd BEFORE the engine on darwin
(@rpath dependency resolution), with the flat `lib/` spellings tried
on linux; absence is not an error.

A missing library raises with the NAMED REMEDY (which gem variant
was installed and the command that fixes it) — never a bare
LoadError.

## 2. The per-minor native read layer (accelerated face)

- One compiled bundle per Ruby minor, DOT-FREE and GEM-NAMESPACED:
  `leptris_native_<major>_<minor>.so` (`.bundle` on darwin, one DLL
  per minor on Windows — a PE DLL must bind its build Ruby's runtime).
- MRI derives the init symbol from the basename cut at the first
  dot: `leptris_native_3_4.so` resolves `Init_leptris_native_3_4`.
- **The gem-name prefix is load-bearing (#793).** The old
  `native_<major>_<minor>` name resolved `Init_native_<minor>` — the
  SAME symbol yeptris's and teptris's bundles export — and Ruby
  dlopens extensions `RTLD_LAZY|RTLD_GLOBAL` (ruby 3.4 dln.c:388), so
  on glibc the first-loaded gem's symbol answered every later gem's
  `dlsym`: the require returned true, the other gem's init ran again,
  and this gem's native layer never loaded (silently). Every tris gem
  names its own entries; no shared `Init_` name may ship.
- **A shipped bundle must ACTIVATE.** Presence proves nothing — the
  collision above shipped bundles that required cleanly and did
  nothing. The gem smoke asserts the packaged per-minor bundle is the
  LOADED copy on every platform-gem lane, plus the sibling-first
  co-load order in a fresh process.
- **No unversioned fallback, ever.** A bundle built by any other
  minor is a wrong-ABI load (the compiled-in RString layout changed
  in 3.2 — the 3.1 segfault class). An absent variant raises, and
  the top-level require falls back to the FFI face with a warning.
- **A bundle is compiled by its own minor's interpreter.** Never
  rename a bundle from another minor's toolchain into place: the
  compiled-in layouts move with the minor (RString in 3.2;
  `rb_data_type_t` grew `handle_weak_references` in 4.1, so a
  3.3/4.0-built ext reads `flags` at the wrong offset and 4.1 raises
  "Embeddable TypedData must be freed immediately" from the first
  `TypedData_Make_Struct`).
- The bundle resolves libleptris through the SAME candidate list as
  the FFI face (`lib_candidates`).

## 3. Packaging

- Platform gems: the vendor tree + one bundle per supported minor. The
  platform list, the supported-minor list and the per-platform minor map
  are ONE file per gem — `lib/<pkg>/supported.rb`
  (`<Gem>::Supported.platforms` / `.minors_for(platform)` /
  `.glibc_floor_for(platform)`) — read by the org release train's plan job
  (leptris/.github) and by every packaging task; never inlined per-job,
  per-workflow or per-Rakefile. Canonical RubyGems platform names only.
- Source (ruby-platform) gems: full engine + utf8proc + ext sources
  so users compile at install; no vendored binaries.
- Windows: one DLL per minor, built per minor before packaging.

## 4. The gates (CI is the only validator)

- **glibc floor**: every gnu linux gem carries a per-platform floor in
  `supported.rb` (`glibc_floor_for`) — the max `GLIBC_2.X` symbol version
  ANY `.so` in the packed gem may bind. The gate is one integer per
  platform because it covers the whole gem, so it carries the highest
  binding in it: the per-minor bundles, not the engine library (the
  bullseye-built `libleptris.so` binds ≤ 2.31 per leptris-ruby #2109, while
  the ruby ≥ 4.0 bundles build in bookworm and bind 2.34). The release
  asserts the max symbol version from the built artifact
  (`strings lib*.so | grep -oE 'GLIBC_2\.[0-9]+' | sort -uV | tail -1`)
  and fails naming the bound version. Build in old-glibc containers per
  the shared topology's family preference; never on floating ubuntu images.
- **Engine-lockstep refusal**: the build fetches the engine at the
  pinned tag and FAILS the release when the tag does not exist —
  a stale-pin release must be structurally impossible.
- **Version lockstep**: versions are `{engine-semver}.{binding-patch}`;
  the engine pin moves in the same wave as the release it needs.
- **Artifact verification**: every release verifies the shipped
  artifact BY BEHAVIOR/CONTENT on the registry (download, strings,
  run) — a merged PR with a stuck workflow is not a release.

## 5. What the sisters adopt

yeptris-ruby and teptris-ruby converge onto this contract:
the vendor-tree layout, the candidate order, the per-minor
DOT-FREE gem-namespaced bundle naming with no unversioned
fallback, the flat-lib linux utf8proc spellings, the named-remedy
error, the gates above.
Their divergences (flat `yeptris_native_<minor>.so` /
`teptris_native_<minor>.so` at lib/ root — each gem names its own
entries, #793 — `<minor>/native.so` subdirs, ext-only layouts)
migrate to the canonical shapes; the migration is mechanical and
each suite's CI gates prove it.
