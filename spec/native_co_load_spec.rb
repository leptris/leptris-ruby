# frozen_string_literal: true

# The co-load regression (leptris-ruby#793, serialbench 2026-12-27):
# Ruby's dln.c opens extensions with dlopen(file, RTLD_LAZY|RTLD_GLOBAL)
# (ruby 3.4 dln.c:388) and derives the Init symbol from the require
# feature's basename. All three tris gems shipped a per-minor bundle
# exporting the SAME symbol family — lib/leptris/xml/native_<minor>.so ->
# Init_native_<minor>, yeptris's lib/yeptris/native_<minor>.so and
# teptris's lib/teptris/native_<minor>.so the same — so on glibc the
# FIRST-loaded gem's global symbol answered dlsym for every later gem:
# `require "yeptris"` then `require "leptris/xml/native_<minor>"`
# returned true while running yeptris's init again, and Leptris's native
# layer never loaded — silently (NativeNode undefined; ubuntu/windows
# ruby lanes 0.08-0.26x vs macOS parity). leptris's bundle is now
# gem-namespaced (leptris_native_<minor> -> Init_leptris_native_<minor>),
# a symbol no sibling gem defines. This spec proves the sibling-first
# load order activates leptris's own bundle in a FRESH process.
#
# Only meaningful where a sibling gem (yeptris or teptris) is installed
# for this Ruby and a dev-built bundle sits at
# lib/leptris/xml/leptris_native_<minor>.<dlext> (the CI legs and dev
# checkouts build it; a bare checkout skips).
require "rbconfig"
require "open3"
require "rubygems"

