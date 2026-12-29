# frozen_string_literal: true

# The shared verify/smoke harnesses (leptris/.github
# native_install_smoke.sh, native_registry_smoke.sh) install this gem with
# `gem install --local --force` — NO dependency resolution — so the runtime
# dependency (ffi) can be absent on a fresh ruby, and scripts/gem_verify.rb
# + scripts/gem_smoke.rb both need it loadable before `require "leptris"`.
#
# Two quirks, both verified locally:
#
#   * ffi's PLATFORM gems cap required_ruby_version below Ruby 4.1. On a 4.1+
#     ruby `gem install ffi` installs the platform gem happily and it NEVER
#     ACTIVATES — `require "ffi"` still raises LoadError. The ruby-platform
#     gem carries no cap and builds from source, so it is the retry.
#   * Gem::Specification.reset between the install and the retry: the failed
#     require already populated the spec lookup.
#
# `require` retries a feature after a LoadError, so a second require is safe.
module LeptrisGemBootstrap
  INSTALLS = [
    ["--conservative"],           # normal resolution: a platform gem
    ["--platform", "ruby"]        # Ruby >= 4.1: the uncapped source gem
  ].freeze

  module_function

  def load_ffi!
    return true if require_ffi

    INSTALLS.each do |args|
      next unless install("ffi", *args)

      return true if require_ffi
    end

    abort "leptris: the ffi runtime dependency will not load on ruby #{RUBY_VERSION}"
  end

  def require_ffi
    require "ffi"
    true
  rescue LoadError
    false
  end

  def install(*args)
    ok = system("gem", "install", *args, "--no-document")
    Gem::Specification.reset
    ok
  end
end
