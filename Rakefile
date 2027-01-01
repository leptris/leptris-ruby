# frozen_string_literal: true

# The org release train runs some of these tasks with DEFAULT GEMS ONLY
# (docs/ruby-native-release.md in leptris/.github): `rake native:ext` runs
# on a bare setup-ruby ruby in the host build cells, and a docker cell's
# Bundler may be unusable on an older minor. So the Rakefile must LOAD
# without bundler or rspec present — each optional task degrades loudly
# instead of taking the whole file down.
begin
  require "bundler/gem_tasks"
rescue LoadError
  warn "leptris: bundler unavailable — rake build/install are not defined"
end

begin
  require "rspec/core/rake_task"
  RSpec::Core::RakeTask.new(:spec)

  task spec: :compile unless ENV.key?("LEPTRIS_LIB_PATH")

  task default: :spec
rescue LoadError
  warn "leptris: rspec unavailable — rake spec is not defined"
end

# Pin for `rake compile` and the platform-gem builds. Keep in lockstep
# with .github/workflows/build.yml (which calls `rake compile`) and the
# CHANGELOG when libleptris releases.
LIBLEPTRIS_VERSION = "1.10.34"

# THE SINGLE SOURCE OF TRUTH for the per-minor native bundle list AND the
# platform set is lib/leptris/supported.rb (leptris/.github#1): the
# packaging tasks in rakelib/native.rake, the release train's plan job and
# every publish gate read it. A minor joins there and every platform's
# matrix covers it; it leaves there and every gate stops requiring it.
# NO OTHER COPY of either list may exist in this repo — the SUPPORTED_MINORS
# file stays as a convenience alias, spec-pinned to the constant below.
$LOAD_PATH.unshift(File.expand_path("lib", __dir__)) unless
  $LOAD_PATH.include?(File.expand_path("lib", __dir__))
require "leptris/supported"
SUPPORTED_RUBY_MINORS = Leptris::Supported::DEFAULT_MINORS
# Vendored alongside libleptris for fn:normalize-unicode (TODO
# .restructure/20): built per platform with a RELOCATABLE @rpath
# install name, loaded by ffi.rb before libleptris so the
# dependent image resolves inside the gem.
UTF8PROC_VERSION = "2.11.0"


CMAKE_FLAGS = %w[
  -DCMAKE_BUILD_TYPE=Release
  -DLEPTRIS_BUILD_SHARED=ON
  -DLEPTRIS_BUILD_STATIC=OFF
  -DBUILD_TESTING=OFF
  -DLEPTRIS_BUILD_CLI=OFF
  -DLEPTRIS_BUILD_BENCHMARKS=OFF
  -DLEPTRIS_BUILD_MAN_PAGES=OFF
  -DLEPTRIS_ENABLE_UTF8PROC=OFF
  -DLEPTRIS_ENABLE_ICONV=OFF
].freeze

require "tmpdir"

desc "Build libleptris #{LIBLEPTRIS_VERSION} (+ utf8proc) from release tarballs into lib/"
# leptris#1623: macOS 14's dyld intermittently SIGKILLs
# linker-signed adhoc images at load ("CODESIGNING Invalid Page" —
# the same kill the atomic-replace dance below already guards in
# dev). The linker's implicit signature is the bare minimum; an
# explicit codesign at package time writes a complete, deterministic
# CodeDirectory that survives the gem pipeline (cp, packaging,
# install). Re-sign every shipped darwin binary and verify it.
def sign_darwin_binaries(*bins)
  return unless RUBY_PLATFORM =~ /darwin/

  bins.flatten.compact.each do |bin|
    sh "codesign --force --sign - #{bin}"
    sh "codesign --verify #{bin}"
  end
end

