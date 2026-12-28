# frozen_string_literal: true

# Pre-publish packaging-doctrine assertions on the INSTALLED gem
# (leptris/.github docs/ruby-native-release.md — the shared verify-gems
# cells run this right after `gem install --local`, before the round-trip
# in scripts/gem_smoke.rb). The installed twin of `rake audit:doctrine`
# (which reads the packed .gem file): this one reads the installed spec
# tree and adds what a file list cannot see — the per-minor native bundle
# for the RUNNING ruby must exist on a require path and must ACTUALLY
# ride, because a silently-missing bundle is the perf-win-dead class
# (ruby#645: 1.9.426.0 shipped aarch64/musl/arm with native_3_3 only and
# every Ruby 4.0 Linux host fell back to the FFI surface).
#
# Run from the calling repo checkout after `gem install --local <gemfile>`:
#
#   ruby scripts/gem_verify.rb

require "rbconfig"
require "rubygems"

require_relative "gem_bootstrap"

def fail_gate(msg)
  abort "gem_verify FAIL: #{msg}"
end

spec = Gem.loaded_specs["leptris"] || Gem::Specification.find_by_name("leptris")
gem_dir = spec.gem_dir
platform = spec.platform.to_s
minor_us = RUBY_VERSION[/\A\d+\.\d+/].tr(".", "_")

# Every variant carries the engine build inputs (the recompile half): the
# vendored engine + utf8proc sources, the rebuild notes, and the ext
# sources. An installed Gem::Specification carries an empty files list, so
# the installed tree itself is the evidence.
%w[vendor-src/libleptris/CMakeLists.txt
   vendor-src/utf8proc/CMakeLists.txt
   vendor-src/README.md
   ext/leptris/native/extconf.rb
   ext/leptris/native/native.c].each do |must|
  unless File.file?(File.join(gem_dir, must))
    fail_gate("#{spec.full_name}: missing #{must}")
  end
end
engine_src = Dir.glob(File.join(gem_dir, "vendor-src", "libleptris", "src", "**", "*"))
               .count { |f| File.file?(f) }
    fail_gate("#{spec.full_name}: only #{engine_src} vendored engine source files") if engine_src < 50

if platform == "ruby"
  # docs/adr/0006-ruby-variant-policy.md: the ruby variant IS the sdist —
  # sources + install-time extensions. "No vendored binaries" is a claim
  # about the PACKED gem (`rake gem:source` runs audit:doctrine at pack
  # time); by the time this runs, a successful install has every right to
  # hold the engine it just compiled.
  if spec.extensions.empty?
    fail_gate("#{spec.full_name}: source gem lost its install-time extensions")
  end
else
  unless spec.extensions.empty?
    ext_list = spec.extensions.inspect
    fail_gate("#{spec.full_name}: platform gem registers install-time " \
              "extensions (#{ext_list}) — platform gems are " \
              "toolchain-free installs")
  end
  engine_bin = Dir.glob(File.join(gem_dir, "lib", "libleptris.{so,dylib,dll}")) +
               Dir.glob(File.join(gem_dir, "lib", "leptris", "vendor", "*", "libleptris.*"))
  if engine_bin.empty?
    fail_gate("#{spec.full_name}: platform gem without the prebuilt engine binary")
  end
end

# The per-minor bundle for the running ruby, on a require path. On a
# platform gem it must exist for EVERY minor the gem declares (asserted by
# the shared publish gate from lib/leptris/supported.rb) — this is the
# running-minor proof.
bundle = spec.full_require_paths.flat_map do |path|
  Dir.glob(File.join(path, "leptris", "xml", "leptris_native_#{minor_us}.*"))
end.first

if platform == "ruby"
  # A source install compiles its bundle only when a C toolchain is
  # present (extconf's documented degradation), so the bundle is expected
  # but its absence is the FFI surface by contract, not a packaging bug.
  if bundle
    puts "gem_verify: source gem compiled leptris_native_#{minor_us} at install"
  else
    puts "gem_verify: source gem installed without the compiled layer " \
         "(no toolchain) — the FFI surface applies"
  end
else
  if bundle.nil?
    fail_gate("#{spec.full_name}: no leptris_native_#{minor_us} bundle on the require " \
              "paths for ruby #{RUBY_VERSION}")
  end

  # The shared verify harness installs with `--local --force` (no dependency
  # resolution): make the runtime dependency (ffi) loadable before the
  # require, or the check below would measure a missing gem instead of the
  # native layer.
  LeptrisGemBootstrap.load_ffi!

  require "leptris"
  unless defined?(Leptris::XML::NATIVE_FAST)
    fail_gate("#{spec.full_name}: the native read layer did not ride on ruby " \
              "#{RUBY_VERSION} (#{File.basename(bundle)} present but inactive — " \
              "the FFI surface took the load)")
  end
end

puts "gem_verify OK: #{spec.full_name} ruby #{RUBY_VERSION}"
