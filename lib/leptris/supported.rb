# frozen_string_literal: true

module Leptris
  # The release train's SINGLE SOURCE OF TRUTH (leptris/.github issue
  # #1; docs/ruby-native-release.md in leptris/.github): the canonical
  # RubyGems platform names this gem publishes, the per-platform ruby
  # minor map, and the gnu glibc floors live HERE. The shared
  # native-gem-release workflow's plan job reads this file
  # (.github/scripts/native_plan.rb); no workflow, Rakefile or script
  # inlines any of these lists, and every build matrix and publish gate
  # consumes the plan outputs derived from it.
  #
  # This file must load standalone — no requires, no gem dependencies:
  #
  #   ruby -Ilib -rleptris/supported -e 'p Leptris::Supported.minors_map'
  module Supported
    # The canonical RubyGems platform names of the prebuilt platform
    # gems. The ruby-platform source gem is built and published
    # separately (rake gem:source) and is not listed here.
    #
    # RubyGems-canonical spellings only: `powerpc64le-linux-gnu`, NOT
    # `ppc64le-linux-gnu` — Gem::Platform.new("ppc64le-linux-gnu") ===
    # Gem::Platform.new("powerpc64le-linux-gnu") is false, so the
    # pre-1.10.17 spelling never matched a real POWER8+ LE host and that
    # host silently fell back to the source gem (leptris/.github#1
    # misalignment 4). The glibc Linux gems carry the explicit "-gnu"
    # libc tag because RubyGems matches a bare "-linux" platform against
    # musl runtimes too.
    PLATFORMS = %w[
      x86_64-linux-gnu x86_64-linux-musl
      aarch64-linux-gnu aarch64-linux-musl
      arm-linux-gnu arm-linux-musl
      powerpc64le-linux-gnu
      s390x-linux-gnu s390x-linux-musl
      riscv64-linux-gnu
      x86_64-darwin arm64-darwin
      x64-mingw32 x64-mingw-ucrt aarch64-mingw-ucrt
    ].freeze

    # The minor set every platform ships unless overridden below — one
    # native bundle per minor (native_3_1 … native_4_1), because the
    # compiled-in RString layout moves with the minor (ruby#476). This
    # replaces the SUPPORTED_MINORS file as the list's only home; the
    # file stays as a convenience alias and is pinned to this constant
    # by spec (spec/platform_gem_naming_spec.rb).
    DEFAULT_MINORS = %w[3.1 3.2 3.3 3.4 4.0 4.1].freeze

    # Platforms whose minor set differs from DEFAULT_MINORS — each entry
    # is the platform's SHIPPED policy (what the published artifacts
    # physically carry, verified against the 1.10.16.1 gems):
    #
    #   x64-mingw32 / x64-mingw-ucrt: 3.3/3.4/4.0/4.1. A PE DLL must bind
    #     its build Ruby's runtime, so one DLL per minor ships and each
    #     is compiled by its own minor's interpreter (native.c pins every
    #     Init_native_<minor> symbol with dllexport at the source level).
    #   aarch64-mingw-ucrt: 3.4/4.0/4.1 — Ruby 3.3 is unavailable on the
    #     windows-11-arm runner.
    #   riscv64-linux-gnu: 3.3 only. No official ruby image serves
    #     riscv64; the shared train builds this leg from debian:trixie's
    #     distro ruby (3.3) under qemu (leptris/.github#1 union list).
    #
    # THE WINDOWS 4.1 DECISION (leptris/.github#1 acceptance criterion
    # "a documented decision on Windows 4.1 native bundles"): the
    # platform gems DO carry a 4.1 bundle. The original NO-4.1 call
    # rested on RubyInstaller publishing no 4.1 ucrt build; RubyInstaller
    # 4.1.0-1 now ships both x64 and arm64 ucrt packages, and
    # setup-ruby v1.350.0 resolves plain `4.1` on Windows to ruby 4.1.0
    # [x64-mingw-ucrt] (leptris-ruby#764; the plain and mswin-4.1 legs in
    # .github/workflows/build.yml are green on main). The MSVC *mswin*
    # build is a separate ABI and installs the ruby-platform variant;
    # its mswin-4.1 legs keep running the suite on that ABI.
    MINORS_BY_PLATFORM = {
      "x64-mingw32" => %w[3.3 3.4 4.0 4.1],
      "x64-mingw-ucrt" => %w[3.3 3.4 4.0 4.1],
      "aarch64-mingw-ucrt" => %w[3.4 4.0 4.1],
      "riscv64-linux-gnu" => %w[3.3]
    }.freeze

    # The max GLIBC_2.X symbol version a packed gnu platform gem may bind
    # (integer X) — the value the shared assemble floor gate asserts over
    # EVERY .so in the gem. nil for musl/darwin/mingw (no glibc version
    # strings).
    #
    # The gate is one integer per platform, so it carries the HIGHEST
    # binding in the gem: the per-minor native bundles, not the engine
    # library. Measured on the published 1.10.16.1 artifacts —
    # libleptris.so binds 2.29 (bullseye-built engine, the leptris-ruby
    # #2109 floor) while native_4_0/native_4_1 bind 2.34, because
    # docker-library dropped bullseye for ruby >= 4.0 and those bundles
    # build in bookworm (glibc 2.36). A 4.0-or-older host still resolves
    # every symbol it needs; the floor keeps a floating-runner build
    # (ubuntu-24.04: glibc 2.39) from silently narrowing the audience.
    #
    # s390x-linux-gnu is NEW with this migration (the .github#1 union
    # list): its cells ride the trixie images (glibc 2.41) for 3.2+ and
    # bookworm for 3.1, so its floor is the build family's ceiling until
    # the first shared run measures the real binding.
    #
    # riscv64-linux-gnu is NEW with this migration too: built from
    # debian:trixie's distro ruby (glibc 2.41), so its floor is 41.
    GLIBC_FLOORS = {
      "x86_64-linux-gnu" => 34,
      "aarch64-linux-gnu" => 34,
      "arm-linux-gnu" => 34,
      "powerpc64le-linux-gnu" => 34,
      "s390x-linux-gnu" => 41,
      "riscv64-linux-gnu" => 41
    }.freeze

    # The canonical RubyGems platform names this gem publishes.
    def self.platforms
      PLATFORMS
    end

    # The ruby minors the gem ships for the platform (never empty).
    def self.minors_for(platform)
      MINORS_BY_PLATFORM.fetch(platform, DEFAULT_MINORS)
    end

    # Workflow map shape: "plat:min_a_min_b ..." (underscores between
    # the minors) — built from platforms/minors_for, never a copy.
    def self.minors_map
      platforms.map { |p| "#{p}:#{minors_for(p).join("_")}" }.join(" ")
    end

    # The max GLIBC_2.X version a gnu platform gem may bind, or nil.
    def self.glibc_floor_for(platform)
      GLIBC_FLOORS[platform]
    end
  end
end
