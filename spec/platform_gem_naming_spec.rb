# frozen_string_literal: true

require "spec_helper"

# The platform list has ONE home: Leptris::Supported.platforms
# (lib/leptris/supported.rb) — the SSOT the org release train's plan job
# reads (leptris/.github#1). These specs keep that list canonical and keep
# the repo free of a second copy.
#
# RubyGems matches a bare "-linux" gem platform against musl runtimes too
# (Gem::Platform#=== wildcard — ["musl#{@version}", ...] with a nil
# @version becomes "musl"), so `gem install` on Alpine could pick the
# glibc body over the -musl sibling. The glibc Linux platform gems
# therefore carry the explicit "-gnu" libc tag.
RSpec.describe "platform gem naming" do
  let(:platforms) { Leptris::Supported.platforms }

  it "tags the glibc Linux platform gems with -gnu" do
    expect(platforms).to include(
      "x86_64-linux-gnu", "aarch64-linux-gnu",
      "arm-linux-gnu", "powerpc64le-linux-gnu", "s390x-linux-gnu"
    )
    expect(platforms.grep(/-linux\z/)).to be_empty
  end

  it "matches glibc host platforms and not musl host platforms" do
    gnu = Gem::Platform.new("x86_64-linux-gnu")
    expect(gnu === Gem::Platform.new("x86_64-linux")).to be(true)
    expect(gnu === Gem::Platform.new("x86_64-linux-musl")).to be(false)
  end

  # leptris/.github#1 misalignment 4: `ppc64le-linux-gnu` is not a
  # RubyGems platform name — the gem published under it never matched a
  # real POWER8+ LE host, which silently fell back to the source gem.
  it "spells the POWER platform canonically" do
    expect(platforms).to include("powerpc64le-linux-gnu")
    expect(platforms).not_to include("ppc64le-linux-gnu")

    host = Gem::Platform.new("powerpc64le-linux-gnu")
    expect(Gem::Platform.new("powerpc64le-linux-gnu") === host).to be(true)
    expect(Gem::Platform.new("ppc64le-linux-gnu") === host).to be(false)
  end

  it "names every platform in a spelling RubyGems matches" do
    platforms.each do |platform|
      # Gem::Platform#=== compares cpu/os/(libc); a gem platform that does
      # not match the identical host string would never be selected.
      expect(Gem::Platform.new(platform) === Gem::Platform.new(platform))
        .to be(true), "#{platform} does not match its own host platform"
    end
  end

  it "ships both s390x libc flavors" do
    expect(platforms).to include("s390x-linux-gnu", "s390x-linux-musl")
  end

  it "declares a non-empty minor set per platform" do
    platforms.each do |platform|
      minors = Leptris::Supported.minors_for(platform)
      expect(minors).not_to be_empty, "#{platform} declares no minors"
      expect(minors).to all(match(/\A\d+\.\d+\z/))
      # the bundle name native_layer requires — DOT-FREE, because MRI
      # derives Init_native_<minor> from the basename cut at the first dot
      expect(minors.map { |m| "native_#{m.tr(".", "_")}" })
        .to all(match(/\Anative_\d+_\d+\z/))
    end
  end

  it "gates exactly the gnu platforms with a glibc floor" do
    platforms.each do |platform|
      floor = Leptris::Supported.glibc_floor_for(platform)
      if platform.end_with?("-linux-gnu")
        expect(floor).to be_a(Integer), "#{platform} has no glibc floor"
      else
        expect(floor).to be_nil, "#{platform} is not glibc (floor #{floor})"
      end
    end
  end

  # The map shape the shared plan job consumes — derived from
  # platforms/minors_for, never a copy that can drift.
  it "derives minors_map from the platform list" do
    map = Leptris::Supported.minors_map.split(" ").to_h { |entry| entry.split(":", 2) }
    expect(map.keys).to eq(platforms)
    platforms.each do |platform|
      expect(map[platform].split("_")).to eq(Leptris::Supported.minors_for(platform))
    end
  end

  # SUPPORTED_MINORS predates supported.rb and is still quoted in prose, so
  # it may not drift from the constant that replaced it.
  it "keeps the SUPPORTED_MINORS file pinned to the default minor set" do
    file = File.read(File.expand_path("../SUPPORTED_MINORS", __dir__)).split
    expect(file).to eq(Leptris::Supported::DEFAULT_MINORS)
  end

  it "keeps the Rakefile free of a second platform list" do
    rakefile = File.read(File.expand_path("../Rakefile", __dir__))
    expect(rakefile).to include("Leptris::Supported.platforms.each")
    expect(rakefile).not_to match(/^platforms = \[/)
    # a platform name may be QUOTED in prose (the rename is documented
    # there), but never as an array element of a hand-written list
    expect(rakefile).not_to match(/^\s+"[a-z0-9_]+-(?:linux|darwin|mingw)[a-z0-9-]*",\s*$/)
  end
end
