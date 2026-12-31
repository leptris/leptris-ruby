# frozen_string_literal: true

# Install-time build orchestration for the SOURCE (ruby-platform)
# gem: compile libleptris (+ utf8proc) from the vendored
# vendor-src/ trees via cmake, then build the native C extension
# against nothing (dynamic_lookup — it dlopens the same library
# the FFI layer loads). The source gem ships NO prebuilt libleptris:
#   - no mkmf (JRuby): emit a no-op Makefile; the FFI surface then
#     needs a system / LEPTris_LIB_PATH libleptris (#160 path).
#   - a failed engine build (cmake present + vendored sources) aborts
#     the install with an actionable message (#833) — degrading
#     silently installed a gem that raised LoadError on first require.
#   - a missing cmake or vendored tree warns loudly; the system /
#     LEPTris_LIB_PATH route remains possible.
# Platform gems ship the same sources but never run this at
# install (they carry no extensions) — recompile rights only.
gem_root = File.expand_path("../../..", __dir__) # <gem>/ext/leptris/native
lib_dir = File.join(gem_root, "lib")
vendored = File.join(gem_root, "vendor-src")
require File.expand_path("build_parallel", __dir__)

# Only engines that genuinely build MRI C extensions attempt the
# build. JRuby carries an mkmf STUB: require succeeds, but the
# generated Makefile fails on ruby.h — route it to the no-op too.
unless %w[ruby truffleruby].include?(RUBY_ENGINE)
  File.write("Makefile", <<~MAKE)
    all install clean:
    \t@echo "leptris: no MRI C-ext toolchain on #{RUBY_ENGINE} — skipping the native extension; the FFI surface applies"
  MAKE
  warn "leptris: #{RUBY_ENGINE} cannot build MRI C extensions — " \
       "installing without the compiled native layer"
  exit 0
end
# Never link libruby: a Ruby extension resolves rb_* symbols from
# the LOADING interpreter, and mkmf records the building ruby's
# libruby (for setup-ruby, an absolute hostedtoolcache path) into
# the bundle otherwise — dlopen-failing on every other machine
# (#1739). mkmf snapshots $LIBRUBYARG* from RbConfig at require
# time, so this MUST precede `require "mkmf"`; a later clearing is
# a silent no-op (exactly how the 1.9.36x trains shipped broken).
if RUBY_PLATFORM =~ /darwin/
  %w[LIBRUBYARG LIBRUBYARG_SHARED LIBRUBYARG_STATIC].each do |key|
    RbConfig::CONFIG[key] = ""
    RbConfig::MAKEFILE_CONFIG[key] = ""
  end
end
require "mkmf"

