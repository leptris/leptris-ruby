# frozen_string_literal: true

# Builds the native read layer bundle for the CURRENT Ruby and
# installs it under its minor-versioned name
# (lib/leptris/xml/leptris_native_<major>_<minor>.bundle on darwin,
# .so on Linux).
#
# ruby#476: the ext's compiled-in RString layout changed in Ruby
# 3.2 — a bundle built by a newer minor reads garbage pointers and
# lengths under 3.1 (the parse segfaulted inside the engine's
# correctly-bounded NEON text counter). One bundle per supported
# minor therefore ships in the darwin/Linux platform gems — the
# same contract the Windows gems have had since #207/#227 — and
# native_layer picks by RUBY_VERSION at require, falling back to
# the FFI surface when the variant for the running minor is
# absent. A WRONG-ABI load is never attempted.
#
# The name is DOT-FREE: MRI derives a C extension's init symbol
# from the require feature's basename cut at the first dot, so
# leptris_native_3_1.bundle resolves Init_leptris_native_3_1
# (exported by native.c). The GEM-NAME prefix makes that symbol
# unique across the tris gems (#793): the old native_3_1 name
# resolved Init_native_3_1, which yeptris's and teptris's bundles
# export too, and dln.c's RTLD_GLOBAL dlopen let the first-loaded
# gem's init answer our require on glibc.

require "rbconfig"
require "fileutils"
require_relative "prerelease_ruby_gate"

# Symbol-table fallback for the export gate (no fiddle): `nm -g` when
# binutils is present, else the raw bytes — the init name rides an ELF/Mach-O
# symbol table (or a PE export directory) as plain ASCII either way.
def exports_symbol?(artifact, symbol)
  nm = RbConfig::CONFIG["NM"].to_s
  nm = "nm" if nm.empty?
  out = `#{nm} -g #{artifact} 2>/dev/null`.to_s
  return true if out.include?(symbol)

  File.binread(artifact).include?(symbol)
rescue StandardError
  false
end

root = File.expand_path("..", __dir__)
ext_dir = File.join(root, "ext", "leptris", "native")
minor = RUBY_VERSION[/\A\d+\.\d+/]
minor_us = minor.tr(".", "_")
ext = RUBY_PLATFORM.include?("darwin") ? ".bundle" : ".so"

# A released minor's bundle must come from a released interpreter
# (#763): the predicate, its version-token anchor and the probe-lane
# opt-in live in ext/prerelease_ruby_gate.rb (the org native-layer
# pattern, shared with yeptris-ruby) so every build entry point asks ONE
# gate — the unanchored marker once refused a released 3.3.14 on every
# aarch64 cell ("rc" inside the host tag).
Leptris::PrereleaseRubyGate.check!

Dir.chdir(ext_dir) do
  # Force a clean compile on every invocation (stale objects from
  # a failed earlier attempt ship silent wrong-ABI builds).
  FileUtils.rm_f(Dir.glob("#{ext_dir}/native.{o,so,bundle}"))
  system(RbConfig.ruby, "extconf.rb") or abort "extconf failed under #{RUBY_VERSION}"
  # Link WITHOUT libruby (#1739): mkmf's Makefile rule records the
  # building ruby's libruby — for setup-ruby builds by absolute
  # hostedtoolcache path — in every LC_LOAD_DYLIB / DT_NEEDED, which
  # dlopen-fails on any other machine. Compile via the Makefile,
  # link exactly like rake compile's native branch: pure
  # dynamic_lookup, rb_* resolve from the loading interpreter.
  system("make native.o") or abort "make native.o failed under #{RUBY_VERSION}"
  cc = RbConfig::CONFIG["CC"]
  link =
    if ext == ".bundle"
      "#{cc} -dynamic -bundle -undefined dynamic_lookup " \
        "-mmacosx-version-min=#{ENV['MACOSX_DEPLOYMENT_TARGET'] || '11.0'} " \
        "-o native.bundle native.o"
    else
      "#{cc} -shared -fPIC -o native.so native.o"
    end
  system(link) or abort "native link failed under #{RUBY_VERSION}: #{link}"
  built = Dir.glob("native.{so,bundle}").first
  abort "native bundle not produced under #{RUBY_VERSION}" unless built

  # Linkage gate: no libruby reference, and (darwin) only
  # allowlisted load commands — enforced HERE so a violated bundle
  # never reaches packaging (the 1.9.36x trains shipped exactly
  # this shape, #1739).
  system(RbConfig.ruby, File.join(root, "ext", "check_bundle_linkage.rb"),
         File.expand_path(built)) or
    abort "linkage gate failed under #{RUBY_VERSION}"

  # Functional gate: dlopen the built bundle and resolve the
  # MINOR-SUFFIXED init symbol — only a real lookup proves
  # require "leptris/xml/leptris_native_<minor>" will resolve.
  #
  # fiddle stopped being a default gem in Ruby 4.0, and `rake native:ext`
  # runs with default gems only on the org release train's host cells
  # (docs/ruby-native-release.md) — so the gate falls back to reading the
  # artifact's own symbol table instead of skipping. The release contract
  # requires this task to verify the export; a silent skip is how a
  # platform ships a bundle that 127s/LoadErrors at require.
  init_symbol = "Init_leptris_native_#{minor_us}"
  begin
    require "fiddle"
    Fiddle.dlopen(File.expand_path(built))[init_symbol]
  rescue LoadError => e
    warn "fiddle unavailable under #{RUBY_VERSION} (#{e.message}) — " \
         "checking the symbol table instead"
    unless exports_symbol?(built, init_symbol)
      abort "#{built} does not export #{init_symbol} — refusing to " \
            "install a bundle that would fail at require"
    end
    puts "export gate: #{init_symbol} present (symbol table)"
  rescue Fiddle::DLError => e
    abort "#{built} does not export #{init_symbol} — refusing to " \
          "install a bundle that would fail at require (#{e.message})"
  end

  dest = File.join(root, "lib", "leptris", "xml", "leptris_native_#{minor_us}#{ext}")
  # Atomic replace: overwriting a bundle another process still has mapped
  # gets that loader SIGKILLed (leptris#1623, CODESIGNING Invalid Page) —
  # write beside the target, then rename over it. `rake compile` stages the
  # same path, so the dev loop (compile while a spec process is live) keeps
  # the protection it had before this script became the one builder.
  staging = "#{dest}.new"
  FileUtils.cp(built, staging)
  File.rename(staging, dest)
  # macOS 14's dyld intermittently SIGKILLs linker-signed adhoc images at
  # load: stamp a complete, deterministic CodeDirectory at build time
  # (native_layer.rb re-verifies and re-signs before require as well).
  if RUBY_PLATFORM.include?("darwin") &&
     system("codesign", "--force", "--sign", "-", dest, out: File::NULL, err: File::NULL)
    puts "codesigned #{File.basename(dest)}"
  end
  puts "Installed native layer for Ruby #{minor} -> #{dest}"
end
