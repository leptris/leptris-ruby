# frozen_string_literal: true

# The org release train's Rake surface (leptris/.github issue #1;
# docs/ruby-native-release.md in leptris/.github): the shared
# native-gem-release workflow calls exactly these entry points —
#
#   rake compile              the engine (pinned tarball + utf8proc) and
#                             the current ruby's native bundle
#   rake native:ext           the extension only, against the engine
#                             `rake compile` already built in the workspace
#   rake gem:pack:<platform>  pack a platform gem from the natives staged
#                             in lib/ (canonical platform name, NO compile)
#   rake gem:source           pack the ruby-platform source gem (sdist)
#
# `compile`'s engine build stays in the Rakefile beside the
# LIBLEPTRIS_VERSION pin it reads; everything that stages the vendored
# sources or packages a gem lives HERE, so the packaging doctrine
# (docs/adr/0006-ruby-variant-policy.md, NATIVE_LAYER_CONTRACT.md §3)
# has exactly one implementation.
#
# The platform list, the per-platform minor map and the glibc floors live
# in lib/leptris/supported.rb (the SSOT) — never in this file, never in a
# workflow. ENGINE_VERSION / ENGINE_REPO (the workflow's engine_version /
# engine_repo inputs) override the Rakefile pin.
#
# DEFAULT GEMS ONLY: the release train runs `rake native:ext` on a bare
# setup-ruby ruby (no bundler, no rspec), so this file requires nothing
# beyond the ruby's own stdlib + rubygems.

require "rbconfig"
require "fileutils"
require "open3"
require "rubygems"
require "rubygems/package"

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__)) unless
  $LOAD_PATH.include?(File.expand_path("../lib", __dir__))
require "leptris/supported"

