# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

# Pin for `rake compile` and the platform-gem builds. Keep in lockstep
# with .github/workflows/build.yml (which calls `rake compile`) and the
# CHANGELOG when libleptris releases.
LIBLEPTRIS_VERSION = "1.10.23"

# THE SSOT for the per-minor native bundle list (ruby#645): one line,
# space-separated, consumed by the Rakefile, the per-minor builder's
# callers, and the release workflow's container loops + publication
# gates (`cat SUPPORTED_MINORS`). A minor joins here and every
# platform's matrix covers it; it leaves here and every gate stops
# requiring it. NO OTHER COPY of this list may exist in this repo.
SUPPORTED_RUBY_MINORS = File.read("SUPPORTED_MINORS").split.freeze
SUPPORTED_RUBY_MINORS_US = SUPPORTED_RUBY_MINORS.map { |v| v.tr(".", "_") }.freeze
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
  # GitHub tarball downloads intermittently return a non-gzip body
  # (rate-limit/redirect HTML) — the piped curl|tar form then fails
  # with "not in gzip format" and takes the leg down. Download to a
  # file with retries, validate the gzip magic, extract from the
  # file.
  # Whole-cycle retry: a truncated body can still start with the
  # gzip magic (Windows runners) and only fail at tar EOF — refetch
  # on any failure in the chain rather than trusting curl's exit
  # code alone.
  fetch_tarball = lambda do |url, dest_dir|
    attempts = 0
    begin
      attempts += 1
      tgz = File.join(Dir.tmpdir, "leptris-#{Time.now.to_i}-#{rand(1e9)}.tgz")
      begin
        sh "curl -sfL --retry 4 --retry-delay 2 --retry-all-errors -o #{tgz} #{url}"
        magic = File.binread(tgz, 2)
        unless magic.bytes == [0x1f, 0x8b]
          raise "downloaded #{url} is not gzip (got #{magic.bytes.inspect})"
        end
        # GNU tar (Git-bundled, Windows) parses D:/... as a
        # REMOTE host spec ("Cannot connect to D:") — the piped
        # form never had a file argument, so this only surfaces
        # with -o. --force-local is GNU tar; bsdtar (macOS) and
        # plain GNU tar (linux) don't need it but tolerate being
        # skipped.
        local_flag = Gem.win_platform? ? " --force-local" : ""
        sh "tar#{local_flag} -xzf #{tgz} -C #{dest_dir} --strip-components=1"
      ensure
        File.delete(tgz) if File.exist?(tgz)
      end
    rescue StandardError => e
      raise if attempts >= 3
      warn "tarball fetch attempt #{attempts} failed (#{e.message}); retrying"
      retry
    end
  end

  version = ENV.fetch("LIBLEPTRIS_VERSION", LIBLEPTRIS_VERSION)
  build = File.expand_path("tmp/libleptris-#{version}", __dir__)
  rm_rf(build)
  mkdir_p(build)
  fetch_tarball.call(
    "https://api.github.com/repos/leptris/leptris/tarball/v#{version}", build)

  # NOTE: 32-bit ARM (armv7) WAS an engine port task — the round-19
  # ABI asserts pin layouts to 8-byte-pointer sizes and correctly
  # aborted the build on 32-bit. Upstream shipped the ILP32 port
  # (leptris/leptris#1174, closed; per-wordsize layout pins +
  # inline-value gate landed in 1.9.199) and arm-linux /
  # arm-linux-musl gems publish from every release since — the
  # emulated release legs are strict again. We patch nothing here;
  # the emulated-leg smoke validates whatever the engine provides.

  # utf8proc: shared build only, @rpath install name, local prefix.
  u8_dir = File.expand_path("tmp/utf8proc-#{UTF8PROC_VERSION}", __dir__)
  u8_prefix = File.join(u8_dir, "prefix")
  rm_rf(u8_dir)
  mkdir_p(u8_dir)
  # The releases/download asset URL is a CDN edge path — a stale 504
  # there poisons EVERY CI lane at once (2026-11-08: all 19 lanes died
  # on it while the rest of GitHub stayed healthy). The codeload
  # archive of the same tag serves identical bytes from a different
  # path: try the asset first, fall back when it exhausts its retries.
  begin
    fetch_tarball.call(
      "https://github.com/JuliaStrings/utf8proc/releases/download/v#{UTF8PROC_VERSION}/utf8proc-#{UTF8PROC_VERSION}.tar.gz",
      u8_dir)
  rescue StandardError
    warn "releases/download URL failed — falling back to codeload"
    fetch_tarball.call(
      "https://codeload.github.com/JuliaStrings/utf8proc/tar.gz/refs/tags/v#{UTF8PROC_VERSION}",
      u8_dir)
  end
  sh "cmake -B #{u8_dir}/build -S #{u8_dir} -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON -DUTF8PROC_ENABLE_TESTING=OFF"
  sh "cmake --build #{u8_dir}/build --config Release -j 4"
  sh "cmake --install #{u8_dir}/build --prefix #{u8_prefix}"

  # Source distribution (packaging doctrine): EVERY gem — binary
  # platform gems and the ruby source gem — carries the full
  # engine + utf8proc + ext sources so users can recompile; the
  # ruby variant additionally compiles at install (extconf.rb
  # orchestrates these trees). Staged under vendor-src/ at build
  # time (gitignored); binary dirs excluded.
  vsrc = File.expand_path("vendor-src", __dir__)
  rm_rf(vsrc)
  mkdir_p(vsrc)
  {
    build => File.join(vsrc, "libleptris"),
    u8_dir => File.join(vsrc, "utf8proc"),
  }.each do |src, dest|
    cp_r(File.join(src, "."), dest)
    # Build byproducts (the cmake tree and the install prefix
    # carry symlinks + binaries — source only).
    rm_rf([File.join(dest, "build"), File.join(dest, "prefix")])
  end

  # Rebuild notes ride every gem beside the sources (packaging
  # doctrine): the exact pins and the commands to reproduce the
  # vendored libraries. The ruby variant's extconf runs these
  # trees automatically at install time.
  File.write(File.join(vsrc, "README.md"), <<~README)
    Sources vendored in this gem (recompile rights; the ruby
    variant builds them at install via extconf.rb):

    - libleptris v#{LIBLEPTRIS_VERSION}
    - utf8proc v#{UTF8PROC_VERSION}

    Rebuild by hand:

        cmake -B vendor-src/utf8proc/build -S vendor-src/utf8proc \
          -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON \
          -DUTF8PROC_ENABLE_TESTING=OFF
        cmake --build vendor-src/utf8proc/build --config Release
        cmake --install vendor-src/utf8proc/build --prefix <prefix>

        cmake -B vendor-src/libleptris/build -S vendor-src/libleptris \
          -DCMAKE_BUILD_TYPE=Release \
          -DLEPTRIS_BUILD_SHARED=ON -DLEPTRIS_BUILD_STATIC=OFF \
          -DBUILD_TESTING=OFF -DLEPTRIS_BUILD_CLI=OFF \
          -DLEPTRIS_BUILD_BENCHMARKS=OFF -DLEPTRIS_BUILD_MAN_PAGES=OFF \
          -DLEPTRIS_ENABLE_UTF8PROC=ON \
          -DCMAKE_PREFIX_PATH=<utf8proc-prefix>
        cmake --build vendor-src/libleptris/build --config Release
  README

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
  # LEPTRIS_PGO=0 escapes to the single-stage build.
  pgo = ENV["LEPTRIS_PGO"] != "0" && !Gem.win_platform?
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
       "-DLEPTRIS_BUILD_CLI=ON -DLEPTRIS_ENABLE_PGO=GENERATE"
    sh "cmake --build #{build}/build --config Release -j 4"
    cli = File.join(build, "build", "cli", "leptris")
    pgo_dir = File.join(build, "build", "pgo-data")
    corpus = Dir[File.join(build, "benchmarks", "data", "*.xml")]
    corpus.each do |xml|
      # a corpus file can be deliberately malformed; training tolerates it
      system({ "LLVM_PROFILE_FILE" => File.join(pgo_dir, "%p.profraw") },
             cli, "parse", xml, out: File::NULL, err: File::NULL)
    end
    if RUBY_PLATFORM =~ /darwin/
      sh "xcrun llvm-profdata merge -output=#{File.join(pgo_dir, 'default.profdata')} " \
         "#{File.join(pgo_dir, '*.profraw')}"
    end
    sh "cmake -B #{build}/build -S #{build} #{cmake_base} " \
       "-DLEPTRIS_BUILD_CLI=OFF -DLEPTRIS_ENABLE_PGO=USE"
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

  # Opt-in native read layer ext (#185): built and vendored beside
  # the library — no compile at install; resolves libleptris at
  # require time via dlsym.
  if Gem.win_platform?
    # #207: a PE DLL cannot leave Ruby imports unresolved — it
    # binds the build Ruby's x64-ucrt-rubyNNN.dll. The Windows
    # gems therefore ship one DLL per supported Ruby minor
    # (leptris_native_<minor>.so), and native_layer picks by
    # RUBY_VERSION (#227). Local compile builds just the current
    # minor's DLL;
    # the release workflow runs the build script under 3.3/3.4/
    # 4.0 to produce the full set.
    sh "#{RbConfig.ruby} ext/build_windows_native.rb"
  elsif %w[ruby truffleruby].include?(RUBY_ENGINE)
    ext_dir = "ext/leptris/native"
    Dir.chdir(ext_dir) do
      # Packaging restores the job Ruby after the per-minor release loop.
      # Rebuild even when native.o is newer: it may use another Ruby's headers.
      sh RbConfig.ruby, "extconf.rb"
      if RUBY_PLATFORM =~ /darwin/
        # Link the bundle ourselves: mkmf snapshots LIBRUBYARG from
        # RbConfig at require time, so setup-ruby's shared-libruby
        # rubies record their absolute hostedtoolcache path in the
        # bundle (shipped broken through 1.9.36x, #1739) and no
        # post-require clearing can stop it. Compile via the
        # Makefile, link with pure -undefined dynamic_lookup (Ruby
        # symbols resolve from the loading interpreter) and a
        # conservative deployment target.
        sh "make -B native.o"
        sh "cc -dynamic -bundle -undefined dynamic_lookup " \
           "-mmacosx-version-min=#{ENV['MACOSX_DEPLOYMENT_TARGET'] || '11.0'} " \
           "-o native.bundle native.o"
      else
        # #207: the darwin contract on Linux too — mkmf's `make`
        # linked libruby.so.3.3 (plus a runner runpath), which
        # failed to load on 3.4/4.0. Link WITHOUT libruby while
        # keeping the building Ruby's header ABI: rb_* resolve from
        # the loading interpreter at dlopen (static rubies export
        # their symbols via -rdynamic, like any extension .so).
        sh "make -B native.o"
        sh "#{RbConfig::CONFIG['CC']} -shared -fPIC -o native.so native.o"
      end
      # Guard the linkage contract at the build chokepoint (#1739):
      # no libruby reference, allowlisted load commands on darwin.
      sh "#{RbConfig.ruby} ../../check_bundle_linkage.rb " \
         "#{RUBY_PLATFORM =~ /darwin/ ? 'native.bundle' : 'native.so'}"
    end
    bundle = Dir.glob("#{ext_dir}/native.{bundle,so,dll}").first
    if bundle.nil?
      # Engines without an MRI C-ext toolchain (JRuby's mkmf is a
      # stub): no native layer here — the FFI surface + vendored
      # binaries apply (the sdist extconf mirrors this gate).
      raise "native layer bundle not found after build" if
        %w[ruby truffleruby].include?(RUBY_ENGINE)
      warn "leptris: #{RUBY_ENGINE} — no native layer in rake compile"
    else
      if RUBY_PLATFORM =~ /darwin/
        # Build-log proof of the linkage contract: libSystem only.
        puts `otool -L #{bundle}`
      end
      # Atomic replace: overwriting a bundle another process still
      # has mapped gets that loader SIGKILLed (CODESIGNING Invalid
      # Page) — cp to a temp name, then mv.
      dest = "lib/leptris/xml/#{File.basename(bundle)}"
      cp(bundle, "#{dest}.new")
      mv("#{dest}.new", dest)
      sign_darwin_binaries(dest)
      # Per-minor twin (ruby#476): the loader requires
      # leptris_native_<minor>.{bundle,so} — GEM-NAMESPACED so its
      # Init symbol cannot collide with yeptris's/teptris's under
      # RTLD_GLOBAL (#793); dev builds run same-minor, so the copy
      # is byte-identical and keeps `rake compile` + `rake spec`
      # working without a full release matrix.
      unless Gem.win_platform?
        minor = RUBY_VERSION[/\A\d+\.\d+/].tr('.', '_')
        ext = RUBY_PLATFORM.include?('darwin') ? '.bundle' : '.so'
        twin = "lib/leptris/xml/leptris_native_#{minor}#{ext}"
        cp(dest, "#{twin}.new")
        mv("#{twin}.new", twin)
        sign_darwin_binaries(twin)
      end
      puts "Vendored native layer (#{File.basename(bundle)}) into lib/leptris/xml/"
    end
  end