RSpec.describe "sibling co-load (the RTLD_GLOBAL Init collision, #793)" do
  # Bundler narrows Gem::Specification to the Gemfile (yeptris/teptris
  # are not dependencies of this gem), so an INSTALLED sibling is
  # invisible to find_by_name under `bundle exec rspec` — and with
  # setup-ruby's BUNDLE_PATH=vendor/bundle Bundler also narrows
  # Gem.path to the bundle dir, where `gem install` never puts the
  # sibling. Probe the interpreter's OWN gem dirs too — the place the
  # bundler-free child below resolves it from.
  def sibling_gem_installed?(name)
    begin
      Gem::Specification.find_by_name(name)
      return true
    rescue Gem::MissingSpecError, LoadError
      nil
    end
    dirs = Gem.path + [Gem.default_dir, Gem.user_dir].compact
    dirs.any? { |dir| Dir.glob(File.join(dir, "gems", "#{name}-[0-9]*")).any? }
  end

  # The child runs BUNDLER-FREE: RUBYOPT's -rbundler/setup and BUNDLE_*
  # vars would narrow its gem set to the Gemfile, where the sibling gem
  # is absent (`cannot load such file -- yeptris`). An env hash passed
  # to Open3 is a DELTA over the inherited environment — a deleted key
  # stays inherited, so the bundler keys ride as explicit nils.
  # Everything else (LEPTRIS_LIB_PATH — the engine this process loaded —
  # the GEM_HOME of an installed-gem smoke) is inherited.
  #
  # GEM_HOME/GEM_PATH need a union: `bundle exec` exports GEM_HOME as
  # the bundle path (where ffi lives), while the sibling was installed
  # by a plain `gem install` into the interpreter's own dir — the child
  # needs both on its path.
  def child_env
    env = {}
    ENV.each_key do |k|
      env[k] = nil if k == "RUBYOPT" || k.start_with?("BUNDLER_", "BUNDLE_")
    end
    rubyopt = ENV["RUBYOPT"].to_s.split.reject { |opt| opt.include?("bundler") }
    env["RUBYOPT"] = rubyopt.join(" ") unless rubyopt.empty?
    inherited = ENV["GEM_PATH"].to_s.split(File::PATH_SEPARATOR)
    inherited << ENV["GEM_HOME"] if ENV["GEM_HOME"] && !ENV["GEM_HOME"].empty?
    own = [Gem.default_dir, Gem.user_dir].compact
    env["GEM_PATH"] = (inherited + own).uniq.join(File::PATH_SEPARATOR)
    env
  end

  %w[yeptris teptris].each do |sibling|
    it "activates Leptris::XML::NativeNode with #{sibling} required first" do
      unless sibling_gem_installed?(sibling)
        skip "no #{sibling} gem installed for this Ruby — the co-load condition is absent"
      end

      repo_lib = File.expand_path("../lib", __dir__)
      minor = RUBY_VERSION[/\A\d+\.\d+/].tr(".", "_")
      bundle = File.join(repo_lib, "leptris", "xml",
                         "leptris_native_#{minor}.#{RbConfig::CONFIG['DLEXT']}")
      unless File.file?(bundle)
        skip "no dev-built native bundle at #{bundle} — build ext/leptris/native first"
      end

      # the sibling FIRST; the repo lib FIRST for leptris
      script = "require \"#{sibling}\"; require \"leptris\"; " \
               "exit(defined?(::Leptris::XML::NATIVE_FAST) && " \
               "defined?(::Leptris::XML::NativeNode) ? 0 : 1)"
      out, err, status = Open3.capture3(child_env, RbConfig.ruby, "-I", repo_lib, "-e", script)
      if err.match?(/cannot load such file -- #{sibling}/)
        skip "the #{sibling} gem is not loadable for this Ruby — the co-load condition is absent"
      end
      expect(status.exitstatus).to eq(0),
                                   "#{sibling}-first co-load left Leptris::XML::NativeNode undefined " \
                                   "(stdout=#{out.inspect} stderr=#{err.inspect})"
      expect(err).not_to match(/undefined|NameError/)
    end
  end
end

RSpec.describe "the gem-namespaced per-minor bundle naming (#793)" do
  let(:repo) { File.expand_path("..", __dir__) }
  let(:minor_us) { RUBY_VERSION[/\A\d+\.\d+/].tr(".", "_") }

  it "names the extconf target leptris/xml/leptris_native_<minor>" do
    extconf = File.read(File.join(repo, "ext/leptris/native/extconf.rb"))
    expect(extconf).to include('create_makefile("leptris/xml/leptris_native_#{minor_us}")')
  end

  it "exports Init_leptris_native_<minor> for every supported minor" do
    src = File.read(File.join(repo, "ext/leptris/native/native.c"))
    File.read(File.join(repo, "SUPPORTED_MINORS")).split.each do |m|
      expect(src).to include("void Init_leptris_native_#{m.tr('.', '_')}(void) { leptris_native_setup(); }")
    end
  end

  it "exports Init_leptris_native_4_2 for ruby-head (#833)" do
    # A source-gem install on Ruby 4.2 compiles a 4_2 bundle; without
    # the entry native_layer warned "undefined symbol:
    # Init_leptris_native_4_2" and fell back to FFI.
    src = File.read(File.join(repo, "ext/leptris/native/native.c"))
    expect(src).to include("void Init_leptris_native_4_2(void) { leptris_native_setup(); }")
    extconf = File.read(File.join(repo, "ext/leptris/native/extconf.rb"))
    expect(extconf).to include("Init_leptris_native_4_2")
  end

  it "does not export the colliding Init_native_<minor> stubs" do
    # yeptris's and teptris's bundles export Init_native_<minor>; a
    # shared name under RTLD_GLOBAL let the first-loaded gem's init
    # answer our require on glibc (serialbench 2026-12-27).
    src = File.read(File.join(repo, "ext/leptris/native/native.c"))
    expect(src).not_to match(/void Init_native_[0-9]/)
  end

  it "never requires the old un-namespaced per-minor feature" do
    layer = File.read(File.join(repo, "lib/leptris/xml/native_layer.rb"))
    expect(layer).not_to match(/["']leptris\/xml\/native_\d/)
    expect(layer).not_to match(/["']leptris\/xml\/native_#\{/)
    expect(layer).to include('require "leptris/xml/leptris_native_#{minor}"')
  end

  it "loads the gem-namespaced bundle when the native layer is active" do
    skip "native layer not active in this environment" unless defined?(Leptris::XML::NATIVE_FAST)
    expect($LOADED_FEATURES.grep(%r{/leptris/xml/leptris_native_#{minor_us}\.}))
      .not_to be_empty
  end
end
