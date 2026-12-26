# frozen_string_literal: true

require "leptris/version"

module Leptris
  # leptris#1623: macOS 14.x dyld intermittently SIGKILLs native
  # bundles whose adhoc signature went stale (post-build byte
  # rewrites) or is absent (x86_64 links carry none by default).
  # A kill cannot be rescued — pre-verify and re-stamp BEFORE dyld
  # ever sees the binary. Adhoc is deterministic and needs no
  # identity; Developer ID rides owner secrets when wired.
  def self.resign_bundle_if_needed(path)
    return false unless path && File.exist?(path)
    return false unless RUBY_PLATFORM.include?("darwin")
    return true if system("codesign", "--verify", path.to_s,
                          out: File::NULL, err: File::NULL)
    system("codesign", "--force", "--sign", "-", path.to_s,
           out: File::NULL, err: File::NULL) &&
      system("codesign", "--verify", path.to_s,
             out: File::NULL, err: File::NULL)
  end

  autoload :XML, "leptris/xml"
  # One file, three entry constants (HTML/HTML4/HTML5) — each
  # autoload maps so any reference loads the facade.
  autoload :HTML, "leptris/html"
  autoload :HTML4, "leptris/html"
  autoload :HTML5, "leptris/html"
  # The release train's single source of truth: the canonical platform
  # list, each platform's ruby minors, and the gnu glibc floors
  # (leptris/.github#1). Specs, scripts/gem_verify.rb and the Rakefile all
  # read this one file.
  autoload :Supported, "leptris/supported"
end

# Eager library resolution (issue leptris-ruby#49): resolve the
# native library at require time instead of lazily inside
# Document.parse, so a missing library fails immediately.
#
# The require MUST come after the autoload registration above.
# ffi.rb opens `module Leptris; module XML`, and when that runs
# before `autoload :XML` exists it creates the constant first — the
# later autoload registration is then shadowed, xml.rb never loads,
# and the entire API is unreachable (Leptris::XML.constants ==
# [:FFI]; issue leptris-ruby#53). Requiring from here after the
# registration makes ffi.rb's module opening trigger the autoload,
# landing FFI inside the real manifest module; a downstream
# `require "leptris/xml"` is then a no-op.
begin
  require "leptris/xml/ffi"
rescue LoadError => e
  raise LoadError, <<~MSG
    Leptris could not load the native libleptris library.
    The ruby-platform gem carries the engine sources under
    vendor-src/ and builds them at install time — a failed build
    here usually means cmake or a C toolchain is missing (check
    the gem install output). Alternatively install the
    platform-specific variant for your system (e.g. `gem install
    leptris --platform=arm64-darwin`), or set LEPTRIS_LIB_PATH to
    a libleptris.{so,dylib,dll} file.
    (Underlying error: #{e.message})
  MSG
end

# TODO.perf/02: auto-enable the native acceleration layer when the
# compiled bundle is present (platform gems). Quietly falls back
# to pure FFI when absent (ruby-variant on TruffleRuby/JRuby,
# custom builds). LEPTRIS_NO_NATIVE=1 forces the FFI path (the
# suite uses it to exercise both surfaces). The explicit
# `require "leptris/xml/native_layer"` remains the parallel-API
# entry for NativeNode builders.
unless ENV["LEPTRIS_NO_NATIVE"] == "1"
  begin
    require "leptris/xml/native_layer"
  rescue LoadError => e
    # #207: a silent fallback hides a platform-gem packaging bug
    # behind a walk-speed regression. Say so, then continue on
    # the FFI surface (the explicit require still raises its full
    # error for callers that opt in).
    warn "leptris: native acceleration unavailable " \
         "(#{e.message.gsub(/\s+/, ' ').strip[0, 200]}); using the FFI surface"
  end
end
