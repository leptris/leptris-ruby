# frozen_string_literal: true

require "spec_helper"
require "yaml"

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

  # leptris/.github#1 acceptance: the platform matrix covers the union
  # the leptris-org gems ship — both s390x flavors AND riscv64-linux-gnu.
  # No official ruby image serves riscv64; the shared train builds it
  # from debian:trixie's distro ruby (3.3), whose glibc is 2.41 — so
  # riscv64 ships the 3.3 bundle only, under a 2.41 floor.
  it "ships riscv64-linux-gnu for the trixie distro ruby (3.3)" do
    expect(platforms).to include("riscv64-linux-gnu")
    expect(Leptris::Supported.minors_for("riscv64-linux-gnu")).to eq(%w[3.3])
    expect(Leptris::Supported.glibc_floor_for("riscv64-linux-gnu")).to eq(41)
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

  # leptris-ruby#788: a platform gem is chosen by Gem::Platform#===
  # against the host's RUBY_PLATFORM, and that comparison is literal on
  # the cpu. "ppc64le-linux-gnu" — the docker/qemu arch spelling, which
  # 1.10.11.0 through 1.10.18.0 published — never matches the
  # "powerpc64le-linux-gnu" a ppc64le Linux Ruby reports, so those hosts
  # silently installed the source gem instead.
  it "names the POWER8+ LE gem after the host Ruby's platform (leptris-ruby#788)" do
    host = Gem::Platform.new("powerpc64le-linux-gnu")
    powerpc = platforms.grep(/pc64le/)

    expect(powerpc).to eq(["powerpc64le-linux-gnu"])
    expect(Gem::Platform.new(powerpc.first) === host).to be(true)
    expect(Gem::Platform.new("ppc64le-linux-gnu") === host).to be(false)
  end

  # The release matrix and the rake packaging tasks must agree on the
  # spelling AND the set: `rake gem:native:<platform>` and
  # `rake platform:<platform>` exist only for the SSOT's names. The thin
  # caller carries no matrix of its own — the shared workflow's plan job
  # derives every cell from Leptris::Supported — so the invariant is that
  # the caller hands over the SSOT and inlines nothing it could drift on:
  # no platform list, no per-minor map, and an engine pin that equals the
  # Rakefile's (the lockstep ride bumps both in one commit, docs/adr/0001).
  it "releases exactly the platforms the rake tasks define" do
    caller = YAML.load_file(
      File.expand_path("../.github/workflows/release.yml", __dir__)
    )

    # The publish job lives in this caller (RubyGems Trusted Publishing
    # matches the OIDC job_workflow_ref of the file that defines the
    # job), so the shared build train is called with publish: false
    # from the `build` job.
    job = caller.dig("jobs", "build")

    expect(job["uses"]).to eq(
      "leptris/.github/.github/workflows/native-gem-release.yml@main"
    )
    with = job.fetch("with")
    expect(with.keys).to eq(
      %w[gem engine_repo engine_version ref publish]
    )
    expect(with["gem"]).to eq("leptris")
    expect(with["engine_repo"]).to eq("leptris/leptris")
    expect(with["publish"]).to be(false)

    # The publish job stays in this file: a job defined in a called
    # workflow claims the called workflow's file as its
    # job_workflow_ref and would miss the Trusted Publisher entry.
    publish = caller.dig("jobs", "publish")
    expect(publish).not_to be_nil
    expect(publish["uses"]).to be_nil
    expect(publish.dig("permissions", "id-token")).to eq("write")

    # no platform data rides the caller: the plan job reads supported.rb,
    # so the released set cannot drift from the packaging tasks' set
    expect(caller.to_s).not_to match(/linux-gnu|linux-musl|mingw|-darwin/)

    rakefile = File.read(File.expand_path("../Rakefile", __dir__))
    pin = rakefile[/LIBLEPTRIS_VERSION\s*=\s*"([^"]+)"/, 1]
    expect(with["engine_version"]).to eq(pin)
  end

  # The dry-run rehearsal lane builds the SAME engine pin as the release
  # caller: it drifted (1.10.25 while release.yml moved on), rehearsing
  # an engine nobody ships.
  it "rehearses the same engine pin in the dry-run lane" do
    dryrun = YAML.load_file(
      File.expand_path("../.github/workflows/release-dryrun.yml", __dir__)
    )
    with = dryrun.dig("jobs", "release", "with")
    rakefile = File.read(File.expand_path("../Rakefile", __dir__))
    pin = rakefile[/LIBLEPTRIS_VERSION\s*=\s*"([^"]+)"/, 1]
    expect(with["engine_version"]).to eq(pin)
    expect(with["engine_repo"]).to eq("leptris/leptris")
    expect(with["publish"]).to be(false)
  end
end
