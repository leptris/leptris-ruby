# frozen_string_literal: true

require "spec_helper"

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
      "arm-linux-gnu", "ppc64le-linux-gnu"
    )
    expect(platforms.grep(/-linux\z/)).to be_empty
  end

  it "matches glibc host platforms and not musl host platforms" do
    gnu = Gem::Platform.new("x86_64-linux-gnu")
    expect(gnu === Gem::Platform.new("x86_64-linux")).to be(true)
    expect(gnu === Gem::Platform.new("x86_64-linux-musl")).to be(false)
  end
end