task :compile do
  # The engine pin and the source fetch live in rakelib/native.rake so the
  # packaging tasks (which start from a pristine checkout) share ONE
  # implementation of the retry/validate dance. ENGINE_VERSION /
  # ENGINE_REPO (the org release train's inputs) override the pin above.
  version = LeptrisRelease.engine_version
  build = LeptrisRelease.engine_source_dir(version)
  rm_rf(build)
  mkdir_p(build)
  LeptrisRelease.fetch_tarball(
    "https://api.github.com/repos/#{LeptrisRelease.engine_repo}/tarball/v#{version}", build)

  # NOTE: 32-bit ARM (armv7) WAS an engine port task — the round-19
  # ABI asserts pin layouts to 8-byte-pointer sizes and correctly
  # aborted the build on 32-bit. Upstream shipped the ILP32 port
  # (leptris/leptris#1174, closed; per-wordsize layout pins +
  # inline-value gate landed in 1.9.199) and arm-linux /
  # arm-linux-musl gems publish from every release since — the
  # emulated release legs are strict again. We patch nothing here;
  # the emulated-leg smoke validates whatever the engine provides.

  # utf8proc: shared build only, @rpath install name, local prefix.
  u8_dir = LeptrisRelease.utf8proc_source_dir
  u8_prefix = File.join(u8_dir, "prefix")
  rm_rf(u8_dir)
  mkdir_p(u8_dir)
  # The asset-then-codeload fallback and the whole retry/validate dance
  # live in rakelib/native.rake: the packaging tasks fetch the same pinned
  # sources when they start from a pristine checkout.
  LeptrisRelease.fetch_utf8proc_source!
  sh "cmake -B #{u8_dir}/build -S #{u8_dir} -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON -DUTF8PROC_ENABLE_TESTING=OFF"
  sh "cmake --build #{u8_dir}/build --config Release -j 4"
  sh "cmake --install #{u8_dir}/build --prefix #{u8_prefix}"

  # Source distribution (packaging doctrine): EVERY gem — binary
  # platform gems and the ruby source gem — carries the full
  # engine + utf8proc + ext sources so users can recompile; the
  # ruby variant additionally compiles at install (extconf.rb
  # orchestrates these trees). Staged under vendor-src/ from the trees
  # fetched above (gitignored); binary dirs excluded. The staging + the
  # rebuild notes live in rakelib/native.rake so gem:pack / gem:source
  # (which start from a pristine checkout) share this one implementation.
  LeptrisRelease.stage_vendor_sources!(engine_dir: build, u8_dir: u8_dir)

  # libleptris 1.9.18's xslt_functions.c:270 assigns LeptrisElement
  # to LeptrisNodeRef — GCC 14 (Alpine/musl) makes incompatible
  # pointer types an error by default and the musl platform gems
  # fail to build; clang toolchains only warn. Downgrade to warning
  # until the upstream fix (leptris/leptris#640).
  # No quoting: the flag carries no spaces, and single quotes are
  # literal on Windows shells (they broke the MSVC build).
  # GCC-family only — MSVC's cl rejects the flag outright (D8021).
  cflags = Gem.win_platform? ? "" : "-Wno-error=incompatible-pointer-types"
  # macOS floor for the VENDORED dylibs: without this, cmake uses
  # the building machine's SDK default (a macos-latest runner
  # shipped minos 26.0) and the dylib refuses to load on user
  # machines older than the runner — the extconf.rb 11.0 pin only
  # ever covered the native bundle. CMake initializes
  # CMAKE_OSX_DEPLOYMENT_TARGET from this env var at first
  # configure (a plain -D lands UNINITIALIZED and is ignored).
  # 11.0 = the oldest macOS GitHub still hosts runners for;
  # matches extconf.rb.
  ENV["MACOSX_DEPLOYMENT_TARGET"] ||= "11.0" if RUBY_PLATFORM =~ /darwin/
  # Linux: the vendored libutf8proc sits BESIDE libleptris in the gem's
  # lib/ — resolve it by $ORIGIN, not by the build prefix's absolute
  # RUNPATH and not by the ffi pre-load trick. The trick works on glibc
  # and dyld (both reuse an already-loaded SONAME/install-name when
  # resolving a later NEEDED entry) but NOT on musl, whose dependency
  # search consults the filesystem paths only — the tebako musl smoke
  # (packed-metanorma) failed exactly there: libleptris loaded, its
  # libutf8proc.so.3 unfound. $ORIGIN is honored by glibc, musl, and
  # any ELF loader; `-z origin` sets DF_ORIGIN for the loaders that
  # gate on it. The `\$` survives Rake's `sh` (a shell).
  # macOS keeps @rpath + the ffi pre-load (working, and $ORIGIN is not
  # the macOS spelling); Windows has no rpath at all.
  # The whole -D value must be ONE shell word: cmake_base runs through
  # Rake's `sh` (bash), and an unquoted space splits it — cmake then
  # sees SHARED_LINKER_FLAGS="-Wl,-z,origin" (rpath lost as a stray
  # positional; the 1.9.412.3 gems shipped without the $ORIGIN RUNPATH
  # for exactly this reason). The embedded double quotes survive bash;
  # the backslash keeps $ORIGIN literal through the same shell.
  origin_rpath =
    if RUBY_PLATFORM =~ /linux/
      '"-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-z,origin -Wl,-rpath,\\$ORIGIN"'
    else
      ""
    end
  cmake_base =
    "#{CMAKE_FLAGS.join(' ').sub('-DLEPTRIS_ENABLE_UTF8PROC=OFF', '-DLEPTRIS_ENABLE_UTF8PROC=ON')} " \
    "-DCMAKE_PREFIX_PATH=#{u8_prefix} #{cflags.empty? ? '' : "-DCMAKE_C_FLAGS=#{cflags}"} " \
    "#{origin_rpath}".strip

  # Two-stage PGO (engine CMake: LEPTRIS_ENABLE_PGO GENERATE/USE;
  # measured ~20% CPU on the DOM parse path, v1.9.188 worktree A/B,
  # every PGO round beating every baseline round). Train via the CLI
  # over the tarball's XML corpus. Windows keeps the plain build —
  # MSVC PGO is inherently LTCG and these gems link the DLL as-is.
  # LEPTRIS_PGO=0 escapes to the single-stage build, and so does QEMU:
  # the org release train sets it inside an emulated cell (build-qemu),
  # where the instrumented build + corpus run cost 10-20x — the plain
  # single-stage library ships there instead, byte-for-byte the same code.
  pgo = ENV["LEPTRIS_PGO"] != "0" && ENV["QEMU"].to_s.empty? &&
        !Gem.win_platform?
  if pgo
    # The trainer is disposable infrastructure — an engine-side
    # trainer break (e.g. leptris/leptris#1204: GCC LTO internalizes
    # CLI-only API symbols and the CLI link dies) must degrade the
    # gem to the plain build (loudly, with the issue pointer), not
    # block every platform's release.
    begin
    # _GNU_SOURCE for the TRAIN build only: the CLI (the trainer, not
    # built in normal gems) uses fileno, which musl hides without a
    # POSIX feature macro (glibc is lenient). Upstream fix pending in
    # the C repo; this stays on the throwaway instrumented build.
    # _GNU_SOURCE is MUSL-ONLY: the CLI trainer's fileno needs a POSIX
    # feature macro under musl. On glibc the macro reshuffles the
    # header graph and breaks arena.c's accidental (missing-stdint.h)
    # uintptr_t. -include stdint.h: under _GNU_SOURCE musl's header
    # graph ALSO stops feeding stdint.h to arena.c (leptris/leptris
    # #1166) — force the include on the throwaway trainer build;
    # the shipped library keeps the plain flags. Single-quote: the
    # value carries a space (an unquoted split hands cmake a bare
    # -D_GNU_SOURCE); non-Windows branch, so sh quoting is safe.
    gnu = RUBY_PLATFORM =~ /musl/ ? " -D_GNU_SOURCE -include stdint.h" : ""
    pgo_cflags = "#{cflags}#{gnu}".strip
    pgo_base =
      if pgo_cflags == cflags
        cmake_base
      else
        cmake_base.sub("-DCMAKE_C_FLAGS=#{cflags}",
                       "-DCMAKE_C_FLAGS='#{pgo_cflags}'")
      end
    sh "cmake -B #{build}/build -S #{build} #{pgo_base} " \
       "-DLEPTRIS_BUILD_CLI=ON -DLEPTRIS_BUILD_BENCHMARKS=ON " \
       "-DLEPTRIS_ENABLE_PGO=GENERATE"
    # Only the trainers build: the CLI (parse corpus) and the leptris-only
    # mutation rows. A parse-only profile de-inlines the mutation ops and
    # the engine's release proof read the modify row +5.8%/+6.8%
    # (leptris/leptris#2464, PR leptris/leptris#2480).
    sh "cmake --build #{build}/build --config Release -j 4 " \
       "--target leptris-cli bench_mutate_ops bench_append_split"
    cli = File.join(build, "build", "cli", "leptris")
    pgo_dir = File.join(build, "build", "pgo-data")
    corpus = Dir[File.join(build, "benchmarks", "data", "*.xml")]
    corpus.each do |xml|
      # a corpus file can be deliberately malformed; training tolerates it
      system({ "LLVM_PROFILE_FILE" => File.join(pgo_dir, "%p.profraw") },
             cli, "parse", xml, out: File::NULL, err: File::NULL)
    end
    # Mutation-shaped training: the six public ops at volume and the
    # create/append split. Fixed workloads, no fixtures, cwd-independent.
    # Both targets are unconditional in benchmarks/CMakeLists.txt (leptris
    # only, no pugixml/libxml2); probe the flat single-config path and the
    # multi-config per-configuration dirs (Release/...) alike, and warn
    # loudly if a trainer is missing — a silent skip would leave the
    # mutation rows trained by the parse corpus alone.
    %w[bench_mutate_ops bench_append_split].each do |trainer|
      bin = Dir[File.join(build, "build", "**", trainer)]
            .find { |f| File.file?(f) && File.executable?(f) }
      unless bin
        warn "leptris: PGO mutation trainer #{trainer} not found under " \
             "#{File.join(build, "build")} — training stays parse-only for " \
             "the mutation rows (leptris/leptris#2464)"
        next
      end
      ok = system({ "LLVM_PROFILE_FILE" => File.join(pgo_dir, "%p.profraw") },
                  bin, out: File::NULL, err: File::NULL)
      unless ok
        warn "leptris: PGO mutation trainer #{trainer} exited nonzero — " \
             "its profile is partial or absent"
      end
    end
    if RUBY_PLATFORM =~ /darwin/
      sh "xcrun llvm-profdata merge -output=#{File.join(pgo_dir, 'default.profdata')} " \
         "#{File.join(pgo_dir, '*.profraw')}"
    end
    # The USE reconfigure turns the trainer-only targets back OFF
    # (benchmarks — explicit here, also in CMAKE_FLAGS): only the library
    # is built with the merged profile, and the GENERATE-stage trainer
    # binaries never ride the USE build.
    sh "cmake -B #{build}/build -S #{build} #{cmake_base} " \
       "-DLEPTRIS_BUILD_CLI=OFF -DLEPTRIS_BUILD_BENCHMARKS=OFF " \
       "-DLEPTRIS_ENABLE_PGO=USE"
    sh "cmake --build #{build}/build --config Release -j 4"
    rescue => e
      warn "leptris: PGO trainer failed (#{e.message.to_s[0, 160]}); " \
           "shipping the single-stage build — the parse path loses the " \
           "~20% PGO gain this release (leptris/leptris#1204 tracks the " \
           "engine-side trainer break)"
      rm_rf(File.join(build, "build"))
      sh "cmake -B #{build}/build -S #{build} #{cmake_base}"
      sh "cmake --build #{build}/build --config Release -j 4"
    end
  else
    sh "cmake -B #{build}/build -S #{build} #{cmake_base}"
    sh "cmake --build #{build}/build --config Release -j 4"
  end
  # Windows names the shared library leptris.dll (no "lib" prefix);
  # vendoring under the uniform libleptris.* name keeps the FFI
  # search order simple. libleptris >= 1.3.0 renames the DLL to
  # libleptris.dll on Windows too (leptris/leptris#507, issue
  # TODO.concurrency/05) — accept both names.
  lib = Dir.glob("#{build}/build/**/libleptris.{dylib,so,dll}").first ||
        Dir.glob("#{build}/build/**/leptris.dll").first
  raise "libleptris shared library not found after build" unless lib
  ext = File.extname(lib)
  cp(lib, "lib/libleptris#{ext}")
  # The SONAME file is what @rpath references — .3.dylib on
  # macOS, .so.3 on Linux (cmake installs the symlink chain;
  # copying the symlink copies the target), plain .dll on
  # Windows.
  u8_lib = Dir.glob("#{u8_prefix}/lib/libutf8proc.3.dylib").first ||
           Dir.glob("#{u8_prefix}/lib/libutf8proc.so.3").first ||
           Dir.glob("#{u8_prefix}/lib/libutf8proc.so").first ||
           Dir.glob("#{u8_prefix}/{lib,bin}/utf8proc.dll").first
  raise "utf8proc shared library not found after build" unless u8_lib
  cp(u8_lib, "lib/#{File.basename(u8_lib)}")
  sign_darwin_binaries("lib/libleptris#{ext}", "lib/#{File.basename(u8_lib)}")
  # ruby#582 dev follow-through: a source checkout carrying the
  # release-assembly vendor copy (lib/leptris/vendor/<platform>/)
  # would shadow the fresh lib/ dylib — ffi_lib prefers vendor_dirs.
  # Sync the platform copy so `rake compile` keeps every vendored
  # location at the built engine version (CI source-install lanes
  # hit the same shadow).
  # the vendor dir spelling comes from the FFI loader's own platform
  # derivation (RUBY_PLATFORM carries the darwin OS version:
  # "arm64-darwin23" -> vendor "arm64-darwin"; linux vendor dirs
  # carry the libc tag: "x86_64-linux-gnu" / "-linux-musl")
  cpu = RUBY_PLATFORM.split('-').first
  vendor_dir =
    if RUBY_PLATFORM.include?('darwin')
      "lib/leptris/vendor/#{cpu}-darwin"
    elsif RUBY_PLATFORM.include?('musl')
      "lib/leptris/vendor/#{cpu}-linux-musl"
    else
      "lib/leptris/vendor/#{cpu}-linux-gnu"
    end
  if Dir.exist?(vendor_dir)
    cp(lib, File.join(vendor_dir, "libleptris#{ext}"))
    sign_darwin_binaries(File.join(vendor_dir, "libleptris#{ext}"))
    puts "Synced #{vendor_dir}/libleptris#{ext}"
  end
  puts "Vendored #{File.basename(lib)} + #{File.basename(u8_lib)} into lib/"

  # The native read layer (#185) is `rake native:ext`'s job — the SAME
  # entry point the org release train's per-minor cells run
  # (rakelib/native.rake). One builder, one export gate: the Windows path
  # dlopens Init_native_<minor> and refuses a DLL importing another
  # minor's ruby DLL, the POSIX path runs the linkage gate and resolves
  # Init_native_<minor> by dlopen. `rake compile` therefore also covers the
  # dev loop (compile + spec, same-minor: the per-minor bundle native_layer
  # requires is what gets staged).
  Rake::Task["native:ext"].invoke