# A prebuilt libleptris in lib/ (dev checkout after rake compile,
# or any context that already provides one) means this extconf is
# NOT an sdist install — skip the orchestration entirely (it also
# keeps rake compile from redundantly rebuilding the engine into
# vendor-src/).
prebuilt = Dir.glob(File.join(lib_dir, "libleptris.{so,dylib,dll}")).first
if !prebuilt && File.directory?(File.join(vendored, "libleptris")) &&
   find_executable("cmake")
  begin
    u8_src = File.join(vendored, "utf8proc")
    u8_bld = File.join(vendored, "utf8proc-build")
    u8_pre = File.join(vendored, "utf8proc-prefix")
    FileUtils.mkpath(u8_bld)
    sh_ok = lambda do |*cmd|
      system(*cmd.map(&:to_s)) or raise "command failed: #{cmd.join(' ')[0, 120]}"
    end
    sh_ok.call("cmake", "-B", u8_bld, "-S", u8_src,
               "-DCMAKE_BUILD_TYPE=Release", "-DBUILD_SHARED_LIBS=ON",
               "-DUTF8PROC_ENABLE_TESTING=OFF")
    sh_ok.call("cmake", "--build", u8_bld, "--config", "Release", "-j",
               LeptrisNativeBuild.parallel_level(ENV))
    sh_ok.call("cmake", "--install", u8_bld, "--prefix", u8_pre)

    eng_src = File.join(vendored, "libleptris")
    eng_bld = File.join(vendored, "libleptris-build")
    FileUtils.mkpath(eng_bld)
    # Linux: resolve the vendored libutf8proc by $ORIGIN (it installs
    # BESIDE libleptris in the gem's lib/). glibc/dyld forgive the
    # missing rpath through their soname/install-name reuse of the ffi
    # pre-load; musl does not (its dependency search reads filesystem
    # paths only). Array spawn: no shell, `$ORIGIN` passes literally.
    origin_flags =
      if RUBY_PLATFORM =~ /linux/
        ["-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-z,origin -Wl,-rpath,$ORIGIN"]
      else
        []
      end
    sh_ok.call("cmake", "-B", eng_bld, "-S", eng_src,
               "-DCMAKE_BUILD_TYPE=Release",
               "-DLEPTRIS_BUILD_SHARED=ON", "-DLEPTRIS_BUILD_STATIC=OFF",
               "-DBUILD_TESTING=OFF", "-DLEPTRIS_BUILD_CLI=OFF",
               "-DLEPTRIS_BUILD_BENCHMARKS=OFF", "-DLEPTRIS_BUILD_MAN_PAGES=OFF",
               "-DLEPTRIS_ENABLE_UTF8PROC=ON",
               # Same capability set as the platform gems (Rakefile
               # CMAKE_FLAGS): the engine defaults ICONV to ON and its
               # CMake calls find_package(Iconv REQUIRED), which fails
               # on MSVC mswin where no iconv is installed for the
               # source gem build (#841).
               "-DLEPTRIS_ENABLE_ICONV=OFF",
               "-DCMAKE_PREFIX_PATH=#{u8_pre}",
               *origin_flags)
    sh_ok.call("cmake", "--build", eng_bld, "--config", "Release",
               "-j", LeptrisNativeBuild.parallel_level(ENV))
    built = Dir.glob(File.join(eng_bld, "**", "libleptris.{so,dylib,dll}")).first
    raise "libleptris build produced no shared library" unless built
    ext = File.extname(built)
    FileUtils.cp(built, File.join(lib_dir, "libleptris#{ext}"))
    Dir.glob(File.join(u8_pre, "lib", "libutf8proc.*")).each do |u8|
      next if File.directory?(u8)
      base = File.basename(u8)
      next if base.end_with?(".pc")
      FileUtils.cp(u8, File.join(lib_dir, base)) rescue nil
    end
    puts "leptris: compiled libleptris from source into #{lib_dir}"
  rescue StandardError => e
    # #833: the source gem ships NO prebuilt/vendored libleptris, so a
    # failed engine build cannot degrade gracefully — the first
    # require would raise LoadError. Fail the install now with an
    # actionable message instead of installing an unusable gem.
    warn "leptris: source build FAILED (#{e.message})"
    warn "leptris: the source gem ships no prebuilt libleptris; install " \
         "cmake and a C toolchain and retry, or use a platform gem, or " \
         "point LEPTris_LIB_PATH / the system library path at a libleptris"
    raise
  end
else
  warn "leptris: cmake or vendored sources unavailable — the source gem " \
       "ships no prebuilt libleptris; install cmake to build it from " \
       "source, use a platform gem, or provide libleptris via " \
       "LEPTris_LIB_PATH / the system library path"
end