end

task spec: :compile unless ENV.key?("LEPTRIS_LIB_PATH")

task default: :spec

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

desc "Build the pure-Ruby gem"
task "gem:native:any" do
  sh "rake platform:any gem"
end

desc "Define the gem task to build the ruby-platform gem"
task "platform:any" do
  spec = Gem::Specification::load("leptris.gemspec").dup
  # Zero-setup TruffleRuby/JRuby (#160): per-OS binaries staged
  # under lib/leptris/vendor/<platform>/ by the release assembly
  # (or by hand: cp from each platform build). Absent on a plain
  # checkout — the variant then carries no binaries and the
  # system-library / LEPTRIS_LIB_PATH path applies as before.
  spec.files += Dir.glob("lib/leptris/vendor/**/*")
  # Source distribution: the ruby variant is the sdist — it carries
  # the engine + utf8proc + ext sources AND compiles at install
  # (extensions). Engines without mkmf (JRuby) install through the
  # guarded extconf no-op and run on the vendored binaries / FFI.
  spec.files += Dir.glob("vendor-src/**/*")
  spec.files += %w[ext/leptris/native/extconf.rb
                   ext/leptris/native/native.c]
  spec.extensions = ["ext/leptris/native/extconf.rb"]
  task = Gem::PackageTask.new(spec)
  task.define