end


# Lockstep drift detector (ADR 0001): ffi.rb mirrors the public
# header, so attached == exported must hold on the vendored library.
# Run after `rake compile` and before any lockstep release.
namespace :audit do
  desc "Fail when ffi.rb attachments and library exports drift"
  task :symbols do
    # nm cannot read MSVC PE export tables (every symbol reports as
    # unexported -> guaranteed false drift), so Windows skips: the
    # darwin/linux CI legs enforce the mirror — any one platform's
    # build of the same C surface suffices.
    if Gem.win_platform?
      puts "audit:symbols: skipped on Windows (PE export tables); " \
           "darwin/linux legs enforce the mirror"
      next
    end
    # Probe nm without a shell: the multi-arg system() execs
    # directly, so there is no which/redirect syntax to be
    # platform-hostile. File::NULL is NUL where it must be; a
    # missing binary is falsy either way (ENOENT rescue belts the
    # older spawn behavior).
    unless nm_available?
      puts "audit:symbols: skipped (nm unavailable on this platform)"
      next
    end
    lib = Dir.glob("lib/libleptris.{dylib,so,dll}").first
    unless lib
      abort "audit:symbols: vendored library not found — run rake compile"
    end
    # Plain -g, not -U: GNU binutils nm (Debian bookworm 2.40)
    # accepts -U but then ignores the file operand entirely
    # ("nm: 'a.out': No such file", empty export list, guaranteed
    # false drift — the ppc64le leg). Undefined externals print two
    # columns (type, name), so split[2] is nil for them and the
    # compact below already drops them on every nm flavor.
    exported = `nm -g #{lib}`
      .lines.map { |l| l.split[2] }.compact
      .map { |n| n.sub(/\A_/, "") }
      .select { |n| n.start_with?("leptris_") }
      .map { |n| n.sub(/\Aleptris_/, "") }.sort
    attached = (
      File.read("lib/leptris/xml/ffi.rb")
        .scan(/attach_function :leptris_([a-z_0-9]+)/).flatten +
      # The native shim's C->C dlsym dispatches (#572: struct-value
      # returns libffi can't carry) are bound surface too.
      File.read("ext/leptris/native/native.c")
        .scan(/lib_sym\((?:h|handle), "leptris_([a-z_0-9]+)"\)/).flatten
    ).sort
    # Version-gated faces: soft-attached because engines BEFORE the
    # named release lack the symbol (the load must survive them).
    # They join the audit only when the engine pin reaches that
    # release (the lockstep ride). TODO.concurrency/08-era law:
    # never let one forward symbol poison the load.
    version_gated = []
    version_gated << "xsd_version" if Gem::Version.new(LIBLEPTRIS_VERSION) < Gem::Version.new("1.9.382")
    unattached = exported - attached
    unexported = attached - exported - version_gated
    unless unattached.empty?
      puts "exported but NOT attached (upstream surface drift):"
      unattached.each { |s| puts "  leptris_#{s}" }
    end
    unless unexported.empty?
      puts "attached but NOT exported (stale attachment):"
      unexported.each { |s| puts "  leptris_#{s}" }
    end
    if unattached.empty? && unexported.empty?
      puts "audit:symbols: #{attached.length}/#{exported.length} symbols in lockstep"
    else
      abort "audit:symbols: drift detected"
    end
  end

  # TODO.final/04: shipped-macOS-artifact gates — (a) the
  # embedded signature verifies strictly against the CURRENT
  # bytes (a copy/strip/recompress in packaging invalidates the
  # linker's ad-hoc signature and this fails instead of a user
  # machine's dlopen), (b) the vendored library's
  # leptris_version() equals the gem's engine pin (a half-bumped
  # lockstep state can no longer package). Negative proof lives
  # in spec/audit_codesign_spec.rb.
  desc "Fail on unsigned/tampered macOS artifacts, engine-version drift, or libruby-linked native layers"
  task :artifacts do
    # Linkage contract over EVERY shipped native layer, per-minor
    # twins included (#1739) — every platform: the 1.9.36x trains
    # packaged runner-absolute libruby loads in native_3_2/3_4
    # artifacts that audit:symbols/audit:artifacts never opened.
    # Both spellings: the unversioned rake-compile bundle and the
    # gem-namespaced per-minor twins (#793).
    bundles = Dir.glob("lib/leptris/xml/{native,leptris_native}*.{bundle,so}")
    bundles.each do |b|
      sh "#{RbConfig.ruby} ext/check_bundle_linkage.rb #{b}"
    end
    unless RUBY_PLATFORM =~ /darwin/
      puts "audit:artifacts: #{bundles.size} native layers linkage-clean; " \
           "codesign gates skip off-darwin"
      next
    end
    abort "audit:artifacts: codesign unavailable" \
          unless AuditArtifacts.codesign_available?
    libs = AuditArtifacts.darwin_artifacts.select { |f| File.file?(f) }
    abort "audit:artifacts: no vendored macOS artifacts found " \
          "— run rake compile" if libs.empty?
    libs.each do |lib|
      unless AuditArtifacts.signature_ok?(lib)
        abort "audit:artifacts: signature invalid or missing on " \
              "#{lib} — ad-hoc sign before packaging"
      end
    end
    main_lib = libs.find { |f| f.end_with?("libleptris.dylib") }
    pinned = ENV.fetch("LIBLEPTRIS_VERSION", LIBLEPTRIS_VERSION)
    unless AuditArtifacts.version_synced?(
      main_lib, File.dirname(main_lib), pinned)
      vendored = AuditArtifacts.vendored_version(
        main_lib, File.dirname(main_lib))
      abort "audit:artifacts: engine-version drift — vendored " \
            "#{vendored.inspect} != pin #{pinned.inspect}"
    end
    puts "audit:artifacts: #{libs.size} macOS artifacts + #{bundles.size} native " \
         "layers verify strictly, linkage-clean and engine-synced (#{pinned})"
  end

  # Packaging doctrine (#271): every BUILT gem carries the engine
  # source (vendor-src/libleptris build inputs) and the ext sources;
  # platform gems additionally carry the prebuilt libraries and must
  # NOT carry extensions; the pure ruby gem compiles at install
  # (extensions present). Run over pkg/*.gem before publishing —
  # the gate is what keeps the doctrine from regressing silently.
  desc "Audit built gems for the packaging doctrine (source + binaries + extension policy)"
  task :doctrine do
    gems = Dir.glob("pkg/*.gem")
    abort "audit:doctrine: no gems in pkg/ — build first (rake gem:native:...)" if gems.empty?

    gems.each do |path|
      spec = Gem::Package.new(path).spec
      files = spec.files.map { |f| f.gsub("\\", "/") }

      missing = []
      missing << "vendor-src/libleptris/CMakeLists.txt" unless
        files.include?("vendor-src/libleptris/CMakeLists.txt")
      missing << "vendor-src/README.md" unless files.include?("vendor-src/README.md")
      missing << "ext/leptris/native/extconf.rb" unless
        files.include?("ext/leptris/native/extconf.rb")

      if spec.platform.to_s == "ruby"
        missing << "extensions (compile-at-install)" if spec.extensions.empty?
      else
        binary = files.any? { |f| f =~ %r{\Alib/libleptris\.(so|dylib|dll)\z} } ||
                 files.any? { |f| f.start_with?("lib/leptris/vendor/") }
        missing << "prebuilt engine binary" unless binary
        missing << "extensions (platform gems never rebuild)" unless spec.extensions.empty?
      end

      if missing.empty?
        puts "audit:doctrine: #{File.basename(path)} OK " \
             "(#{spec.platform}, #{files.length} files)"
      else
        abort "audit:doctrine: #{File.basename(path)} MISSING: #{missing.join(', ')}"
      end
    end
  end

  # @api private
  def nm_available?
    system("nm", "--version", out: File::NULL, err: File::NULL)
  rescue Errno::ENOENT
    false
  end