module LeptrisRelease
  ROOT = File.expand_path("..", __dir__)

  # The engine tarball URL prefix; ENGINE_REPO (the workflow's
  # engine_repo input) overrides the Rakefile pin's repo.
  DEFAULT_ENGINE_REPO = "leptris/leptris"

  module_function

  def root
    ROOT
  end

  def windows?
    RbConfig::CONFIG["host_os"].to_s =~ /mswin|mingw|cygwin/ ? true : false
  end

  # Only the engines that genuinely compile MRI C extensions build the
  # native read layer — the same predicate ext/leptris/native/extconf.rb
  # routes to its no-op Makefile (JRuby carries an mkmf STUB whose
  # Makefile dies on ruby.h).
  def native_ext_engine?(engine = RUBY_ENGINE)
    %w[ruby truffleruby].include?(engine)
  end

  def darwin?
    RbConfig::CONFIG["host_os"].to_s =~ /darwin/ ? true : false
  end

  def musl?
    RUBY_PLATFORM.include?("musl")
  end

  def minor_us
    RUBY_VERSION[/\A\d+\.\d+/].tr(".", "_")
  end

  def engine_repo
    repo = ENV["ENGINE_REPO"].to_s
    repo.empty? ? DEFAULT_ENGINE_REPO : repo
  end

  # ENGINE_VERSION (the workflow's engine_version input) wins, then the
  # dev override LIBLEPTRIS_VERSION, then the Rakefile pin — the value the
  # lockstep ride PR bumps and the CHANGELOG names.
  def engine_version
    %w[ENGINE_VERSION LIBLEPTRIS_VERSION].each do |key|
      value = ENV[key].to_s
      return value unless value.empty?
    end
    LIBLEPTRIS_VERSION
  end

  def utf8proc_version
    UTF8PROC_VERSION
  end

  def engine_source_dir(ver = engine_version)
    File.join(root, "tmp", "libleptris-#{ver}")
  end

  def utf8proc_source_dir(ver = utf8proc_version)
    File.join(root, "tmp", "utf8proc-#{ver}")
  end

  def run!(*cmd)
    ok = system(*cmd)
    abort "command failed: #{cmd.join(" ")}" unless ok
  end

  # GitHub tarball downloads intermittently return a non-gzip body
  # (rate-limit/redirect HTML) — the piped curl|tar form then fails with
  # "not in gzip format" and takes the leg down. Download to a file with
  # retries, validate the gzip magic, extract from the file. Whole-cycle
  # retry: a truncated body can still start with the gzip magic (Windows
  # runners) and only fail at tar EOF — refetch on any failure in the
  # chain rather than trusting curl's exit code alone.
  def fetch_tarball(url, dest_dir)
    attempts = 0
    begin
      attempts += 1
      tgz = File.join(Dir.tmpdir, "leptris-#{Time.now.to_i}-#{rand(1e9)}.tgz")
      begin
        run!("curl", "-sfL", "--retry", "4", "--retry-delay", "2",
             "--retry-all-errors", "-o", tgz, url)
        magic = File.binread(tgz, 2)
        unless magic.bytes == [0x1f, 0x8b]
          raise "downloaded #{url} is not gzip (got #{magic.bytes.inspect})"
        end
        # GNU tar (Git-bundled, Windows) parses D:/... as a REMOTE host
        # spec ("Cannot connect to D:") — the piped form never had a file
        # argument, so this only surfaces with -o. --force-local is GNU
        # tar; bsdtar (macOS) and plain GNU tar (linux) don't need it but
        # tolerate being skipped.
        local_flag = Gem.win_platform? ? "--force-local" : nil
        run!("tar", *local_flag, "-xzf", tgz, "-C", dest_dir,
             "--strip-components=1")
      ensure
        File.delete(tgz) if File.exist?(tgz)
      end
    rescue StandardError => e
      raise if attempts >= 3

      warn "tarball fetch attempt #{attempts} failed (#{e.message}); retrying"
      retry
    end
  end

  # The pinned engine source tree under tmp/ (cached per version).
  def fetch_engine_source!(ver = engine_version)
    dest = engine_source_dir(ver)
    return dest if File.file?(File.join(dest, "CMakeLists.txt"))

    FileUtils.rm_rf(dest)
    FileUtils.mkdir_p(dest)
    fetch_tarball("https://api.github.com/repos/#{engine_repo}/tarball/v#{ver}", dest)
    dest
  end

  # The pinned utf8proc source tree under tmp/ (cached per version). The
  # releases/download asset URL is a CDN edge path — a stale 504 there
  # poisons EVERY CI lane at once (2026-11-08: all 19 lanes died on it
  # while the rest of GitHub stayed healthy). The codeload archive of the
  # same tag serves identical bytes from a different path: try the asset
  # first, fall back when it exhausts its retries.
  def fetch_utf8proc_source!(ver = utf8proc_version)
    dest = utf8proc_source_dir(ver)
    return dest if File.file?(File.join(dest, "CMakeLists.txt"))

    FileUtils.rm_rf(dest)
    FileUtils.mkdir_p(dest)
    begin
      fetch_tarball(
        "https://github.com/JuliaStrings/utf8proc/releases/download/v#{ver}/utf8proc-#{ver}.tar.gz",
        dest)
    rescue StandardError
      warn "releases/download URL failed — falling back to codeload"
      fetch_tarball(
        "https://codeload.github.com/JuliaStrings/utf8proc/tar.gz/refs/tags/v#{ver}",
        dest)
    end
    dest
  end

  # Source distribution (packaging doctrine, #271): EVERY gem — binary
  # platform gems and the ruby source gem — carries the full engine +
  # utf8proc + ext sources so users can recompile; the ruby variant
  # additionally compiles them at install (extconf.rb orchestrates these
  # trees). Staged under vendor-src/ (gitignored); binary dirs excluded.
  #
  # The build cells pass the trees they just compiled from; the packaging
  # tasks (gem:pack / gem:source) fetch the same pinned sources instead —
  # the assemble cell starts from a pristine checkout.
  def stage_vendor_sources!(engine_dir: nil, u8_dir: nil)
    engine_dir ||= fetch_engine_source!
    u8_dir ||= fetch_utf8proc_source!
    vsrc = File.join(root, "vendor-src")
    FileUtils.rm_rf(vsrc)
    FileUtils.mkdir_p(vsrc)
    { engine_dir => File.join(vsrc, "libleptris"),
      u8_dir => File.join(vsrc, "utf8proc") }.each do |src, dest|
      FileUtils.cp_r(File.join(src, "."), dest)
      # Build byproducts (the cmake tree and the install prefix carry
      # symlinks + binaries — source only).
      FileUtils.rm_rf([File.join(dest, "build"), File.join(dest, "prefix")])
    end

    # Rebuild notes ride every gem beside the sources: the exact pins and
    # the commands to reproduce the vendored libraries.
    File.write(File.join(vsrc, "README.md"), <<~README)
      Sources vendored in this gem (recompile rights; the ruby
      variant builds them at install via extconf.rb):

      - libleptris v#{engine_version}
      - utf8proc v#{utf8proc_version}

      Rebuild by hand:

          cmake -B vendor-src/utf8proc/build -S vendor-src/utf8proc \\
            -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON \\
            -DUTF8PROC_ENABLE_TESTING=OFF
          cmake --build vendor-src/utf8proc/build --config Release
          cmake --install vendor-src/utf8proc/build --prefix <prefix>

          cmake -B vendor-src/libleptris/build -S vendor-src/libleptris \\
            -DCMAKE_BUILD_TYPE=Release \\
            -DLEPTRIS_BUILD_SHARED=ON -DLEPTRIS_BUILD_STATIC=OFF \\
            -DBUILD_TESTING=OFF -DLEPTRIS_BUILD_CLI=OFF \\
            -DLEPTRIS_BUILD_BENCHMARKS=OFF -DLEPTRIS_BUILD_MAN_PAGES=OFF \\
            -DLEPTRIS_ENABLE_UTF8PROC=ON \\
            -DCMAKE_PREFIX_PATH=<utf8proc-prefix>
          cmake --build vendor-src/libleptris/build --config Release
    README
    vsrc
  end

  # `rake native:ext`: ONLY the native read layer, for the Ruby on PATH,
  # against the engine `rake compile` already staged in this workspace.
  #
  # The per-minor builders are the release trains' own proven scripts and
  # each carries its export gate (the contract's "must verify the produced
  # artifact loads/exports its minor symbol"): the Windows path dlopens
  # Init_native_<minor> and refuses a DLL importing another minor's ruby
  # DLL; the POSIX path runs the linkage gate (no libruby reference, an
  # allowlisted load-command set on darwin) and then resolves
  # Init_leptris_native_<minor> by dlopen. Both write lib/leptris/xml/
  # leptris_native_<maj>_<min>.<ext> — the gem-namespaced artifact name
  # (#793) the per-minor completeness gate and native_layer's require
  # both expect.
  def native_ext!
    # A no-mkmf engine (JRuby) cannot build the layer: `rake compile`
    # invokes this task, so without the guard the whole compile dies on
    # ruby.h (leptris-ruby#781's jruby source-install leg). The engine
    # library compile staged still ships; install rides the vendored
    # binaries through the FFI surface, exactly as extconf.rb's no-op
    # Makefile does on the gem-install path.
    unless native_ext_engine?
      warn "native:ext: #{RUBY_ENGINE} cannot build MRI C extensions — " \
           "skipping the native read layer (the FFI surface applies)"
      return nil
    end
    staged = Dir.glob(File.join(root, "lib", "libleptris.{so,dylib,dll}")).first
    if staged.nil?
      abort "native:ext: no engine library staged under lib/ — run `rake compile` " \
            "first (the cell's first minor builds the engine; every further " \
            "minor runs this task against it)"
    end

    Dir.chdir(root) do
      script = if Gem.win_platform?
                 "ext/build_windows_native.rb"
               else
                 "ext/build_native_per_minor.rb"
               end
      run!(RbConfig.ruby, script)
    end

    artifact = Dir.glob(File.join(root, "lib", "**", "leptris_native_#{minor_us}.*")).first
    if artifact.nil?
      abort "native:ext: no leptris_native_#{minor_us} bundle was staged under lib/ " \
            "(ruby #{RUBY_VERSION}, #{RUBY_PLATFORM})"
    end
    puts "native:ext: staged #{artifact.sub("#{root}/", "")} (ruby #{RUBY_VERSION})"
    artifact
  end

  def load_gemspec
    spec = Gem::Specification.load(File.join(root, "leptris.gemspec"))
    abort "could not load leptris.gemspec" if spec.nil?
    spec
  end

  # The canonical list every platform task accepts — a mis-typed platform
  # name must fail here, never package a gem nothing will install.
  def assert_supported_platform!(platform)
    return if Leptris::Supported.platforms.include?(platform)

    abort "unknown platform #{platform.inspect} — the canonical RubyGems " \
          "platform list lives in lib/leptris/supported.rb " \
          "(#{Leptris::Supported.platforms.join(" ")})"
  end

  # Every minor the SSOT declares for the platform must have its
  # leptris_native_<maj>_<min>.<ext> staged: a missing minor is a silent FFI
  # degradation on that Ruby, never a ship (ruby#645). The shared
  # assemble/publish gates assert the same from the plan output; this is
  # the task-local refusal.
  def assert_minors_staged!(platform)
    missing = Leptris::Supported.minors_for(platform).reject do |minor|
      flat = minor.tr(".", "_")
      !Dir.glob(File.join(root, "lib", "**", "leptris_native_#{flat}.*")).empty?
    end
    return if missing.empty?

    abort "#{platform}: missing per-minor bundles in lib/ for #{missing.join(" ")} " \
          "— the build cell did not stage them (lib/leptris/supported.rb " \
          "declares #{Leptris::Supported.minors_for(platform).join(" ")})"
  end

  # The binary platform gem's contents: the prebuilt engine + utf8proc,
  # one native bundle per declared minor, the vendored sources
  # (recompile rights) and NO extensions — installing a platform gem
  # never rebuilds. No unversioned native.<ext> rides: the loader has no
  # unversioned fallback by contract (NATIVE_LAYER_CONTRACT.md §2 — a
  # bundle built by another minor is a wrong-ABI load).
  def platform_spec(platform)
    assert_supported_platform!(platform)
    spec = load_gemspec
    spec.platform = Gem::Platform.new(platform)
    spec.files += Dir.glob(File.join(root, "lib", "libleptris.{dll,so,dylib}"))
                   .map { |p| p.sub("#{root}/", "") }
    spec.files += Dir.glob(File.join(root, "lib",
                                     "{libutf8proc.3.dylib,libutf8proc.so.3," \
                                     "libutf8proc.so,utf8proc.dll}"))
                   .map { |p| p.sub("#{root}/", "") }
    spec.files += Dir.glob(File.join(root, "vendor-src", "**", "*"))
                   .select { |p| File.file?(p) }
                   .map { |p| p.sub("#{root}/", "") }
    spec.files += %w[ext/leptris/native/extconf.rb ext/leptris/native/native.c]
    # #207/#227 + ruby#476: per-Ruby-minor bundles on EVERY platform (the
    # ext's compiled-in RString layout changed in 3.2 — one CI-built
    # bundle segfaults 3.1). DOT-FREE names — MRI derives the init symbol
    # from the basename cut at the first dot (leptris_native_3_3.so ->
    # Init_leptris_native_3_3; the dotted form made Ruby look for
    # "Init_native-3", which cannot exist). GEM-NAMESPACED (#793): the
    # old native_3_3 name resolved Init_native_3_3 — the symbol yeptris's
    # and teptris's bundles export — and RTLD_GLOBAL let the first-loaded
    # gem's init win on glibc.
    spec.files += Dir.glob(File.join(root, "lib", "leptris", "xml", "leptris_native_*.so"))
                   .map { |p| p.sub("#{root}/", "") }
    spec.files += Dir.glob(File.join(root, "lib", "leptris", "xml", "leptris_native_*.bundle"))
                   .map { |p| p.sub("#{root}/", "") }
    spec.files = spec.files.uniq
    spec.extensions = []
    spec
  end

  # The ruby-platform gem's contents: the sdist (full engine + utf8proc +
  # ext sources, compiled at install). `vendored_binaries` carries the
  # per-OS vendor tree the release assembly stages (the TruffleRuby/JRuby
  # zero-setup path, #160) — the PUBLISHED sdist is packaged without it
  # (docs/adr/0006-ruby-variant-policy.md).
  def source_spec(vendored_binaries:)
    spec = load_gemspec
    spec.files += Dir.glob(File.join(root, "vendor-src", "**", "*"))
                   .select { |p| File.file?(p) }
                   .map { |p| p.sub("#{root}/", "") }
    spec.files += %w[ext/leptris/native/extconf.rb ext/leptris/native/native.c]
    if vendored_binaries
      spec.files += Dir.glob(File.join(root, "lib", "leptris", "vendor", "**", "*"))
                     .select { |p| File.file?(p) }
                     .map { |p| p.sub("#{root}/", "") }
    else
      # never ship the builder's compiled artifacts (a dev tree still
      # holds a prior rake compile's engine + bundles)
      spec.files = spec.files.reject do |f|
        f =~ %r{\Alib/libleptris\.} ||
          f =~ %r{\Alib/(?:lib)?utf8proc\.} ||
          f =~ %r{\Alib/leptris/xml/(?:leptris_)?native_\d+_\d+\.} ||
          f =~ %r{\Alib/leptris/vendor/}
      end
    end
    spec.files = spec.files.uniq
    spec.extensions = ["ext/leptris/native/extconf.rb"]
    spec
  end

  # `rake platform:<platform>` / `rake platform:any` define their Gem::PackageTask
  # through this (the legacy `rake gem:native:<platform>` path still drives
  # them; the shared workflow calls gem:pack / gem:source instead).
  def define_package_task(spec)
    require "rubygems/package_task"
    Gem::PackageTask.new(spec).define
    spec
  end

  def build_pkg(spec)
    FileUtils.mkdir_p(File.join(root, "pkg"))
    built = spec.file_name
    paths = [File.join(root, built), File.join(root, "pkg", built)]
    FileUtils.rm_f(paths)
    Dir.chdir(root) do
      Gem::Package.build(spec)
      unless File.file?(built)
        abort "Gem::Package.build produced no #{built} (expected #{spec.file_name})"
      end
      FileUtils.mv(built, File.join("pkg", built))
    end
    File.join("pkg", built)
  end

  # `rake gem:pack:<platform>`: pack the canonical platform gem from the
  # natives staged in lib/ — NO compile (the shared assemble job restores a
  # pristine lib/, overlays the build cell's ext artifact, then calls
  # this). Fetches the pinned sources itself: the assemble cell starts
  # from a pristine checkout with nothing staged.
  def pack_platform(platform)
    assert_supported_platform!(platform)
    Dir.chdir(root) do
      assert_minors_staged!(platform)
      stage_vendor_sources!
      spec = platform_spec(platform)
      gemfile = build_pkg(spec)
      puts "packed #{gemfile} (#{spec.platform})"
      Rake::Task["audit:doctrine"].invoke
      gemfile
    end
  end

  # `rake gem:source`: the ruby-platform source gem — the sdist, per ADR
  # 0006. Self-contained (it stages vendor-src/ itself).
  def pack_source
    Dir.chdir(root) do
      stage_vendor_sources!
      spec = source_spec(vendored_binaries: false)
      gemfile = build_pkg(spec)
      puts "packed #{gemfile} (#{spec.platform}, sdist)"
      Rake::Task["audit:doctrine"].invoke
      gemfile
    end
  end
end

desc "Build only the native read layer for the Ruby on PATH (against the engine rake compile built)"
namespace :native do
  task :ext do
    LeptrisRelease.native_ext!
  end
end

Leptris::Supported.platforms.each do |platform|
  desc "Pack the #{platform} platform gem from the natives staged in lib/ (no compile)"
  task "gem:pack:#{platform}" do
    LeptrisRelease.pack_platform(platform)
  end
end

desc "Pack the ruby-platform source gem (the sdist: engine + extension compile at install)"
task "gem:source" do
  LeptrisRelease.pack_source
end