end

platforms = [
  "x64-mingw32",
  "x64-mingw-ucrt",
  "aarch64-mingw-ucrt",
  # glibc Linux gems carry the explicit "-gnu" libc tag: RubyGems
  # matches a bare "-linux" gem platform against musl runtimes too
  # (Gem::Platform#=== wildcard), so `gem install` on Alpine could
  # pick the glibc body over the -musl sibling.
  "x86_64-linux-gnu",
  "x86_64-linux-musl",
  "aarch64-linux-gnu",
  "aarch64-linux-musl",
  "x86_64-darwin",
  "arm64-darwin",
  "arm-linux-gnu",
  "arm-linux-musl",
  # POWER8+ LE: the gem platform is the host Ruby's RUBY_PLATFORM
  # spelling — a ppc64le Linux Ruby reports "powerpc64le-linux-gnu"
  # and Gem::Platform#=== compares the cpu literally, so the
  # docker/qemu arch spelling ("ppc64le") never matches a real host
  # (leptris-ruby#788). The qemu arch stays "ppc64le"; only the gem
  # platform carries the canonical name.
  "powerpc64le-linux-gnu",
  "s390x-linux-musl",
]

platforms.each do |platform|
  desc "Build pre-compiled gem for the #{platform} platform"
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
    spec = Gem::Specification::load("leptris.gemspec").dup
    spec.platform = Gem::Platform.new(platform)
    spec.files += Dir.glob("lib/libleptris.{dll,so,dylib}")
    spec.files += Dir.glob("lib/{libutf8proc.3.dylib,libutf8proc.so.3,libutf8proc.so,utf8proc.dll}")
    # Binary gems carry the source too (recompile rights), but no
    # extensions — installing a platform gem never rebuilds.
    spec.files += Dir.glob("vendor-src/**/*")
    spec.files += %w[ext/leptris/native/extconf.rb
                     ext/leptris/native/native.c]
    # #207/#227 + ruby#476: per-Ruby-minor bundles on EVERY
    # platform (the ext's compiled-in RString layout changed in
    # 3.2 — one CI-built bundle segfaults 3.1). DOT-FREE names —
    # MRI derives the init symbol from the basename cut at the
    # first dot (leptris_native_3_3.so -> Init_leptris_native_3_3;
    # the dotted form made Ruby look for "Init_native-3", which
    # cannot exist). GEM-NAMESPACED (#793): the old native_3_3 name
    # resolved Init_native_3_3 — the symbol yeptris's and
    # teptris's bundles export — and RTLD_GLOBAL let the
    # first-loaded gem's init win on glibc.
    spec.files += Dir.glob("lib/leptris/xml/leptris_native_*.so")
    spec.files += Dir.glob("lib/leptris/xml/leptris_native_*.bundle")
    if !platform.include?("mingw")
      # The unversioned bundle rides for toolchains that only run
      # rake compile's single build (native_layer prefers the
      # per-minor variant and never loads a wrong-ABI file).
      spec.files += Dir.glob("lib/leptris/xml/native.{bundle,so,dll}")
    end
    task = Gem::PackageTask.new(spec)
    task.define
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