end

require "rubygems/package_task"
require_relative "rakelib/audit_artifacts"
require "open3"

desc "Build the pure-Ruby gem (the legacy driver; the org release train calls rake gem:source)"
task "gem:native:any" do
  sh "rake platform:any gem"
end

desc "Define the gem task to build the ruby-platform gem"
task "platform:any" do
  # Keeps the #160 zero-setup TruffleRuby/JRuby shape (the per-OS vendor
  # tree staged under lib/leptris/vendor/ by the release assembly or by
  # hand): build.yml's source-install legs prove that path end to end. The
  # PUBLISHED sdist is `rake gem:source`, which packages the same sources
  # with no vendored binaries (docs/adr/0006-ruby-variant-policy.md).
  LeptrisRelease.define_package_task(
    LeptrisRelease.source_spec(vendored_binaries: true))
end

# The platform list is Leptris::Supported.platforms (lib/leptris/supported.rb,
# the SSOT) — canonical RubyGems names only, so `ppc64le-linux-gnu` is
# gone: Gem::Platform.new("ppc64le-linux-gnu") never matched a real
# POWER8+ LE host and that host silently fell back to the source gem
# (leptris-ruby#788 / leptris/.github#1 misalignment 4). The docker/qemu
# arch keeps its own spelling (linux/ppc64le); only the gem platform
# carries the canonical name. The glibc Linux gems keep the
# explicit "-gnu" libc tag: RubyGems matches a bare "-linux" gem platform
# against musl runtimes too (Gem::Platform#=== wildcard), so `gem install`
# on Alpine could otherwise pick the glibc body over the -musl sibling.
Leptris::Supported.platforms.each do |platform|
  desc "Build pre-compiled gem for the #{platform} platform (compile + pack)"
  task "gem:native:#{platform}" do
    if platform.end_with?("darwin")
      # TODO.final/04: ad-hoc sign as the LAST step before the
      # packager touches nothing else — the signature must cover
      # the final bytes, and audit:artifacts verifies strictly.
      sh "rake compile platform:#{platform}"
      sh "rake audit:artifacts"
      sh "rake platform:#{platform} gem"
    else
      sh "rake compile platform:#{platform} gem"
    end
  end

  desc "Define the gem task to build on the #{platform} platform (binary gem)"
  task "platform:#{platform}" do
    # One definition of a platform gem's contents, shared with
    # `rake gem:pack:<platform>` (the org release train's assemble step,
    # which packs from already-staged natives without compiling).
    LeptrisRelease.define_package_task(
      LeptrisRelease.platform_spec(platform))
  end
end

require "rake/clean"

CLOBBER.include("pkg")
CLEAN.include("tmp",
              "lib/libleptris.dll",
              "lib/libleptris.dylib",
              "lib/libleptris.so",
              "lib/libutf8proc.3.dylib",
              "lib/libutf8proc.so.3",
              "lib/libutf8proc.so",
              "lib/utf8proc.dll")
