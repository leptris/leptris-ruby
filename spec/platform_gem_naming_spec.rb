# frozen_string_literal: true

require "spec_helper"
require "yaml"

# RubyGems matches a bare "-linux" gem platform against musl runtimes
# too (Gem::Platform#=== wildcard — ["musl#{@version}", ...] with a nil
# @version becomes "musl"), so `gem install` on Alpine could pick the
# glibc body over the -musl sibling. The glibc Linux platform gems
# therefore carry the explicit "-gnu" libc tag.
RSpec.describe "platform gem naming" do
  let(:platforms) do
    rakefile = File.read(File.expand_path("../Rakefile", __dir__))
    block = rakefile[/^platforms = \[(.*?)^\]/m, 1].to_s
    block.lines.filter_map { |l| l[/\A\s*"([^"]+)",\s*\z/, 1] }
  end

  it "tags the glibc Linux platform gems with -gnu" do
    expect(platforms).to include(
      "x86_64-linux-gnu", "aarch64-linux-gnu",
      "arm-linux-gnu", "powerpc64le-linux-gnu"
    )
    expect(platforms.grep(/-linux\z/)).to be_empty
  end

  it "matches glibc host platforms and not musl host platforms" do
    gnu = Gem::Platform.new("x86_64-linux-gnu")
    expect(gnu === Gem::Platform.new("x86_64-linux")).to be(true)
    expect(gnu === Gem::Platform.new("x86_64-linux-musl")).to be(false)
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
  # spelling: `rake gem:native:<platform>` and `rake platform:<platform>`
  # exist only for the Rakefile's names (the matrix calls them), and the
  # vendor dir of the ruby variant is named after the matrix row.
  it "releases exactly the platforms the rake tasks define" do
    workflow = YAML.load_file(
      File.expand_path("../.github/workflows/release.yml", __dir__)
    )
    released = %w[build build-musl build-arm32].flat_map do |job|
      workflow.dig("jobs", job, "strategy", "matrix", "include")
             .map { |row| row["platform"] }
    end

    expect(released.sort).to eq(platforms.sort)
  end
end