# The bundle must load into ANY Ruby (not the building runner's):
# macOS links with -undefined dynamic_lookup (Ruby symbols resolve
# from the loading interpreter — the standard C-ext convention)
# and a conservative deployment target; libruby is never linked.
ENV["MACOSX_DEPLOYMENT_TARGET"] ||= "11.0"
require "mkmf"
if RUBY_PLATFORM =~ /darwin/
  # Robust across mkmf versions: older rubies drop $(ldflags)
  # from the bundle link line, so pin BOTH the compile and link
  # variables. -undefined dynamic_lookup is the standard C-ext
  # convention (Ruby symbols resolve from the loading
  # interpreter); -mmacosx-version-min keeps the bundle loadable
  # on older user OSes than the building runner.
  min = " -mmacosx-version-min=#{ENV['MACOSX_DEPLOYMENT_TARGET']}"
  lookup = " -undefined dynamic_lookup"
  [$LDFLAGS, $DLDFLAGS, $CFLAGS, $CXXFLAGS].each do |var|
    var << min unless var.include?(min.strip)
  end
  [$LDFLAGS, $DLDFLAGS].each do |var|
    var << lookup unless var.include?("dynamic_lookup")
  end
  # ruby#476: newer ld64 defaults BUNDLES to two-level namespace —
  # with -undefined dynamic_lookup a two-level bind records the
  # symbol as expected from the MAIN EXECUTABLE ("main-executable"),
  # and interpreters that don't re-export every ruby symbol from
  # their binary abort at first call ("dyld missing symbol called",
  # hit at the init entry's first import). -flat_namespace is the
  # classic C-extension pattern: dynamic_lookup symbols search all
  # loaded images at call time and resolve from libruby.
  flat = " -Wl,-flat_namespace"
  [$LDFLAGS, $DLDFLAGS].each do |var|
    var << flat unless var.include?("flat_namespace")
  end
  # Belt for the require-time snapshot: RbConfig was cleared BEFORE
  # `require "mkmf"` (top of file), and the module globals mkmf
  # captured then are zeroed here too — a Ruby extension resolves
  # Ruby symbols from the loading interpreter; never link libruby.
  $LIBRUBYARG = ""
  $LIBRUBYARG_SHARED = ""
  $LIBRUBYARG_STATIC = ""
end
if Gem.win_platform? && RUBY_PLATFORM !~ /mswin/
  # Windows names the artifact per Ruby minor, DOT-FREE (#227
  # fix): MRI derives the init symbol from the basename cut at
  # the first dot, so leptris_native_3_4.so needs
  # Init_leptris_native_3_4 exported. GNU ld auto-exports only when
  # no explicit export is present — pin the export table with a
  # .def file so the wrapper init names are certain to be exported.
  #
  # The mingw toolchains only: MSVC's link.exe takes a module
  # definition file through /DEF:, which mkmf already passes
  # (-def:$(DEFFILE), naming this minor's TARGET_ENTRY), so a bare
  # .def path in DLDFLAGS would be read as an input object there.
  # On mswin the wrapper init names are exported by native.c's
  # __declspec(dllexport).
  #
  # The per-minor names are GEM-NAMESPACED (#793): the previous
  # Init_native_<minor> spelling was exported by yeptris's and
  # teptris's bundles too, and dln.c's RTLD_GLOBAL dlopen let the
  # first-loaded gem's symbol win on glibc.
  def_path = File.expand_path("native_exports.def", __dir__)
  File.write(def_path, <<~DEF)
    EXPORTS
    Init_native
    Init_leptris_native_3_3
    Init_leptris_native_3_4
    Init_leptris_native_4_0
    Init_leptris_native_4_1
    Init_leptris_native_4_2
  DEF
  win_def = " #{def_path.tr('/', '\\\\')}"
  $DLDFLAGS << win_def unless $DLDFLAGS.include?("native_exports.def")
end
# Name the artifact per Ruby minor EVERYWHERE (#476): the loader
# requires leptris_native_<minor> and deliberately has NO
# unversioned fallback (loading a bundle built by another minor is
# the 3.1 wrong-ABI segfault class), so a source install must
# produce the per-minor name itself. mkmf derives
# Init_leptris_native_<minor> from the same basename — exported by
# native.c and pinned in the Windows .def above. The GEM-NAME
# prefix makes the init symbol unique across the tris gems: the
# old native_<minor> target resolved Init_native_<minor>, which
# yeptris's and teptris's bundles export as well, and Ruby's
# RTLD_GLOBAL dlopen let the first-loaded gem's init answer our
# require on glibc (#793).
minor_us = RUBY_VERSION[/\A\d+\.\d+/].tr(".", "_")
# ruby#582: hide every internal symbol; only the Init_* entry
# points opt back in (visibility("default")). Linux's flat symbol
# scope otherwise lets another gem's exports hijack our calls.
unless RUBY_PLATFORM =~ /mswin|mingw/
  append_cflags("-fvisibility=hidden")
end
create_makefile("leptris/xml/leptris_native_#{minor_us}")
