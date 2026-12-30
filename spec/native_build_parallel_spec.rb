# frozen_string_literal: true

# #833: Bundler's parallel installer exports MAKEFLAGS with GNU make's
# jobserver flags (--jobserver-auth=r,w). extconf.rb used to pass the
# first MAKEFLAGS token straight to `cmake -j`, which failed the engine
# build and installed an unusable source gem. LeptrisNativeBuild
# accepts only a numeric jobs argument, then a numeric
# CMAKE_BUILD_PARALLEL_LEVEL, then the default.
load File.expand_path("../ext/leptris/native/build_parallel.rb", __dir__)

RSpec.describe LeptrisNativeBuild do
  it "ignores the bundler jobserver flags and falls back to the default" do
    env = { "MAKEFLAGS" => "--jobserver-auth=7,8" }
    expect(described_class.parallel_level(env)).to eq("4")
  end

  it "ignores a bare -j followed by jobserver flags" do
    env = { "MAKEFLAGS" => "-j --jobserver-auth=7,8" }
    expect(described_class.parallel_level(env)).to eq("4")
  end

  it "keeps a numeric -jN and drops trailing jobserver tokens" do
    env = { "MAKEFLAGS" => "-j8 --jobserver-auth=3,4" }
    expect(described_class.parallel_level(env)).to eq("8")
  end

  it "accepts -j N, --jobs=N and --jobs N" do
    expect(described_class.parallel_level({ "MAKEFLAGS" => "-j 6" })).to eq("6")
    expect(described_class.parallel_level({ "MAKEFLAGS" => "--jobs=5" })).to eq("5")
    expect(described_class.parallel_level({ "MAKEFLAGS" => "--jobs 2" })).to eq("2")
  end

  it "prefers a numeric CMAKE_BUILD_PARALLEL_LEVEL when MAKEFLAGS has no count" do
    env = { "MAKEFLAGS" => "--jobserver-auth=7,8",
            "CMAKE_BUILD_PARALLEL_LEVEL" => "3" }
    expect(described_class.parallel_level(env)).to eq("3")
  end

  it "uses the fallback when both are unusable" do
    env = { "MAKEFLAGS" => "--jobserver-fds=7,8",
            "CMAKE_BUILD_PARALLEL_LEVEL" => "lots" }
    expect(described_class.parallel_level(env)).to eq("4")
    expect(described_class.parallel_level(env, default: 2)).to eq("2")
  end

  it "never returns a non-numeric token" do
    ["--jobserver-auth=7,8", "-j --jobserver-auth=7,8", "-j0", "-j-1",
     "--jobserver-fds=7,8"].each do |mf|
      expect(described_class.parallel_level({ "MAKEFLAGS" => mf }))
        .to match(/\A\d+\z/)
    end
  end

  it "is what extconf.rb hands to cmake -j (no raw MAKEFLAGS tokens)" do
    extconf = File.read(File.expand_path(
      "../ext/leptris/native/extconf.rb", __dir__
    ))
    expect(extconf).not_to include('ENV.fetch("MAKEFLAGS"')
    expect(extconf.scan("LeptrisNativeBuild.parallel_level(ENV)").length)
      .to eq(2)
  end
end
